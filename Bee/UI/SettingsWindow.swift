import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// 设置窗口的分页。
enum SettingsTab: String, CaseIterable {
    case general
    case panel
    case permissions

    var title: String {
        switch self {
        case .general: "通用"
        case .panel: "面板"
        case .permissions: "权限"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .panel: "macwindow"
        case .permissions: "checkmark.shield"
        }
    }

    var contentSize: NSSize {
        switch self {
        case .general: NSSize(width: 520, height: 440)
        case .panel: NSSize(width: 520, height: 540)
        case .permissions: NSSize(width: 520, height: 310)
        }
    }
}

/// 统一设置窗口（含权限引导分页）。菜单栏应用没有常规窗口，这里用 AppKit 手动管理。
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let tabs: SettingsTabViewController
    private let permissions: Permissions
    private let recorder: ShortcutRecorder

    init(prefs: Preferences, permissions: Permissions, recorder: ShortcutRecorder) {
        self.permissions = permissions
        self.recorder = recorder
        let tabController = SettingsTabViewController(
            prefs: prefs,
            permissions: permissions,
            recorder: recorder
        )
        tabs = tabController
        window = NSWindow(contentViewController: tabController)
        super.init()
        window.title = "Bee 设置"
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.delegate = self
    }

    func show(tab: SettingsTab? = nil) {
        let wasVisible = window.isVisible
        if let tab {
            tabs.select(tab, animated: wasVisible)
        } else if !wasVisible, tabs.currentTab == .permissions, permissions.accessibility {
            // 首次启动引导完权限并关闭窗口后，下次点「设置…」回到「通用」。
            tabs.select(.general, animated: false)
        } else if !wasVisible {
            tabs.syncWindowSize(animated: false)
        }
        if !wasVisible { window.center() }
        WindowPresenter.present(window)
    }

    func windowDidResignKey(_ notification: Notification) {
        recorder.cancel()
    }

    func windowWillClose(_ notification: Notification) {
        recorder.cancel()
    }
}

/// 用 AppKit 原生工具栏分页（.toolbar）承载各 SwiftUI 设置页，并在切换时平滑调整窗口高度。
private final class SettingsTabViewController: NSTabViewController {
    private let recorder: ShortcutRecorder

    var currentTab: SettingsTab {
        SettingsTab.allCases.indices.contains(selectedTabViewItemIndex)
            ? SettingsTab.allCases[selectedTabViewItemIndex]
            : .general
    }

    init(prefs: Preferences, permissions: Permissions, recorder: ShortcutRecorder) {
        self.recorder = recorder
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        canPropagateSelectedChildViewControllerTitle = false

        addTab(.general, rootView: GeneralSettingsView(prefs: prefs, recorder: recorder))
        addTab(.panel, rootView: PanelSettingsView(prefs: prefs, permissions: permissions))
        addTab(.permissions, rootView: PermissionsSettingsView(prefs: prefs, permissions: permissions))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func addTab<Content: View>(_ tab: SettingsTab, rootView: Content) {
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        hosting.preferredContentSize = tab.contentSize

        let item = NSTabViewItem(viewController: hosting)
        item.label = tab.title
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
        item.identifier = tab.rawValue
        addTabViewItem(item)
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        recorder.cancel()
        super.tabView(tabView, didSelect: tabViewItem)
        syncWindowSize(animated: view.window?.isVisible == true)
    }

    func select(_ tab: SettingsTab, animated: Bool) {
        guard let index = SettingsTab.allCases.firstIndex(of: tab) else { return }
        if selectedTabViewItemIndex != index {
            recorder.cancel()
            selectedTabViewItemIndex = index
        }
        syncWindowSize(animated: animated)
    }

    func syncWindowSize(animated: Bool) {
        guard let window = view.window else { return }
        let target = currentTab.contentSize
        if !animated {
            window.setContentSize(target)
            return
        }
        let newFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: target)).size
        var frame = window.frame
        frame.origin.y += frame.height - newFrameSize.height
        frame.size = newFrameSize
        window.setFrame(frame, display: true, animate: true)
    }
}

// MARK: - 通用

private enum StickTriggerKind: String, CaseIterable, Identifiable {
    case doubleTap
    case combo
    case disabled

    var id: Self { self }

    var title: String {
        switch self {
        case .doubleTap: "双击修饰键"
        case .combo: "组合键"
        case .disabled: "关闭"
        }
    }
}

private struct GeneralSettingsView: View {
    @Bindable var prefs: Preferences
    let recorder: ShortcutRecorder

    @State private var errorMessage: String?
    /// 用户刚把 Stick 触发方式切到「组合键」但尚未录入时保持选中状态，取消录制时自动回退。
    @State private var pendingStickCombo = false

