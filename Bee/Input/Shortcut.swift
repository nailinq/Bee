import Foundation

/// 单个修饰键（用于「双击修饰键」和符号展示）。
nonisolated enum ModifierKey: String, CaseIterable, Codable, Identifiable, Hashable {
    case command
    case option
    case control
    case shift

    var id: Self { self }

    var symbol: String {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .command: "⌘"
        }
    }

    var title: String {
        switch self {
        case .command: "⌘ Command"
        case .option: "⌥ Option"
        case .control: "⌃ Control"
        case .shift: "⇧ Shift"
        }
    }

    var mask: ShortcutModifiers {
        switch self {
        case .control: .control
        case .option: .option
        case .shift: .shift
        case .command: .command
        }
    }
}

/// 快捷键使用的修饰键集合（纯逻辑，不依赖 CoreGraphics / AppKit）。
nonisolated struct ShortcutModifiers: OptionSet, Codable, Hashable {
    let rawValue: UInt8

    static let control = ShortcutModifiers(rawValue: 1 << 0)
    static let option  = ShortcutModifiers(rawValue: 1 << 1)
    static let shift   = ShortcutModifiers(rawValue: 1 << 2)
    static let command = ShortcutModifiers(rawValue: 1 << 3)

    static let primary: ShortcutModifiers = [.control, .option, .command]

    /// 是否至少包含 ⌃ / ⌥ / ⌘ 之一（仅 ⇧ + 普通键容易与正常打字冲突）。
    var hasPrimary: Bool { !isDisjoint(with: .primary) }

    /// 按 macOS 习惯顺序拼接修饰键符号：⌃⌥⇧⌘。
    var symbols: String {
        var result = ""
        if contains(.control) { result.append("⌃") }
        if contains(.option)  { result.append("⌥") }
        if contains(.shift)   { result.append("⇧") }
        if contains(.command) { result.append("⌘") }
        return result
    }
}

/// 切换快捷键匹配结果。
nonisolated enum SwitchMatch: Equatable {
    case forward
    case reverse
}

/// 组合快捷键（物理 keyCode + 修饰键）。
nonisolated struct KeyShortcut: Codable, Hashable {
    var keyCode: Int64
    var modifiers: ShortcutModifiers

    static let defaultSwitch = KeyShortcut(keyCode: KeyCode.tab, modifiers: .option)

    var displayString: String {
        modifiers.symbols + KeyCode.displayName(for: keyCode)
    }

    /// 作为「切换窗口」快捷键是否合法：必须包含 ⌘ / ⌥ / ⌃ 之一（松开时确认切换），且不能是 Esc 或纯修饰键。
    var isValidForSwitch: Bool {
        !KeyCode.modifierKeyCodes.contains(keyCode)
            && keyCode != KeyCode.escape
            && modifiers.hasPrimary
    }

    /// 作为「Stick 组合键」是否合法：允许主修饰键组合，或单独的功能键（F1–F20）。
    var isValidForStickCombo: Bool {
        !KeyCode.modifierKeyCodes.contains(keyCode)
            && keyCode != KeyCode.escape
            && (modifiers.hasPrimary || KeyCode.functionKeyCodes.contains(keyCode))
    }

    /// 匹配「切换窗口」快捷键：若配置本身不含 ⇧，加按 ⇧ 自动视为反向移动。
    func matchSwitch(keyCode: Int64, modifiers active: ShortcutModifiers) -> SwitchMatch? {
        guard self.keyCode == keyCode else { return nil }
        if modifiers.contains(.shift) {
            return active == modifiers ? .forward : nil
        }
        if active == modifiers { return .forward }
        if active == modifiers.union(.shift) { return .reverse }
        return nil
    }

    /// 精确匹配组合键（用于 Stick 组合键）。
    func matchExact(keyCode: Int64, modifiers active: ShortcutModifiers) -> Bool {
        self.keyCode == keyCode && active == modifiers
    }

    /// 切换快捷键要求的所有修饰键当前是否仍全部按住。
    func areRequiredModifiersHeld(_ active: ShortcutModifiers) -> Bool {
        !modifiers.isEmpty && active.isSuperset(of: modifiers)
    }
}

/// 直接打开 Stick 模式的快捷键配置。
nonisolated enum StickShortcut: Codable, Hashable {
    case doubleTap(ModifierKey)
    case combo(KeyShortcut)
    case disabled

    static let defaultStick: StickShortcut = .doubleTap(.command)

    var displayString: String {
        switch self {
        case .doubleTap(let key): "双击 \(key.symbol)"
        case .combo(let shortcut): shortcut.displayString
        case .disabled: "已关闭"
        }
    }

    var doubleTapModifier: ModifierKey? {
        if case .doubleTap(let key) = self { return key }
        return nil
    }

    var comboShortcut: KeyShortcut? {
        if case .combo(let shortcut) = self { return shortcut }
        return nil
    }
}

/// 快捷键校验工具。
nonisolated enum ShortcutValidator {
    /// 检查「切换窗口」与「Stick 模式」快捷键是否冲突（包含 ⇧ 反向切换）。
    static func conflicts(switchShortcut: KeyShortcut, stickShortcut: StickShortcut) -> Bool {
        guard case .combo(let stick) = stickShortcut else { return false }
        return switchShortcut.matchSwitch(keyCode: stick.keyCode, modifiers: stick.modifiers) != nil
    }
}

/// 识别「双击指定修饰键」：设定间隔内两次单独按下并松开目标修饰键（左右均可，可混按），
/// 中间没有按其他键或其他修饰键，且每次按住不超过设定间隔。
nonisolated struct ModifierDoubleTapDetector {
    /// 要检测的修饰键；为 nil 时禁用检测。
    var target: ModifierKey? = .command {
        didSet {
            if target != oldValue { reset() }
        }
    }
    /// 判定间隔（纳秒），设置里可调。
    var interval: UInt64 = 300_000_000

    private var targetDown = false
    private var clean = false
    private var pressedAt: UInt64 = 0
    private var lastTapAt: UInt64?

    /// 返回 true 表示刚完成一次双击。
    mutating func flagsChanged(modifiers: ShortcutModifiers, hasFn: Bool, at time: UInt64) -> Bool {
        guard let target else {
            reset()
            return false
        }
        let mask = target.mask
        let down = modifiers.contains(mask)
        let othersHeld = hasFn || !modifiers.subtracting(mask).isEmpty

        if down, !targetDown {                        // 按下目标修饰键
            targetDown = true
            clean = !othersHeld
            pressedAt = time
            if let last = lastTapAt, time < last || time - last > interval { lastTapAt = nil }
            return false
        }
        if !down, targetDown {                        // 松开目标修饰键
            targetDown = false
            guard clean, time >= pressedAt, time - pressedAt <= interval else {
                lastTapAt = nil
                return false
            }
            if let last = lastTapAt, time >= last, time - last <= interval {
                lastTapAt = nil
                return true
            }
            lastTapAt = time
            return false
        }
        if othersHeld {                               // 按着目标修饰键时又按了其他修饰键
            clean = false
            lastTapAt = nil
        }
        return false
    }

    mutating func otherKeyPressed() {
        clean = false
        lastTapAt = nil
    }

    mutating func reset() {
        targetDown = false
        clean = false
        pressedAt = 0
        lastTapAt = nil
    }
}
