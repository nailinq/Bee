/// 物理按键码（ANSI 键盘，与输入法 / 修饰键无关）。
/// 一律用 keyCode 判断按键，不用字符：按住 ⌥ 时字符会变成 å ß 等。
nonisolated enum KeyCode {
    static let tab: Int64 = 48
    static let returnKey: Int64 = 36
    static let keypadEnter: Int64 = 76
    static let escape: Int64 = 53
    static let space: Int64 = 49
    static let delete: Int64 = 51
    static let forwardDelete: Int64 = 117
    static let left: Int64 = 123
    static let right: Int64 = 124
    static let down: Int64 = 125
    static let up: Int64 = 126

    /// 纯修饰键本身的 keyCode（左右 ⌘/⌥/⌃/⇧、Caps Lock、Fn），录制组合键时忽略。
    static let modifierKeyCodes: Set<Int64> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    /// 功能键 F1–F20（可单独作为 Stick 快捷键，不会干扰日常输入）。
    static let functionKeyCodes: Set<Int64> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
        105, 107, 113, 106, 64, 79, 80, 90,
    ]

    /// QWERTY 布局下字母键的 keyCode → 字母。非 QWERTY 布局适配见 FEATURES §3（P2）。
    static let letters: [Int64: Character] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t",
        31: "o", 32: "u", 34: "i", 35: "p", 37: "l", 38: "j", 40: "k", 45: "n", 46: "m",
    ]

    /// 供设置界面和菜单栏展示的按键名称。
    static func displayName(for keyCode: Int64) -> String {
        if let letter = letters[keyCode] { return String(letter).uppercased() }
        return specialNames[keyCode] ?? "Key(\(keyCode))"
    }

    private static let specialNames: [Int64: String] = [
        // 常用控制键与方向键
        tab: "Tab",
        space: "Space",
        returnKey: "↩",
        keypadEnter: "⌤",
        escape: "Esc",
        delete: "⌫",
        forwardDelete: "⌦",
        left: "←",
        right: "→",
        down: "↓",
        up: "↑",
        115: "↖",
        119: "↘",
        116: "⇞",
        121: "⇟",
        // 主键盘数字键
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5",
        22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
        // 符号键（ANSI 布局）
        50: "`", 27: "-", 24: "=", 33: "[", 30: "]", 42: "\\",
        41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 10: "§",
        // 功能键
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18",
        80: "F19", 90: "F20",
        // 小键盘
        82: "Num0", 83: "Num1", 84: "Num2", 85: "Num3", 86: "Num4",
        87: "Num5", 88: "Num6", 89: "Num7", 91: "Num8", 92: "Num9",
        65: "Num.", 67: "Num*", 69: "Num+", 75: "Num/", 78: "Num-", 81: "Num=", 71: "Clear",
    ]
}
