import AppKit
import os

/// 窗口缓存：常驻内存、按应用增量更新，呼出面板时直接用缓存（FEATURES §1）。
///
/// 更新来源：
/// - NSWorkspace 应用级通知：启动 / 退出 / 激活 / 隐藏 / 切换桌面
/// - AXObserver 窗口级通知：新建 / 关闭 / 改标题 / 最小化 → 只重新读取该应用的窗口
/// - 焦点变化（含同一应用内 ⌘`）→ 记录「最近使用」顺序，不需要重新读取
final class WindowStore {
    var windows: [WindowInfo] { windowsByPID.values.flatMap { $0 } }
    /// 窗口列表变化回调（主线程）。
    var onChange: (() -> Void)?

    private var windowsByPID: [pid_t: [WindowInfo]] = [:]
    /// 每次读取某应用的窗口时加一；结果返回时版本已变说明有更新的读取在进行，丢弃旧结果。
    private var versions: [pid_t: Int] = [:]
    private var appRefreshTasks: [pid_t: Task<Void, Never>] = [:]
    private var fullRefreshDebounce: Task<Void, Never>?

    private var observers: [pid_t: AppWindowObserver] = [:]
    private var pendingObservers: Set<pid_t> = []
    private var workspaceObservers: [NSObjectProtocol] = []

    /// 最近使用顺序：每次窗口获得焦点时记一个递增的戳，越大越近。
    private var focusStamps: [CGWindowID: Int] = [:]
    private var nextStamp = 1
    private var seeded = false

    /// 查找过但找不到 AX 对象的其他桌面窗口 → 记录时间。60 秒后过期重试（窗口可能刚创建还没准备好）。
    private var unresolvable: [CGWindowID: ContinuousClock.Instant] = [:]

    private var icons: [pid_t: NSImage] = [:]
    private let log = Logger(subsystem: "com.mulpet.Bee", category: "Windows")

