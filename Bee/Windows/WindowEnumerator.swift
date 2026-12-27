import AppKit
import ApplicationServices

/// 一个可切换的窗口。
nonisolated struct WindowInfo: Identifiable, @unchecked Sendable {   // AXUIElement 是线程安全的 CF 对象
    let id: CGWindowID
    let pid: pid_t
    let element: AXUIElement
    let appName: String
    let bundleID: String?
    /// 可变：改标题通知到达时只更新这一项（见 WindowStore.updateTitle）
    var title: String
    /// 窗口位置和大小，Quartz 全局坐标（左上角为原点）。最小化窗口为最小化前的位置。
    let frame: CGRect?
    let isMinimized: Bool
    let isAppHidden: Bool
    /// 是否在当前桌面上（最小化窗口算在当前桌面）
    let isOnCurrentSpace: Bool

    var displayTitle: String { title.isEmpty ? appName : title }
}

/// 参与枚举的应用（在主线程从 NSWorkspace 取得，再交给后台线程）。
nonisolated struct AppRef: Sendable {
    let pid: pid_t
    let name: String
    let bundleID: String?
    let isHidden: Bool
    /// 是否为菜单栏 / 无 Dock 图标应用（activationPolicy == .accessory）。
    let isAccessory: Bool
}

/// 一次枚举的输入与输出，用来在多次枚举之间缓存「其他桌面上的窗口」的 AX 对象。
nonisolated struct EnumerationCache: @unchecked Sendable {
    /// 上次已经拿到的窗口 AX 对象（含其他桌面的），优先复用，避免重复暴力查找。
    var knownElements: [CGWindowID: AXUIElement] = [:]
    /// 查找过但找不到对应 AX 对象的窗口（多半是应用的内部窗口），暂不重试。
    var unresolvable: Set<CGWindowID> = []
}

nonisolated struct EnumerationResult: @unchecked Sendable {
    var windows: [WindowInfo] = []
    /// 本次实际执行过 AX 查询的应用 PID（含命中预筛选的 .accessory 候选应用）。
    var checkedPIDs: Set<pid_t> = []
    /// 本次新发现找不到 AX 对象的窗口
    var unresolvable: Set<CGWindowID> = []
}

/// 枚举窗口。所有方法可在后台线程调用。
///
/// 当前桌面的窗口用公开的 AX API（kAXWindows）；其他桌面（含全屏）的窗口由 `Spaces` 私有 API 补齐。
/// 私有 API 不可用时退回只看当前桌面。
nonisolated enum WindowEnumerator {
    /// 已知只在后台挂系统级容器 / 占位的系统 UIElement 进程，不做窗口枚举。
    static let ignoredAccessoryBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.WindowManager",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.Spotlight",
        "com.apple.SystemUIServer",
        "com.apple.wallpaper.agent",
        "com.apple.universalcontrol",
        "com.apple.loginwindow",
        "com.apple.screencaptureui",
    ]

    static func isIgnoredAccessory(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return ignoredAccessoryBundleIDs.contains(bundleID)
    }

    /// `apps` 中的应用一定会被枚举（普通应用及已在追踪的菜单栏应用）。
    /// `accessoryCandidates` 为尚未追踪的 `.accessory` 应用：先用 `Spaces.snapshot()`（失败时退回
    /// `CGWindowListCopyWindowInfo`）预筛选出此刻真有 layer 0 窗口的进程，再按需做 AX 查询。
    /// `observers` 中有对应应用的，顺便给每个窗口注册窗口级通知（关闭、改标题、最小化）。
    static func enumerate(
        apps: [AppRef],
        accessoryCandidates: [AppRef] = [],
        observers: [pid_t: AppWindowObserver] = [:],
        cache: EnumerationCache = EnumerationCache()
    ) -> EnumerationResult {
        let snapshot = Spaces.snapshot()
        var targets = apps
        if !accessoryCandidates.isEmpty {
            let activeOwnerPIDs = snapshot.map { Set($0.windowOwners.values) } ?? normalLayerWindowOwnerPIDs()
            targets += accessoryCandidates.filter { activeOwnerPIDs.contains($0.pid) }
        }

        var result = EnumerationResult()
        for app in targets {
            result.checkedPIDs.insert(app.pid)
            result.windows += windows(of: app, observer: observers[app.pid], snapshot: snapshot,
                                      cache: cache, unresolvable: &result.unresolvable)
        }
        return result
    }

    private static func windows(
        of app: AppRef,
        observer: AppWindowObserver?,
        snapshot: Spaces.Snapshot?,
        cache: EnumerationCache,
        unresolvable: inout Set<CGWindowID>
    ) -> [WindowInfo] {
        // 1. 当前桌面：公开 API
        var elements: [CGWindowID: AXUIElement] = [:]
        let appElement = AXUIElementCreateApplication(app.pid)
        for element in appElement.attribute(kAXWindowsAttribute, as: [AXUIElement].self) ?? [] {
            // 只要普通窗口和对话框；排除浮动面板、工具条、菜单等。
            let subrole: String? = element.attribute(kAXSubroleAttribute)
            guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole,
                  let id = element.windowID
            else { continue }
            elements[id] = element
        }

        // 2. 其他桌面：先复用缓存的 AX 对象，仍缺的再暴力查找
        if let snapshot {
            let offSpace = Set(snapshot.windowOwners.filter { $0.value == app.pid }.keys).subtracting(elements.keys)
            var missing = Set<CGWindowID>()
            for id in offSpace {
                if let element = cache.knownElements[id], (element.attribute(kAXRoleAttribute) as String?) != nil {
                    elements[id] = element
                } else if !cache.unresolvable.contains(id) {
                    missing.insert(id)
                }
            }
            if !missing.isEmpty {
                let found = Spaces.windowElements(pid: app.pid, wanted: missing)
                elements.merge(found) { current, _ in current }
                unresolvable.formUnion(missing.subtracting(found.keys))
            }
        }

        return elements.compactMap { id, element in
            let frame = element.frame
            let isMinimized: Bool = element.attribute(kAXMinimizedAttribute) ?? false
            // 排除零尺寸 / 1×1 的隐形占位窗口（最小化窗口不按尺寸排除）。
            if !isMinimized, let frame, frame.width <= 1 || frame.height <= 1 {
                return nil
            }
            observer?.watch(window: element)
            return WindowInfo(
                id: id,
                pid: app.pid,
                element: element,
                appName: app.name,
                bundleID: app.bundleID,
                title: element.attribute(kAXTitleAttribute) ?? "",
                frame: frame,
                isMinimized: isMinimized,
                isAppHidden: app.isHidden,
                isOnCurrentSpace: snapshot?.isOnCurrentSpace(id) ?? true
            )
        }
    }

    /// 公开 API 退路（Spaces.snapshot 不可用时）：列出所有 layer 0 窗口的所属进程。
    private static func normalLayerWindowOwnerPIDs() -> Set<pid_t> {
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        var pids = Set<pid_t>()
        for info in list {
            guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            else { continue }
            pids.insert(pid)
        }
        return pids
    }

    /// 屏幕上可见窗口的前后顺序（最前面的在最前）。
    /// 很快（几毫秒），且不需要屏幕录制权限（只读 ID 和层级，不读标题）。
    static func onScreenOrder() -> [CGWindowID] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 else { return nil }
            return (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
    }
}
