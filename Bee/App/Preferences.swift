import Foundation
import Observation

/// 用户设置，保存在 UserDefaults（~/Library/Preferences/com.morus.Bee.plist）。
/// 完整设置项见 FEATURES §7，设置界面在 M3。
@Observable
final class Preferences {
    private enum Key {
        static let ignoreMouseHover = "ignoreMouseHover"
    }

    /// 开启后鼠标悬停不改变选中项（避免面板弹出在鼠标下方时误选），点击仍有效。
    var ignoreMouseHover: Bool {
        didSet { UserDefaults.standard.set(ignoreMouseHover, forKey: Key.ignoreMouseHover) }
    }

    /// 呼出延迟：快速按下松开 ⌥Tab 时不显示面板，直接切换（避免闪烁）。M3 做成可设置。
    let showDelay: Duration = .milliseconds(100)

    init() {
        UserDefaults.standard.register(defaults: [Key.ignoreMouseHover: true])
        ignoreMouseHover = UserDefaults.standard.bool(forKey: Key.ignoreMouseHover)
    }
}