    // MARK: - 启动

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, _ handler: @escaping (WindowStore, pid_t) -> Void) {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let pid = app?.processIdentifier else { return }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    handler(self, pid)
                }
            })
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { store, pid in
            store.ensureObserver(pid)
            store.scheduleRefresh(pid: pid)
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { store, pid in store.removeApp(pid) }
        observe(NSWorkspace.didActivateApplicationNotification) { store, pid in store.noteAppActivated(pid) }
        observe(NSWorkspace.didHideApplicationNotification) { store, pid in store.scheduleRefresh(pid: pid) }
        observe(NSWorkspace.didUnhideApplicationNotification) { store, pid in store.scheduleRefresh(pid: pid) }

        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        })

        refresh()
    }

    // MARK: - 刷新

    /// 合并短时间内的多次全量刷新请求。
    func scheduleRefresh() {
        fullRefreshDebounce?.cancel()
        fullRefreshDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// 全量刷新：重新读取所有应用的窗口。用于启动、切换桌面、打开面板时兜底。
    func refresh() {
        let apps = runningApps()
        for app in apps where observers[app.pid] == nil { ensureObserver(app.pid) }
        let started = Dictionary(uniqueKeysWithValues: apps.map { ($0.pid, bumpVersion($0.pid)) })
        let cache = enumerationCache()

        Task { [weak self] in
            let clock = ContinuousClock()
            let begin = clock.now
            let result = await Task.detached(priority: .userInitiated) {
                // 不在这里注册窗口级通知：单应用刷新会做（监听器建立时、新窗口出现时），
                // 全量刷新每次打开面板都会跑，重复注册是浪费。
                WindowEnumerator.enumerate(apps: apps, cache: cache)
            }.value
            guard let self else { return }
            self.noteUnresolvable(result.unresolvable)

            let grouped = Dictionary(grouping: result.windows, by: \.pid)
            for app in apps where self.versions[app.pid] == started[app.pid] {
                self.windowsByPID[app.pid] = grouped[app.pid] ?? []
            }
            for pid in self.windowsByPID.keys where !Self.isRunning(pid) {
                self.removeApp(pid, notify: false)
            }
            self.seedStampsIfNeeded()
            self.pruneStamps()
            self.log.debug("full refresh: \(result.windows.count) windows in \((clock.now - begin).milliseconds) ms")
            self.onChange?()
        }
    }

    /// 只重新读取一个应用的窗口（窗口级事件触发，合并 100 ms 内的多次请求）。
    func scheduleRefresh(pid: pid_t) {
        appRefreshTasks[pid]?.cancel()
        appRefreshTasks[pid] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            self?.refreshApp(pid)
        }
    }

    private func refreshApp(_ pid: pid_t) {
        appRefreshTasks[pid] = nil
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.activationPolicy == .regular
        else {
            removeApp(pid)
            return
        }
        let ref = AppRef(pid: pid, name: app.localizedName ?? "", bundleID: app.bundleIdentifier, isHidden: app.isHidden)
        let version = bumpVersion(pid)
        let observers = self.observers[pid].map { [pid: $0] } ?? [:]
        let cache = enumerationCache()

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                WindowEnumerator.enumerate(apps: [ref], observers: observers, cache: cache)
            }.value
            guard let self else { return }
            self.noteUnresolvable(result.unresolvable)
            guard self.versions[pid] == version else { return }
            self.windowsByPID[pid] = result.windows
            self.onChange?()
        }
    }

    private func removeApp(_ pid: pid_t, notify: Bool = true) {
        bumpVersion(pid)   // 让进行中的读取结果失效
        appRefreshTasks.removeValue(forKey: pid)?.cancel()
        observers.removeValue(forKey: pid)?.detach()
        icons[pid] = nil
        if windowsByPID.removeValue(forKey: pid) != nil, notify { onChange?() }
    }

    /// 已知的 AX 对象（含其他桌面的窗口）和暂不重试的窗口，交给后台枚举复用。
    private func enumerationCache() -> EnumerationCache {
        let now = ContinuousClock.now
        unresolvable = unresolvable.filter { now - $0.value < .seconds(60) }
        return EnumerationCache(
            knownElements: Dictionary(windows.map { ($0.id, $0.element) }, uniquingKeysWith: { a, _ in a }),
            unresolvable: Set(unresolvable.keys)
        )
    }

    private func noteUnresolvable(_ ids: Set<CGWindowID>) {
        let now = ContinuousClock.now
        for id in ids { unresolvable[id] = now }
    }

    @discardableResult
    private func bumpVersion(_ pid: pid_t) -> Int {
        versions[pid, default: 0] += 1
        return versions[pid]!
    }

    // MARK: - 窗口级事件

    private func ensureObserver(_ pid: pid_t) {
        guard observers[pid] == nil, !pendingObservers.contains(pid),
              pid != ProcessInfo.processInfo.processIdentifier
        else { return }
        pendingObservers.insert(pid)
        Task { [weak self] in
            let observer = await Task.detached(priority: .utility) { AppWindowObserver.make(pid: pid) }.value
            guard let self else { return }
            self.pendingObservers.remove(pid)
            guard let observer, Self.isRunning(pid) else { return }
            observer.onEvent = { [weak self] name, element in
                self?.handle(notification: name, element: element, pid: pid)
            }
            observer.attach()
            self.observers[pid] = observer
            self.scheduleRefresh(pid: pid)   // 给已有窗口补注册窗口级通知
        }
    }

    private func handle(notification: String, element: AXUIElement, pid: pid_t) {
        log.debug("AX \(notification) pid=\(pid)")
        switch notification {
        case kAXFocusedWindowChangedNotification:
            stampFocus(of: element)
        case kAXTitleChangedNotification:
            // 终端、浏览器等会频繁改标题：只更新这一个窗口，不重读整个应用（性能检查发现的热点）。
            updateTitle(of: element, pid: pid)
        default:
            scheduleRefresh(pid: pid)   // 新建 / 关闭 / 最小化 / 还原
        }
    }

    private func updateTitle(of element: AXUIElement, pid: pid_t) {
        Task { [weak self] in
            let (id, title) = await Task.detached(priority: .utility) { () -> (CGWindowID?, String?) in
                (element.windowID, element.attribute(kAXTitleAttribute))
            }.value
            guard let self, let id, let title,
                  var list = self.windowsByPID[pid],
                  let index = list.firstIndex(where: { $0.id == id }),
                  list[index].title != title
            else { return }
            list[index].title = title
            self.windowsByPID[pid] = list
            self.onChange?()
        }
    }

    // MARK: - 最近使用顺序

    /// Bee 自己切换到某窗口。
    func noteFocused(_ id: CGWindowID) {
        apply(stamp: takeStamp(), to: id)
    }

    /// 切换到某个应用：它的焦点窗口没变，不会有 AX 焦点通知，所以主动查询。
    private func noteAppActivated(_ pid: pid_t) {
        let stamp = takeStamp()
        Task { [weak self] in
            let id = await Task.detached(priority: .userInitiated) { () -> CGWindowID? in
                let focused: AXUIElement? = AXUIElementCreateApplication(pid).attribute(kAXFocusedWindowAttribute)
                return focused?.windowID
            }.value
            if let id { self?.apply(stamp: stamp, to: id) }
        }
    }

    /// 戳在事件到达时就取好，窗口 ID 异步查询（是跨进程调用），保证顺序与事件顺序一致。
    private func stampFocus(of element: AXUIElement) {
        let stamp = takeStamp()
        Task { [weak self] in
            let id = await Task.detached(priority: .userInitiated) { element.windowID }.value
            if let id { self?.apply(stamp: stamp, to: id) }
        }
    }

    private func takeStamp() -> Int {
        defer { nextStamp += 1 }
        return nextStamp
    }

    private func apply(stamp: Int, to id: CGWindowID) {
        if (focusStamps[id] ?? 0) < stamp { focusStamps[id] = stamp }
    }

    /// 首次读取后，用屏幕前后层级给现有窗口一个初始顺序（Bee 启动前的使用历史无从得知）。
    private func seedStampsIfNeeded() {
        guard !seeded else { return }
        seeded = true
        for id in WindowEnumerator.onScreenOrder().reversed() where focusStamps[id] == nil {
            focusStamps[id] = takeStamp()
        }
    }

    private func pruneStamps() {
        let live = Set(windows.map(\.id))
        guard focusStamps.count > live.count * 2 + 100 else { return }
        focusStamps = focusStamps.filter { live.contains($0.key) }
    }

    /// 按最近使用排序：有焦点记录的按记录先后；没有记录的（如从未获得过焦点的最小化窗口）
    /// 排在后面，按屏幕前后层级，再按标题。
    func recencyOrdered(_ list: [WindowInfo]? = nil) -> [WindowInfo] {
        let zIndex = Dictionary(
            WindowEnumerator.onScreenOrder().enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return (list ?? windows).sorted { a, b in
            switch (focusStamps[a.id], focusStamps[b.id]) {
            case let (sa?, sb?): return sa > sb
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                switch (zIndex[a.id], zIndex[b.id]) {
                case let (za?, zb?): return za < zb
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return a.displayTitle < b.displayTitle
                }
            }
        }
    }

    // MARK: - 其他

    func icon(for pid: pid_t) -> NSImage? {
        if let icon = icons[pid] { return icon }
        let icon = NSRunningApplication(processIdentifier: pid)?.icon
        icons[pid] = icon
        return icon
    }

    private func runningApps() -> [AppRef] {
        let own = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .map { AppRef(pid: $0.processIdentifier, name: $0.localizedName ?? "", bundleID: $0.bundleIdentifier, isHidden: $0.isHidden) }
    }

    private static func isRunning(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return !app.isTerminated
    }
}

extension Duration {
    /// 便于日志输出的毫秒数
    nonisolated var milliseconds: Int {
        Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000)
    }
}
