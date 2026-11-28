import SwiftUI

struct MenuBarContent: View {
    let state: AppState

    var body: some View {
        Text(statusText)

        Toggle("暂停 Bee", isOn: Binding(
            get: { state.isPaused },
            set: { state.setPaused($0) }
        ))

        Button("设置…") { state.showSettings() }
            .keyboardShortcut(",")

        Button("权限设置…") { state.showOnboarding() }

        Divider()

        Button("退出 Bee") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var statusText: String {
        if !state.permissions.accessibility { return "⚠️ 需要辅助功能权限" }
        if state.isPaused { return "已暂停" }
        if !state.isListening { return "⚠️ 快捷键监听启动失败" }
        return "⌥Tab 监听中"
    }
}
