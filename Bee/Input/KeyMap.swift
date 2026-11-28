/// 物理按键码（ANSI 键盘，与输入法 / 修饰键无关）。
/// 一律用 keyCode 判断按键，不用字符：按住 ⌥ 时字符会变成 å ß 等。
nonisolated enum KeyCode {
    static let tab: Int64 = 48
    static let returnKey: Int64 = 36
    static let keypadEnter: Int64 = 76
    static let escape: Int64 = 53
    static let space: Int64 = 49
    static let delete: Int64 = 51
    static let left: Int64 = 123
    static let right: Int64 = 124
    static let down: Int64 = 125
    static let up: Int64 = 126

    /// QWERTY 布局下字母键的 keyCode → 字母。非 QWERTY 布局适配见 FEATURES §3（P2）。
    static let letters: [Int64: Character] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t",
        31: "o", 32: "u", 34: "i", 35: "p", 37: "l", 38: "j", 40: "k", 45: "n", 46: "m",
    ]
}
