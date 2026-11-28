import AppKit

/// 切换模式（Switch）的会话逻辑：按住 ⌥ 期间打开面板，松开时切换到选中窗口。
/// 不涉及界面细节，界面由 SwitcherPanel 负责。
final class Switcher {
    /// 通知按键监听结束会话（例如按角标直接切换后，即使 ⌥ 还按着也不再拦截按键）。
    var endSession: (() -> Void)?

    private let store: WindowStore
    private let prefs: Preferences
    private let panel = SwitcherPanel()
    private var hints = HintAssigner()

    private(set) var isOpen = false
    private var items: [WindowInfo] = []
    private var selected = 0
    private var showTask: Task<Void, Never>?

    init(store: WindowStore, prefs: Preferences) {
        self.store = store
        self.prefs = prefs
        panel.onHover = { [weak self] index in
            guard let self, !self.prefs.ignoreMouseHover else { return }
            self.select(index)
        }
        panel.onClick = { [weak self] index in
            guard let self else { return }
            self.select(index)
            self.confirm()
            self.endSession?()
        }
        store.onChange = { [weak self] in self?.mergeLatestWindows() }
    }

    // MARK: - 来自按键监听的事件

    func trigger(reverse: Bool) {
        if isOpen {
            move(by: reverse ? -1 : 1)
        } else {
            begin(reverse: reverse)
        }
    }

    func handleKey(_ keyCode: Int64) {
        guard isOpen else { return }
        switch keyCode {
        case KeyCode.left: move(by: -1)
        case KeyCode.right: move(by: 1)
        case KeyCode.up: move(by: -panel.columns, wrap: false)
        case KeyCode.down: move(by: panel.columns, wrap: false)
        case KeyCode.returnKey, KeyCode.keypadEnter:
            confirm()
            endSession?()
        default:
            guard let letter = KeyCode.letters[keyCode] else { return }
            if HintAssigner.actionKeys.contains(letter) {
                return   // M2：动作键进入 Stick 模式
            }
            if let id = hints.id(for: letter), let index = items.firstIndex(where: { $0.id == id }) {
                select(index)
                confirm()
                endSession?()
            }
        }
    }

    /// 松开 ⌥：切换到选中项。
    func confirm() {
        guard isOpen else { return }
        let target = items.indices.contains(selected) ? items[selected] : nil
        close()
        if let target {
            store.noteFocused(target.id)
            WindowActivator.focus(target)
        }
    }

    /// Esc：关闭面板，不切换。
    func cancel() {
        guard isOpen else { return }
        close()
    }

    // MARK: - 内部

    private func begin(reverse: Bool) {
        isOpen = true
        items = store.recencyOrdered()
        hints.prune(keeping: Set(items.map(\.id)))
        hints.assign(items.map { ($0.id, $0.appName) })

        // 第一个通常是当前窗口，默认选中上一个窗口（与 Windows Alt+Tab 一致）。
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let firstIsCurrent = items.first?.pid == frontPID
        if reverse {
            selected = max(items.count - 1, 0)
        } else {
            selected = firstIsCurrent && items.count > 1 ? 1 : 0
        }
        updatePanel()

        showTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.prefs.showDelay)
            guard !Task.isCancelled, self.isOpen else { return }
            self.panel.show()
        }
        // 缓存可能稍旧：后台刷新一次，结果到达后合并（见 mergeLatestWindows）。
        store.refresh()
    }

    private func close() {
        isOpen = false
        showTask?.cancel()
        showTask = nil
        panel.hide()
    }

    /// 面板打开期间刷新结果到达：保留现有顺序和角标，只删除已关闭的、在末尾追加新窗口。
    private func mergeLatestWindows() {
        guard isOpen else { return }
        let latest = Dictionary(store.windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let selectedID = items.indices.contains(selected) ? items[selected].id : nil

        var merged = items.compactMap { latest[$0.id] }
        let known = Set(merged.map(\.id))
        let added = store.recencyOrdered(store.windows.filter { !known.contains($0.id) })
        merged += added
        hints.assign(added.map { ($0.id, $0.appName) })

        items = merged
        selected = merged.firstIndex { $0.id == selectedID } ?? min(selected, max(merged.count - 1, 0))
        updatePanel()
    }

    private func move(by delta: Int, wrap: Bool = true) {
        guard !items.isEmpty else { return }
        let next = selected + delta
        if wrap {
            selected = (next % items.count + items.count) % items.count
        } else if items.indices.contains(next) {
            selected = next
        }
        panel.select(selected)
    }

    private func select(_ index: Int) {
        guard items.indices.contains(index), index != selected else { return }
        selected = index
        panel.select(index)
    }

    private func updatePanel() {
        panel.update(
            items: items.map { window in
                SwitcherItem(
                    id: window.id,
                    title: window.displayTitle,
                    appName: window.appName,
                    icon: store.icon(for: window.pid),
                    hint: hints.hint(for: window.id).map { String($0).uppercased() },
                    isDimmed: window.isMinimized || window.isAppHidden
                )
            },
            selected: selected
        )
    }
}
