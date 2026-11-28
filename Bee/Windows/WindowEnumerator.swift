import AppKit
import ApplicationServices

/// 一个可切换的窗口。
nonisolated struct WindowInfo: Identifiable, @unchecked Sendable {   // AXUIElement 是线程安全的 CF 对象
    let id: CGWindowID
    let pid: pid_t
    let element: AXUIElement
    let appName: String
    let bundleID: String?
    let title: String
    /// 窗口位置和大小，Quartz 全局坐标（左上角为原点）。最小化窗口为最小化前的位置。
    let frame: CGRect?
    let isMinimized: Bool
    let isAppHidden: Bool

    var displayTitle: String { title.isEmpty ? appName : title }
}

/// 参与枚举的应用（在主线程从 NSWorkspace 取得，再交给后台线程）。
nonisolated struct AppRef: Sendable {
    let pid: pid_t
    let name: String
    let bundleID: String?
    let isHidden: Bool
}

/// 通过辅助功能 API 枚举窗口。所有方法可在后台线程调用。
///
/// 已知限制：AX 只返回**当前桌面（Space）**上的窗口和最小化窗口，
/// 其他桌面上的窗口要用私有 API 才能拿到（FEATURES §1「识别窗口所在 Space」）。
nonisolated enum WindowEnumerator {
    /// `observers` 中有对应应用的，顺便给每个窗口注册窗口级通知（关闭、改标题、最小化）。
    static func enumerate(apps: [AppRef], observers: [pid_t: AppWindowObserver] = [:]) -> [WindowInfo] {
        apps.flatMap { windows(of: $0, observer: observers[$0.pid]) }
    }

    private static func windows(of app: AppRef, observer: AppWindowObserver?) -> [WindowInfo] {
        let appElement = AXUIElementCreateApplication(app.pid)
        guard let elements: [AXUIElement] = appElement.attribute(kAXWindowsAttribute) else { return [] }
        return elements.compactMap { element in
            // 只要普通窗口和对话框；排除浮动面板、工具条、菜单等。
            let subrole: String? = element.attribute(kAXSubroleAttribute)
            guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole,
                  let id = element.windowID
            else { return nil }
            observer?.watch(window: element)
            return WindowInfo(
                id: id,
                pid: app.pid,
                element: element,
                appName: app.name,
                bundleID: app.bundleID,
                title: element.attribute(kAXTitleAttribute) ?? "",
                frame: element.frame,
                isMinimized: element.attribute(kAXMinimizedAttribute) ?? false,
                isAppHidden: app.isHidden
            )
        }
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
