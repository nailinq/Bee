import SwiftUI

struct MenuBarContent: View {
    let state: AppState

    var body: some View {
        if !state.permissions.accessibility {
            Button("⚠️ 需要辅助功能权限…") { state.showSettings(tab: .permissions) }
        } else {
            Text(statusText)
        }

        Toggle("暂停 Bee", isOn: Binding(
            get: { state.isPaused },
            set: { state.setPaused($0) }
        ))

        Button("设置…") { state.showSettings() }
            .keyboardShortcut(",")

        Divider()

        Button("退出 Bee") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var statusText: String {
        if state.isPaused { return "已暂停" }
        if !state.isListening { return "⚠️ 快捷键监听启动失败" }
        return "\(state.prefs.switchShortcut.displayString) 监听中"
    }
}
