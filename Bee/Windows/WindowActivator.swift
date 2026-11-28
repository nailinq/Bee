import AppKit
import ApplicationServices

/// 把指定窗口切到最前并获得焦点。
enum WindowActivator {
    static func focus(_ window: WindowInfo) {
        let app = NSRunningApplication(processIdentifier: window.pid)
        if app?.isHidden == true { app?.unhide() }

        let element = window.element
        let pid = window.pid
        let unminimize = window.isMinimized
        // AX 调用可能被卡住的应用阻塞，放到后台线程，避免拖慢全局键盘监听。
        Task.detached(priority: .userInitiated) {
            if unminimize { element.set(kAXMinimizedAttribute, kCFBooleanFalse) }
            // 先在应用内部把它设为主窗口并抬到最前，再把应用切到前台。
            // 用 AX 的 frontmost 而非 NSRunningApplication.activate()：
            // 后者在 macOS 14+ 受「协作式激活」限制，后台应用发起时可能被系统拒绝。
            element.set(kAXMainAttribute, kCFBooleanTrue)
            element.perform(kAXRaiseAction)
            AXUIElementCreateApplication(pid).set(kAXFrontmostAttribute, kCFBooleanTrue)
            element.perform(kAXRaiseAction)
        }
    }

    /// 把应用切到前台（不指定窗口），例如它正在弹窗询问是否保存。
    static func activateApp(pid: pid_t) {
        Task.detached(priority: .userInitiated) {
            AXUIElementCreateApplication(pid).set(kAXFrontmostAttribute, kCFBooleanTrue)
        }
    }
}
