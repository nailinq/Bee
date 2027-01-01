import AppKit
import os

/// 面板会话的状态机（FEATURES §2–§4）。界面由 SwitcherPanel 负责。
///
/// - 切换模式：按住切换快捷键的修饰键期间；松开修饰键切换到选中项。不能执行动作。
/// - Stick 模式：按动作键、空格或 Stick 快捷键进入；松开修饰键面板不消失，可连续执行动作。
///   按角标跳转后退出；Esc / 再按全局快捷键 / 点击面板外部也退出。
final class Switcher {
    enum Mode { case switching, stick }

    /// 面板打开期间让按键监听拦截所有按键。
    var onCaptureChange: ((Bool) -> Void)?

    private let store: WindowStore
    private let prefs: Preferences
    private let permissions: Permissions
    private let thumbnails: ThumbnailCache
    private let panel = SwitcherPanel()
    private var hints = HintAssigner()

    private(set) var isOpen = false
    private var mode: Mode = .switching
    /// 本次会话中面板是否已经实际展示（用于确保呼出延迟内快速切走时不触发截图，且进入 Stick 不重复触发）。
    private var panelShownInSession = false
    /// 本次会话开始后切换快捷键的修饰键是否一直按着（Stick 模式下用来区分「继续移动」和「再按快捷键退出」）
    private var triggerModifiersHeld = false
    /// 动作前缀，如按了 w 等待选择目标
    private var action: WindowAction?
    /// 双字母角标已输入的第一个字母
    private var pendingPrefix: Character?
    private var items: [WindowInfo] = []
    private var selected = 0
    /// 本次会话中已关闭的窗口：刷新结果可能还没反映，合并时排除，避免「复活」。
    private var removed: Set<CGWindowID> = []
    private var showTask: Task<Void, Never>?
    private var outsideClickMonitor: Any?
    /// 本次会话面板所在的屏幕（由「面板出现位置」决定，也用于「仅当前显示器」过滤）。
    private var sessionScreen: NSScreen?
    private let log = Logger(subsystem: "com.mulpet.Bee", category: "Switcher")

    init(store: WindowStore, prefs: Preferences, permissions: Permissions, thumbnails: ThumbnailCache) {
        self.store = store
        self.prefs = prefs
        self.permissions = permissions
        self.thumbnails = thumbnails
        panel.onHover = { [weak self] index in
            guard let self, !self.prefs.ignoreMouseHover else { return }
            self.select(index)
        }
        panel.onClick = { [weak self] index in
            guard let self, self.items.indices.contains(index) else { return }
            if let action = self.action {
                self.perform(action, at: index)
            } else {
                self.jump(to: index)
            }
        }
        store.onChange = { [weak self] in self?.mergeLatestWindows() }
        thumbnails.onBatchUpdate = { [weak self] batch in
            guard let self, self.isOpen, self.thumbnailsActive else { return }
            self.panel.mergeThumbnails(batch)
        }
    }

    // MARK: - 来自按键监听的事件

    func trigger(reverse: Bool) {
        if !isOpen {
            begin(reverse: reverse)
        } else if mode == .stick, !triggerModifiersHeld {
            close()
        } else {
            move(by: reverse ? -1 : 1)
        }
    }

    /// Stick 快捷键（双击修饰键或组合键）：未打开时直接以 Stick 模式打开；
    /// 处于切换模式时转入 Stick 模式；已处于 Stick 模式时关闭。
    func toggleStick() {
        if !isOpen {
            begin(reverse: false, stick: true)
        } else if mode == .switching {
            enterStick()
        } else {
            close()
        }
    }

    func triggerModifiersReleased() {
        triggerModifiersHeld = false
        if isOpen, mode == .switching { jump(to: selected) }
    }

