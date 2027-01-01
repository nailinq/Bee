import Foundation
import Observation

/// 面板视觉材质样式。
enum PanelStyle: String, CaseIterable, Identifiable {
    case liquidGlass, frosted
    var id: Self { self }
    var title: String {
        switch self {
        case .liquidGlass: "液态玻璃（通透折射）"
        case .frosted: "磨砂玻璃（经典清晰）"
        }
    }
}

/// 面板出现在哪块屏幕。
enum PanelPlacement: String, CaseIterable, Identifiable {
    case mouseScreen, activeWindowScreen, mainScreen
    var id: Self { self }
    var title: String {
        switch self {
        case .mouseScreen: "鼠标所在的显示器"
        case .activeWindowScreen: "当前窗口所在的显示器"
        case .mainScreen: "主显示器"
        }
    }
}

/// 面板里列出哪些窗口。
enum WindowScope: String, CaseIterable, Identifiable {
    case all, currentSpace, currentDisplay
    var id: Self { self }
    var title: String {
        switch self {
        case .all: "所有窗口（含其他桌面和全屏）"
        case .currentSpace: "仅当前桌面"
        case .currentDisplay: "仅面板所在的显示器"
        }
    }
}

/// 用户设置，保存在 UserDefaults（~/Library/Preferences/com.mulpet.Bee.plist）。见 FEATURES §7。
@Observable
final class Preferences {
    /// 任一设置变化后调用（主线程），用于把新值同步给不直接读设置的模块。
    @ObservationIgnored var onChange: (() -> Void)?

    private enum Key {
        static let panelStyle = "panelStyle"
        static let showThumbnails = "showThumbnails"
        static let ignoreMouseHover = "ignoreMouseHover"
        static let showDelayMs = "showDelayMs"
        static let doubleCommandIntervalMs = "doubleCommandIntervalMs"
        static let showMinimized = "showMinimized"
        static let showHiddenApps = "showHiddenApps"
        static let windowScope = "windowScope"
        static let panelPlacement = "panelPlacement"
        static let mnemonicHints = "mnemonicHints"
        static let excludedBundleIDs = "excludedBundleIDs"
    }

    private let defaults = UserDefaults.standard

    var panelStyle: PanelStyle { didSet { save(panelStyle.rawValue, Key.panelStyle) } }
    /// 开启后面板显示各窗口的画面缩略图（需屏幕录制权限，未授权时自动退回图标样式）。
    var showThumbnails: Bool { didSet { save(showThumbnails, Key.showThumbnails) } }
    /// 开启后鼠标悬停不改变选中项（避免面板弹出在鼠标下方时误选），点击仍有效。
    var ignoreMouseHover: Bool { didSet { save(ignoreMouseHover, Key.ignoreMouseHover) } }
    /// 呼出延迟：快速按下松开 ⌥Tab 时不显示面板，直接切换（避免闪烁）。
    var showDelayMs: Int { didSet { save(showDelayMs, Key.showDelayMs) } }
    /// 双击 ⌘ 的判定间隔。
    var doubleCommandIntervalMs: Int { didSet { save(doubleCommandIntervalMs, Key.doubleCommandIntervalMs) } }
    var showMinimized: Bool { didSet { save(showMinimized, Key.showMinimized) } }
    var showHiddenApps: Bool { didSet { save(showHiddenApps, Key.showHiddenApps) } }
    var windowScope: WindowScope { didSet { save(windowScope.rawValue, Key.windowScope) } }
    var panelPlacement: PanelPlacement { didSet { save(panelPlacement.rawValue, Key.panelPlacement) } }
    /// 角标优先使用应用名首字母（中文用拼音首字母）。
    var mnemonicHints: Bool { didSet { save(mnemonicHints, Key.mnemonicHints) } }
    /// 不出现在面板中的应用。
    var excludedBundleIDs: [String] { didSet { save(excludedBundleIDs, Key.excludedBundleIDs) } }

    var showDelay: Duration { .milliseconds(showDelayMs) }

    init() {
        defaults.register(defaults: [
            Key.panelStyle: PanelStyle.liquidGlass.rawValue,
            Key.showThumbnails: false,
            Key.ignoreMouseHover: true,
            Key.showDelayMs: 100,
            Key.doubleCommandIntervalMs: 300,
            Key.showMinimized: true,
            Key.showHiddenApps: true,
            Key.windowScope: WindowScope.all.rawValue,
            Key.panelPlacement: PanelPlacement.mouseScreen.rawValue,
            Key.mnemonicHints: false,
            Key.excludedBundleIDs: [String](),
        ])
        panelStyle = PanelStyle(rawValue: defaults.string(forKey: Key.panelStyle) ?? "") ?? .liquidGlass
        showThumbnails = defaults.bool(forKey: Key.showThumbnails)
        ignoreMouseHover = defaults.bool(forKey: Key.ignoreMouseHover)
        showDelayMs = defaults.integer(forKey: Key.showDelayMs)
        doubleCommandIntervalMs = defaults.integer(forKey: Key.doubleCommandIntervalMs)
        showMinimized = defaults.bool(forKey: Key.showMinimized)
        showHiddenApps = defaults.bool(forKey: Key.showHiddenApps)
        windowScope = WindowScope(rawValue: defaults.string(forKey: Key.windowScope) ?? "") ?? .all
        panelPlacement = PanelPlacement(rawValue: defaults.string(forKey: Key.panelPlacement) ?? "") ?? .mouseScreen
        mnemonicHints = defaults.bool(forKey: Key.mnemonicHints)
        excludedBundleIDs = defaults.stringArray(forKey: Key.excludedBundleIDs) ?? []
    }

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        onChange?()
    }
}
