import AppKit
import SwiftUI

/// 权限引导窗口。菜单栏应用没有常规窗口，这里用 AppKit 手动管理。
final class OnboardingWindowController {
    private let window: NSWindow

    init(state: AppState) {
        window = NSWindow(contentViewController: NSHostingController(rootView: OnboardingView(state: state)))
        window.title = "Bee 权限设置"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
    }

    func show() {
        window.center()
        // accessory 应用默认不在前台，需要主动激活才能让窗口获得焦点。
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

struct OnboardingView: View {
    let state: AppState
    private var permissions: Permissions { state.permissions }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Bee 需要以下权限才能工作")
                .font(.title2.bold())

            PermissionRow(
                title: "辅助功能（必需）",
                detail: "用于监听 ⌥Tab、读取和切换其他应用的窗口。授权后立即生效。",
                granted: permissions.accessibility,
                action: ("前往授权", permissions.requestAccessibility)
            )

            PermissionRow(
                title: "屏幕录制（可选）",
                detail: "只用于显示窗口缩略图。授权后需要重启 Bee 才能生效。",
                granted: permissions.screenRecording,
                action: ("前往授权", permissions.requestScreenRecording)
            )

            HStack {
                Text("在系统设置里打开开关后，这里会自动更新。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重启 Bee", action: permissions.relaunch)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let action: (label: String, run: () -> Void)

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title2)
                .foregroundStyle(granted ? .green : .secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Text("已授权").foregroundStyle(.green)
            } else {
                Button(action.label, action: action.run)
            }
        }
    }
}
