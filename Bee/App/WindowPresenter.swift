import AppKit

/// 显示 Bee 自己的普通窗口（设置、权限引导），保证它出现在最前面。
///
/// 背景：Bee 是菜单栏应用（LSUIElement），平时不在前台。macOS 14 起是「协作式激活」，
/// `NSApp.activate()` 只是请求，系统可能拒绝（比如正赶上菜单栏菜单在收起），
/// 窗口就会被压在当前应用下面，看起来像没打开。对策：
/// 1. 等菜单收起后再激活：放到 RunLoop 回到 default 模式时执行（菜单跟踪期间处于另一种模式）。
/// 2. 即使激活被拒，也用 `orderFrontRegardless` 把窗口放到最前，点一下就能获得焦点。
/// 3. 窗口打开期间临时显示 Dock 图标（activation policy 改为 regular）：系统更愿意激活，
///    窗口被挡住时也能从 Dock 或 ⌘Tab 找回；所有这类窗口都关闭后恢复为菜单栏应用。
enum WindowPresenter {
    private static var openWindows: Set<ObjectIdentifier> = []
    private static var closeObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

    static func present(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        if closeObservers[id] == nil {
            closeObservers[id] = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in
                MainActor.assumeIsolated { windowClosed(id) }
            }
        }
        openWindows.insert(id)
        NSApp.setActivationPolicy(.regular)
        // LSUIElement 应用运行时切到 regular，Dock 不会自己加载图标（显示空白），要显式交给它。
        // 从 bundle 取系统解析好的图标（含 Icon Composer 的液态玻璃渲染）。
        NSApp.applicationIconImage = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)

        // 切换 activation policy 也要到下一轮 RunLoop 才生效，正好一起推迟。
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated {
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                window.orderFrontRegardless()
            }
        }
    }

    private static func windowClosed(_ id: ObjectIdentifier) {
        openWindows.remove(id)
        if openWindows.isEmpty {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
