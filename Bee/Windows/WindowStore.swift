import AppKit
import os

/// 窗口缓存：常驻内存，后台增量刷新，呼出面板时直接用缓存（FEATURES §1）。
final class WindowStore {
    /// 最近一次枚举结果（未排序）。
    private(set) var windows: [WindowInfo] = []
    /// 刷新完成回调（主线程）。
    var onChange: (() -> Void)?

    /// Bee 切换过去的时间，用于给不在屏幕上的窗口（最小化 / 隐藏）排序。
    private var lastFocused: [CGWindowID: Date] = [:]
    private var icons: [pid_t: NSImage] = [:]
    private var refreshTask: Task<Void, Never>?
    private var needsAnotherRefresh = false
    private var debounceTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let log = Logger(subsystem: "com.morus.Bee", category: "Windows")

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            }
        }
        refresh()
    }

    /// 合并短时间内的多次刷新请求。
    func scheduleRefresh() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    func refresh() {
        if refreshTask != nil { needsAnotherRefresh = true; return }
        let apps = runningApps()
        refreshTask = Task { [weak self] in
            let start = Date()
            let result = await Task.detached(priority: .userInitiated) {
                WindowEnumerator.enumerate(apps: apps)
            }.value
            guard let self else { return }
            self.windows = result
            self.refreshTask = nil
            self.log.debug("enumerated \(result.count) windows in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            self.onChange?()
            if self.needsAnotherRefresh {
                self.needsAnotherRefresh = false
                self.refresh()
            }
        }
    }

    /// 按最近使用排序：屏幕上可见的窗口按前后层级（越靠前越近），
    /// 其余（最小化、隐藏）排在后面，按 Bee 最近切换时间排序。
    func recencyOrdered(_ list: [WindowInfo]? = nil) -> [WindowInfo] {
        let zIndex = Dictionary(
            WindowEnumerator.onScreenOrder().enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return (list ?? windows).sorted { a, b in
            switch (zIndex[a.id], zIndex[b.id]) {
            case let (za?, zb?): return za < zb
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                let ta = lastFocused[a.id] ?? .distantPast
                let tb = lastFocused[b.id] ?? .distantPast
                return ta != tb ? ta > tb : a.displayTitle < b.displayTitle
            }
        }
    }

    func noteFocused(_ id: CGWindowID) {
        lastFocused[id] = Date()
    }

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
            .map { AppRef(pid: $0.processIdentifier, name: $0.localizedName ?? "", isHidden: $0.isHidden) }
    }
}
