import SwiftUI

@main
struct BeeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("Bee", systemImage: "rectangle.stack") {
            MenuBarContent(state: appDelegate.state)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 菜单栏应用：不显示 Dock 图标，不出现在系统 ⌘Tab 中。
        NSApp.setActivationPolicy(.accessory)
        state.start()
    }
}
