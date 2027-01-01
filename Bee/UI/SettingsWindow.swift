import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// 设置窗口。菜单栏应用没有常规窗口，这里用 AppKit 手动管理（同权限引导窗口）。
final class SettingsWindowController {
    private let window: NSWindow

    init(prefs: Preferences, permissions: Permissions) {
        window = NSWindow(
            contentViewController: NSHostingController(
                rootView: SettingsView(prefs: prefs, permissions: permissions)
            )
        )
        window.title = "Bee 设置"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
    }

    func show() {
        if !window.isVisible { window.center() }
        WindowPresenter.present(window)
    }
}

private struct SettingsView: View {
    @Bindable var prefs: Preferences
    let permissions: Permissions

    var body: some View {
        Form {
            Section("通用") {
                LaunchAtLoginToggle()
            }

            Section("快捷键") {
                LabeledContent("切换窗口", value: "⌥Tab")
                LabeledContent("直接打开 Stick 模式", value: "双击 ⌘")
                MillisecondsSlider(
                    title: "双击 ⌘ 间隔",
                    value: $prefs.doubleCommandIntervalMs, range: 200...500, step: 50,
                    note: "两次按下 ⌘ 的最长间隔。太短不容易触发，太长容易误触。"
                )
                MillisecondsSlider(
                    title: "呼出延迟",
                    value: $prefs.showDelayMs, range: 0...300, step: 25,
                    note: "在这段时间内松开 ⌥ 就直接切换、不显示面板，避免快速切换时闪一下。"
                )
            }

            Section("面板") {
                Picker("面板样式", selection: $prefs.panelStyle) {
                    ForEach(PanelStyle.allCases) { Text($0.title).tag($0) }
                }
                Toggle(isOn: $prefs.showThumbnails) {
                    Text("显示窗口缩略图")
                    Text("显示窗口内容预览。需要「屏幕录制」权限；未授权时自动使用图标样式。")
                }
                if prefs.showThumbnails && !permissions.screenRecording {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("未授予「屏幕录制」权限，授权后需重启 Bee 才能生效。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("前往授权") { permissions.requestScreenRecording() }
                            .controlSize(.small)
                        Button("重启 Bee") { permissions.relaunch() }
                            .controlSize(.small)
                    }
                }
                Picker("面板出现位置", selection: $prefs.panelPlacement) {
                    ForEach(PanelPlacement.allCases) { Text($0.title).tag($0) }
                }
                Picker("窗口范围", selection: $prefs.windowScope) {
                    ForEach(WindowScope.allCases) { Text($0.title).tag($0) }
                }
                Toggle("显示最小化的窗口", isOn: $prefs.showMinimized)
                Toggle("显示已隐藏应用的窗口", isOn: $prefs.showHiddenApps)
                Toggle(isOn: $prefs.ignoreMouseHover) {
                    Text("忽略鼠标悬停")
                    Text("鼠标悬停不改变选中项，避免面板弹出在鼠标下方时误选。点击仍然有效。")
                }
                Toggle(isOn: $prefs.mnemonicHints) {
                    Text("角标优先使用应用名首字母")
                    Text("例如 Chrome → C、微信 → X（拼音）。下次打开面板时生效。")
                }
            }

            Section {
                ExcludedAppsList(bundleIDs: $prefs.excludedBundleIDs)
            } header: {
                Text("排除的应用")
            } footer: {
                Text("这些应用的窗口不会出现在面板中。")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 680)
    }
}

/// 以毫秒为单位的滑块。
private struct MillisecondsSlider: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                Text("\(value) ms").monospacedDigit()
            }
            Slider(
                value: Binding(get: { Double(value) }, set: { value = Int($0) }),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: Double(step)
            )
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// 开机自启动。状态以系统为准（用户也可能在「系统设置 › 通用 › 登录项」里改），不存在 UserDefaults。
private struct LaunchAtLoginToggle: View {
    @State private var isOn = SMAppService.mainApp.status == .enabled
    @State private var message: String?

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: update)) {
            Text("开机自启动")
            if let message {
                Text(message).foregroundStyle(.orange)
            }
        }
    }

    private func update(_ enable: Bool) {
        let service = SMAppService.mainApp
        do {
            if enable { try service.register() } else { try service.unregister() }
            message = nil
        } catch {
            message = "设置失败：\(error.localizedDescription)"
        }
        if service.status == .requiresApproval {
            message = "需要在「系统设置 › 通用 › 登录项」中允许 Bee"
            SMAppService.openSystemSettingsLoginItems()
        }
        isOn = service.status == .enabled
    }
}

/// 排除的应用列表：可从正在运行的应用中选，或从「应用程序」文件夹选。
private struct ExcludedAppsList: View {
    @Binding var bundleIDs: [String]

    var body: some View {
        if bundleIDs.isEmpty {
            Text("暂无").foregroundStyle(.secondary)
        }
        ForEach(bundleIDs, id: \.self) { id in
            HStack {
                Image(nsImage: Self.icon(for: id)).resizable().frame(width: 20, height: 20)
                Text(Self.name(for: id))
                Spacer()
                Button {
                    bundleIDs.removeAll { $0 == id }
                } label: {
                    Image(systemName: "minus.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
            }
        }
        HStack {
            Menu("添加正在运行的应用") {
                ForEach(runningApps, id: \.bundleIdentifier) { app in
                    Button(app.localizedName ?? app.bundleIdentifier ?? "") {
                        add(app.bundleIdentifier)
                    }
                }
            }
            .fixedSize()
            Button("从应用程序文件夹选择…", action: chooseFromFolder)
        }
    }

    private var runningApps: [NSRunningApplication] {
        let own = Bundle.main.bundleIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != own }
            .filter { !bundleIDs.contains($0.bundleIdentifier!) }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    private func add(_ id: String?) {
        guard let id, !bundleIDs.contains(id) else { return }
        bundleIDs.append(id)
    }

    private func chooseFromFolder() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { add(Bundle(url: url)?.bundleIdentifier) }
    }

    private static func appURL(for id: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    }

    private static func name(for id: String) -> String {
        guard let url = appURL(for: id) else { return id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private static func icon(for id: String) -> NSImage {
        guard let url = appURL(for: id) else { return NSImage(systemSymbolName: "app", accessibilityDescription: nil)! }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