    func handleKey(_ keyCode: Int64, shift: Bool) {
        guard isOpen else { return }
        switch keyCode {
        case KeyCode.escape:
            if pendingPrefix != nil { pendingPrefix = nil }
            else if action != nil { action = nil }
            else { close(); return }
        case KeyCode.delete:
            if pendingPrefix != nil { pendingPrefix = nil } else { action = nil }
        case KeyCode.tab: move(by: shift ? -1 : 1)
        case KeyCode.left: move(by: -1)
        case KeyCode.right: move(by: 1)
        case KeyCode.up: move(by: -panel.columns, wrap: false)
        case KeyCode.down: move(by: panel.columns, wrap: false)
        case KeyCode.returnKey, KeyCode.keypadEnter:
            if let action { perform(action, at: selected) } else { jump(to: selected) }
            return
        case KeyCode.space:
            if mode == .switching { enterStick() }
        default:
            guard let letter = KeyCode.letters[keyCode] else { return }
            handleLetter(letter)
            return
        }
        refreshPanelState()
    }

    func cancel() {
        if isOpen { close() }
    }

    func refreshAppearance() {
        guard isOpen else { return }
        if thumbnailsActive {
            panel.setThumbnails(thumbnails.snapshot(for: items.map(\.id)))
            updatePanel()
            if panelShownInSession { refreshThumbnails() }
        } else {
            thumbnails.cancelRefresh()
            panel.clearThumbnails()
            updatePanel()
        }
    }

    // MARK: - 字母键

    private func handleLetter(_ letter: Character) {
        if HintAssigner.actionKeys.contains(letter) {
            // 输入双字母途中按动作键：忽略（动作键不会是角标的一部分）。
            guard pendingPrefix == nil, let newAction = WindowAction(key: letter) else { return }
            if mode == .switching { enterStick() }
            if action == newAction {
                perform(newAction, at: selected)   // 连按两次：作用于选中项
            } else {
                action = newAction
                refreshPanelState()
            }
            return
        }

        let hint: String
        if let first = pendingPrefix {
            pendingPrefix = nil
            hint = String([first, letter])
        } else if hints.isPrefix(letter) {
            pendingPrefix = letter
            refreshPanelState()
            return
        } else {
            hint = String(letter)
        }

        guard let id = hints.id(for: hint), let index = items.firstIndex(where: { $0.id == id }) else {
            refreshPanelState()
            return
        }
        if let action {
            perform(action, at: index)
        } else {
            jump(to: index)
        }
    }

    // MARK: - 会话