    private var stickKindBinding: Binding<StickTriggerKind> {
        Binding(
            get: {
                if pendingStickCombo { return .combo }
                switch prefs.stickShortcut {
                case .doubleTap: return .doubleTap
                case .combo: return .combo
                case .disabled: return .disabled
                }
            },
            set: { newKind in
                errorMessage = nil
                switch newKind {
                case .doubleTap:
                    pendingStickCombo = false
                    recorder.cancel()
                    if prefs.stickShortcut.doubleTapModifier == nil {
                        prefs.stickShortcut = .doubleTap(.command)
                    }
                case .combo:
                    if prefs.stickShortcut.comboShortcut != nil {
                        pendingStickCombo = false
                    } else {
                        pendingStickCombo = true
                        startRecordingStickCombo()
                    }
                case .disabled:
                    pendingStickCombo = false
                    recorder.cancel()
                    prefs.stickShortcut = .disabled
                }
            }
        )
    }

    private var stickDoubleTapModifierBinding: Binding<ModifierKey> {
        Binding(
            get: { prefs.stickShortcut.doubleTapModifier ?? .command },
            set: {
                errorMessage = nil
                prefs.stickShortcut = .doubleTap($0)
            }
        )
    }

    var body: some View {
        Form {
            Section("通用") {
                LaunchAtLoginToggle()
            }

            Section {
                LabeledContent("切换窗口") {
                    HStack(spacing: 6) {
                        ShortcutRecorderButton(
                            displayText: prefs.switchShortcut.displayString,
                            isRecording: recorder.isRecording(.switchShortcut),
                            liveModifiers: recorder.liveModifiers,
                            action: toggleRecordingSwitch
                        )
                        if prefs.switchShortcut != .defaultSwitch {
                            ResetShortcutButton(helpText: "恢复默认（\(KeyShortcut.defaultSwitch.displayString)）") {
                                resetSwitchShortcut()
                            }
                        }
                    }
                }

                LabeledContent("直接打开 Stick 模式") {
                    HStack(spacing: 6) {
                        Picker("", selection: stickKindBinding) {
                            ForEach(StickTriggerKind.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()

                        if stickKindBinding.wrappedValue == .doubleTap {
                            Picker("", selection: stickDoubleTapModifierBinding) {
                                ForEach(ModifierKey.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        } else if stickKindBinding.wrappedValue == .combo {
                            ShortcutRecorderButton(
                                displayText: prefs.stickShortcut.comboShortcut?.displayString ?? "点击录制",
                                isRecording: recorder.isRecording(.stickCombo),
                                liveModifiers: recorder.liveModifiers,
                                action: toggleRecordingStickCombo
                            )
                        }

                        if prefs.stickShortcut != .defaultStick, !pendingStickCombo {
                            ResetShortcutButton(helpText: "恢复默认（\(StickShortcut.defaultStick.displayString)）") {
                                resetStickShortcut()
                            }
                        }
                    }
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if recorder.isRecording, !recorder.usingGlobalTap {
                    Text("当前处于暂停或未授予辅助功能权限状态，无法录制 ⌘Tab 等系统快捷键。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if KeyCode.letters[prefs.switchShortcut.keyCode] != nil {
                    Text("提示：切换快捷键使用字母键时，按住 \(prefs.switchShortcut.modifiers.symbols) 期间该字母用于切换窗口，不触发角标定位。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let mod = prefs.stickShortcut.doubleTapModifier {
                    MillisecondsSlider(
                        title: "双击 \(mod.symbol) 间隔",
                        value: $prefs.doubleTapIntervalMs, range: 200...500, step: 50,
                        note: "两次按下 \(mod.symbol) 的最长间隔。太短不容易触发，太长容易误触。"
                    )
                }

                MillisecondsSlider(
                    title: "呼出延迟",
                    value: $prefs.showDelayMs, range: 0...300, step: 25,
                    note: "在这段时间内松开 \(prefs.switchShortcut.modifiers.symbols) 就直接切换、不显示面板，避免快速切换时闪一下。"
                )
            } header: {
                Text("快捷键")
            } footer: {
                Text(shortcutFooterText)
            }
        }
        .formStyle(.grouped)
        .onDisappear {
            recorder.cancel()
        }
    }

    private var shortcutFooterText: String {
        if !prefs.switchShortcut.modifiers.contains(.shift) {
            return "按住 \(prefs.switchShortcut.modifiers.symbols) 期间可继续按 \(prefs.switchShortcut.displayString) 切换，加按 ⇧ 反向移动；录制时按 Esc 取消。"
        }
        return "点击快捷键按钮后按下新组合键即可修改；录制时按 Esc 取消。"
    }

    private func toggleRecordingSwitch() {
        errorMessage = nil
        if recorder.isRecording(.switchShortcut) {
            recorder.cancel()
            return
        }
        recorder.start(
            target: .switchShortcut,
            onCapture: { captured in
                handleCapturedSwitch(captured)
            }
        )
    }

    private func handleCapturedSwitch(_ captured: KeyShortcut) {
        if captured.keyCode == KeyCode.escape {
            errorMessage = "不能使用 Esc 作为快捷键（Esc 用于取消切换）。"
            return
        }
        if !captured.isValidForSwitch {
            errorMessage = "切换快捷键必须包含 ⌘、⌥ 或 ⌃ 修饰键（松开修饰键时确认切换）。"
            return
        }
        if ShortcutValidator.conflicts(switchShortcut: captured, stickShortcut: prefs.stickShortcut) {
            errorMessage = "与「直接打开 Stick 模式」快捷键冲突，请更换其他组合键。"
            return
        }
        errorMessage = nil
        prefs.switchShortcut = captured
        recorder.finish()
    }

    private func toggleRecordingStickCombo() {
        errorMessage = nil
        if recorder.isRecording(.stickCombo) {
            recorder.cancel()
            return
        }
        startRecordingStickCombo()
    }

    private func startRecordingStickCombo() {
        recorder.start(
            target: .stickCombo,
            onCapture: { captured in
                handleCapturedStickCombo(captured)
            },
            onCancel: {
                pendingStickCombo = false
            }
        )
    }

    private func handleCapturedStickCombo(_ captured: KeyShortcut) {
        if captured.keyCode == KeyCode.escape {
            errorMessage = "不能使用 Esc 作为快捷键。"
            return
        }
        if !captured.isValidForStickCombo {
            errorMessage = "组合键需包含 ⌘、⌥ 或 ⌃ 修饰键，或使用功能键（F1–F20）。"
            return
        }
        if ShortcutValidator.conflicts(switchShortcut: prefs.switchShortcut, stickShortcut: .combo(captured)) {
            errorMessage = "与「切换窗口」快捷键（或其 ⇧ 反向组合）冲突，请更换其他组合键。"
            return
        }
        errorMessage = nil
        pendingStickCombo = false
        prefs.stickShortcut = .combo(captured)
        recorder.finish()
    }

    private func resetSwitchShortcut() {
        errorMessage = nil
        recorder.cancel()
        if ShortcutValidator.conflicts(switchShortcut: .defaultSwitch, stickShortcut: prefs.stickShortcut) {
            errorMessage = "恢复默认 \(KeyShortcut.defaultSwitch.displayString) 与当前 Stick 快捷键冲突，请先修改 Stick 快捷键。"
            return
        }
        prefs.switchShortcut = .defaultSwitch
    }

    private func resetStickShortcut() {
        errorMessage = nil
        pendingStickCombo = false
        recorder.cancel()
        prefs.stickShortcut = .defaultStick
    }
}

/// 可点击录制的快捷键按钮。
private struct ShortcutRecorderButton: View {
    let displayText: String
    let isRecording: Bool
    let liveModifiers: ShortcutModifiers
    let action: () -> Void

    private var labelText: String {
        guard isRecording else { return displayText }
        return liveModifiers.isEmpty ? "按下快捷键…" : "\(liveModifiers.symbols)…"
    }

    var body: some View {
        Button(action: action) {
            Text(labelText)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
                .frame(minWidth: 108, minHeight: 24)
                .padding(.horizontal, 10)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isRecording ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isRecording ? Color.accentColor : Color.primary.opacity(0.18),
                            lineWidth: isRecording ? 1.5 : 1
                        )
                )
        }
        .buttonStyle(.plain)
        .help(isRecording ? "按下新快捷键，或按 Esc 取消" : "点击修改快捷键")
    }
}

private struct ResetShortcutButton: View {
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help(helpText)
    }
}

// MARK: - 面板

private struct PanelSettingsView: View {
    @Bindable var prefs: Preferences
    let permissions: Permissions

    var body: some View {
        Form {
            Section("外观") {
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
            }

            Section("窗口与交互") {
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
    }
}

// MARK: - 权限

private struct PermissionsSettingsView: View {
    let prefs: Preferences
    let permissions: Permissions

    var body: some View {
        Form {
            Section {
                PermissionRow(
                    title: "辅助功能（必需）",
                    detail: "用于监听 \(prefs.switchShortcut.displayString)、读取和切换其他应用的窗口。授权后立即生效。",
                    granted: permissions.accessibility,
                    required: true,
                    action: permissions.requestAccessibility
                )
                PermissionRow(
                    title: "屏幕录制（可选）",
                    detail: "只用于显示窗口缩略图。授权后需要重启 Bee 才能生效。",
                    granted: permissions.screenRecording,
                    required: false,
                    action: permissions.requestScreenRecording
                )
            } header: {
                Text(headerText)
            } footer: {
                HStack {
                    Text("在系统设置里打开开关后，这里会自动更新。")
                    Spacer()
                    Button("重启 Bee", action: permissions.relaunch)
                        .controlSize(.small)
                }
                .padding(.top, 4)
            }
        }
        .formStyle(.grouped)
    }

    private var headerText: String {
        if !permissions.accessibility {
            return "Bee 需要授予「辅助功能」权限才能正常工作"
        }
        return "系统权限状态"
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let required: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: iconName)
                .font(.title2)
                .foregroundStyle(iconColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Text("已授权")
                    .foregroundStyle(.green)
                    .fontWeight(.medium)
            } else {
                Button("前往授权", action: action)
            }
        }
        .padding(.vertical, 4)
    }

    private var iconName: String {
        if granted { return "checkmark.circle.fill" }
        return required ? "exclamationmark.circle.fill" : "circle.dashed"
    }

    private var iconColor: Color {
        if granted { return .green }
        return required ? .orange : .secondary
    }
}

// MARK: - 通用控件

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