    private func begin(reverse: Bool, stick: Bool = false) {
        let clock = ContinuousClock()
        let started = clock.now
        isOpen = true
        mode = .switching
        panelShownInSession = false
        triggerModifiersHeld = !stick   // 直接进 Stick 时没有按住切换修饰键
        action = nil
        pendingPrefix = nil
        removed = []
        if hints.useMnemonic != prefs.mnemonicHints {
            hints = HintAssigner()   // 助记开关变了：全部重新分配
            hints.useMnemonic = prefs.mnemonicHints
        }

        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let all = store.recencyOrdered()
        sessionScreen = targetScreen(currentWindow: all.first { $0.pid == frontPID })
        panel.targetScreen = sessionScreen
        items = all.filter(isShown)
        hints.beginSession(items.map { ($0.id, $0.appName) })

        // 第一个通常是当前窗口，默认选中上一个窗口（与 Windows Alt+Tab 一致）。
        let firstIsCurrent = items.first?.pid == frontPID
        if reverse {
            selected = max(items.count - 1, 0)
        } else {
            selected = firstIsCurrent && items.count > 1 ? 1 : 0
        }
        onCaptureChange?(true)
        if thumbnailsActive {
            panel.setThumbnails(thumbnails.snapshot(for: items.map(\.id)))
        } else {
            panel.clearThumbnails()
        }
        updatePanel()
        // 性能目标（FEATURES §8）：准备耗时 < 50 ms。呼出延迟是有意等待，不计入。
        log.info("session prepared: \(self.items.count) windows in \((clock.now - started).milliseconds) ms")

        if stick {
            enterStick()   // 立即显示，不经过呼出延迟
            store.refresh()
            return
        }

        showTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.prefs.showDelay)
            guard !Task.isCancelled, self.isOpen else { return }
            let showStart = clock.now
            self.presentPanel()
            self.log.info("panel shown in \((clock.now - showStart).milliseconds) ms (total \((clock.now - started).milliseconds) ms incl. delay)")
        }
        // 缓存可能稍旧：后台刷新一次，结果到达后合并（见 mergeLatestWindows）。
        store.refresh()
    }

    private func presentPanel() {
        let firstShow = !panelShownInSession
        panelShownInSession = true
        panel.show()
        if firstShow { refreshThumbnails() }
    }

    private func enterStick() {
        guard mode != .stick else { return }
        mode = .stick
        showTask?.cancel()
        showTask = nil
        presentPanel()
        // 全局鼠标监听只会收到发往其他应用的点击，正好对应「点击面板外部」。
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        updatePanel()
    }

    private func close() {
        guard isOpen else { return }
        isOpen = false
        mode = .switching
        panelShownInSession = false
        action = nil
        pendingPrefix = nil
        showTask?.cancel()
        showTask = nil
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        thumbnails.cancelRefresh()
        panel.hide()
        panel.clearThumbnails()
        onCaptureChange?(false)
    }

    /// 切换到某个窗口并结束会话（两种模式都是）。
    private func jump(to index: Int) {
        let target = items.indices.contains(index) ? items[index] : nil
        close()
        if let target {
            store.noteFocused(target.id)
            WindowActivator.focus(target)
        }
    }

    // MARK: - 动作

    private func perform(_ action: WindowAction, at index: Int) {
        self.action = nil
        guard items.indices.contains(index) else { refreshPanelState(); return }
        let window = items[index]

        switch action {
        case .close:
            removed.insert(window.id)
            items.remove(at: index)
            selected = min(selected, max(items.count - 1, 0))
            ActionRunner.close(window) { [weak self] in self?.handOver(to: window) }

        case .quit:
            let accepted = ActionRunner.quit(pid: window.pid) { [weak self] in
                self?.handOverApp(pid: window.pid)
            }
            if accepted {
                // 该应用的窗口全部移除；真正退出后刷新结果也会确认这一点。
                let ids = items.filter { $0.pid == window.pid }.map(\.id)
                removed.formUnion(ids)
                items.removeAll { $0.pid == window.pid }
                selected = min(selected, max(items.count - 1, 0))
            } else {
                NSSound.beep()   // 受保护的应用（Finder）
            }

        case .minimize:
            ActionRunner.toggleMinimize(window)

        case .hide:
            ActionRunner.toggleHide(pid: window.pid)

        case .fullScreen:
            // 例外：全屏会切换到新桌面，面板里其他桌面的窗口也拿不到了，
            // 所以退出 Stick 模式并切到该窗口，而不是保持面板。
            jump(to: index)
            ActionRunner.toggleFullScreen(window, after: .milliseconds(200))
            return
        }

        updatePanel(animated: true)
        store.scheduleRefresh()
    }

    /// 关闭窗口时弹出了「是否保存」：退出 Stick 模式，把窗口交给用户处理。
    private func handOver(to window: WindowInfo) {
        removed.remove(window.id)
        close()
        WindowActivator.focus(window)
    }

    /// 退出应用时它在弹窗询问：退出 Stick 模式，把应用切到前台。
    private func handOverApp(pid: pid_t) {
        close()
        WindowActivator.activateApp(pid: pid)
    }

    // MARK: - 列表维护

    /// 面板打开期间刷新结果到达：保留现有顺序和角标，只删除已关闭的、在末尾追加新窗口。
    private func mergeLatestWindows() {
        guard isOpen else { return }
        let latestList = store.windows.filter { !removed.contains($0.id) && isShown($0) }
        let latest = Dictionary(latestList.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let selectedID = items.indices.contains(selected) ? items[selected].id : nil

        var merged = items.compactMap { latest[$0.id] }
        let known = Set(merged.map(\.id))
        let added = store.recencyOrdered(latestList.filter { !known.contains($0.id) })
        merged += added
        hints.assignNew(added.map { ($0.id, $0.appName) })

        items = merged
        selected = merged.firstIndex { $0.id == selectedID } ?? min(selected, max(merged.count - 1, 0))
        if !added.isEmpty, thumbnailsActive {
            panel.mergeThumbnails(thumbnails.snapshot(for: added.map(\.id)))
            if panelShownInSession { refreshThumbnails() }
        }
        updatePanel(animated: true)
    }

    // MARK: - 设置相关

    /// 按设置过滤：最小化 / 隐藏应用的窗口、排除的应用、窗口范围。
    private func isShown(_ window: WindowInfo) -> Bool {
        if !prefs.showMinimized, window.isMinimized { return false }
        if !prefs.showHiddenApps, window.isAppHidden { return false }
        if let id = window.bundleID, prefs.excludedBundleIDs.contains(id) { return false }
        if prefs.windowScope == .currentSpace, !window.isOnCurrentSpace { return false }
        if prefs.windowScope == .currentDisplay, let screen = sessionScreen, let frame = window.frame,
           Screens.containing(quartzRect: frame) != screen {
            return false
        }
        return true
    }

    private func targetScreen(currentWindow: WindowInfo?) -> NSScreen? {
        switch prefs.panelPlacement {
        case .mouseScreen:
            return Screens.withMouse()
        case .activeWindowScreen:
            return currentWindow?.frame.flatMap { Screens.containing(quartzRect: $0) } ?? Screens.withMouse()
        case .mainScreen:
            return Screens.primary
        }
    }

    private func move(by delta: Int, wrap: Bool = true) {
        guard !items.isEmpty else { return }
        let next = selected + delta
        if wrap {
            selected = (next % items.count + items.count) % items.count
        } else if items.indices.contains(next) {
            selected = next
        }
        refreshPanelState()
    }

    private func select(_ index: Int) {
        guard items.indices.contains(index), index != selected else { return }
        selected = index
        refreshPanelState()
    }

    private var thumbnailsActive: Bool {
        prefs.showThumbnails && permissions.screenRecording
    }

    private func refreshThumbnails() {
        guard thumbnailsActive else { return }
        let targets = items.map { window in
            ThumbnailCache.Target(
                id: window.id,
                preferExistingCache: window.isMinimized || window.isAppHidden
            )
        }
        thumbnails.refresh(targets: targets)
    }

    // MARK: - 界面

    private var panelState: SwitcherPanelState {
        SwitcherPanelState(
            style: prefs.panelStyle,
            showThumbnails: thumbnailsActive,
            isStick: mode == .stick,
            action: action,
            pendingPrefix: pendingPrefix.map { String($0).uppercased() }
        )
    }

    /// 只更新选中项 / 模式 / 前缀等状态，不重建列表。
    private func refreshPanelState() {
        panel.update(selected: selected, state: panelState)
    }

    private func updatePanel(animated: Bool = false) {
        // 同一应用的多个窗口：切出标题的共同部分，界面上弱化显示。
        var titles: [CGWindowID: TitleDiff.Parts] = [:]
        for group in Dictionary(grouping: items, by: \.pid).values {
            for (window, parts) in zip(group, TitleDiff.split(group.map(\.displayTitle))) {
                titles[window.id] = parts
            }
        }
        panel.update(
            items: items.map { window in
                SwitcherItem(
                    id: window.id,
                    title: titles[window.id] ?? TitleDiff.Parts(distinct: window.displayTitle),
                    appName: window.appName,
                    icon: store.icon(for: window.pid),
                    hint: hints.hint(for: window.id)?.uppercased(),
                    isDimmed: window.isMinimized || window.isAppHidden
                )
            },
            selected: selected,
            state: panelState,
            animated: animated
        )
    }
}
