import CoreGraphics
import os

enum HotkeyEvent {
    /// ⌥Tab（reverse = 同时按着 ⇧）。任何时候都会拦截。
    case trigger(reverse: Bool)
    /// ⌥ 从按下变为松开
    case optionReleased
    /// 拦截模式下按下的键（角标、动作键、方向键、Esc……）
    case key(Int64, shift: Bool)
    /// 双击 ⌘（单独按下松开两次，中间没有其他键）
    case doubleCommand
}

/// 全局键盘监听（CGEventTap）。
///
/// 系统会把每个键盘事件先交给这里，返回 nil 表示「吞掉」不再传给其他应用。
/// 回调必须极快返回，否则系统会以超时为由禁用监听（这里收到后会自动重新启用）。
/// 监听挂在主线程 RunLoop 上，所以 handle 运行在主线程。
///
/// 这里只负责「拦不拦、转发什么」，模式逻辑（切换 / Stick）在 Switcher 里。
final class HotkeyMonitor {
    var onEvent: ((HotkeyEvent) -> Void)?
    var isRunning: Bool { tap != nil }
    /// 为 true 时拦截所有按键并转发（面板打开期间由 Switcher 设置）。
    var isCapturing = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var optionDown = false
    private var commandTap = CommandTapDetector()
    private let log = Logger(subsystem: "com.mulpet.Bee", category: "Hotkey")

    func setDoubleCommandInterval(milliseconds: Int) {
        commandTap.interval = UInt64(milliseconds) * 1_000_000
    }

    /// 需要辅助功能权限，否则返回 false。
    func start() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: hotkeyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            log.error("CGEvent.tapCreate failed (no Accessibility permission?)")
            return false
        }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        isCapturing = false
        optionDown = false
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            log.warning("event tap disabled by system (\(type.rawValue)), re-enabling")
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass

        case .flagsChanged:
            let down = event.flags.contains(.maskAlternate)
            if optionDown, !down { onEvent?(.optionReleased) }
            optionDown = down
            if commandTap.flagsChanged(event.flags, at: event.timestamp) { onEvent?(.doubleCommand) }
            return pass   // 修饰键本身不拦截，单独按 ⌘ 对应用没有作用

        case .keyDown, .keyUp:
            // Bee 自己合成的按键（如兜底关闭窗口的 ⌘W）直接放行。
            if event.getIntegerValueField(.eventSourceUserData) == ActionRunner.syntheticEventTag { return pass }

            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let isKeyDown = type == .keyDown
            if isKeyDown { commandTap.otherKeyPressed() }   // ⌘C、⌘V 等组合键不算双击
            let shift = event.flags.contains(.maskShift)

            if keyCode == KeyCode.tab, Self.isOptionOnly(event.flags) {
                if isKeyDown { onEvent?(.trigger(reverse: shift)) }
                return nil   // 吞掉 ⌥Tab 的按下和抬起
            }
            if isCapturing {
                if isKeyDown { onEvent?(.key(keyCode, shift: shift)) }
                return nil   // 面板打开期间按键全部吞掉，避免输入到当前应用
            }
            return pass

        default:
            return pass
        }
    }

    /// 按着 ⌥（可以带 ⇧），但没有按 ⌘ / ⌃。
    private static func isOptionOnly(_ flags: CGEventFlags) -> Bool {
        flags.contains(.maskAlternate) && !flags.contains(.maskCommand) && !flags.contains(.maskControl)
    }
}

/// 识别「双击 ⌘」：300 ms 内两次单独按下并松开 ⌘（左右均可，可混按），
/// 中间没有按其他键或其他修饰键，且每次按住不超过 300 ms。
nonisolated struct CommandTapDetector {
    /// 判定间隔（纳秒），设置里可调。
    var interval: UInt64 = 300_000_000

    private var commandDown = false
    private var clean = false
    private var pressedAt: UInt64 = 0
    private var lastTapAt: UInt64?

    private static let otherModifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]

    /// 返回 true 表示刚完成一次双击。
    mutating func flagsChanged(_ flags: CGEventFlags, at time: UInt64) -> Bool {
        let down = flags.contains(.maskCommand)
        let othersHeld = !flags.isDisjoint(with: Self.otherModifiers)

        if down, !commandDown {                       // 按下 ⌘
            commandDown = true
            clean = !othersHeld
            pressedAt = time
            if let last = lastTapAt, time - last > interval { lastTapAt = nil }
            return false
        }
        if !down, commandDown {                       // 松开 ⌘
            commandDown = false
            guard clean, time - pressedAt <= interval else {
                lastTapAt = nil
                return false
            }
            if let last = lastTapAt, time - last <= interval {
                lastTapAt = nil
                return true
            }
            lastTapAt = time
            return false
        }
        if othersHeld {                               // ⌘ 按着时又按了其他修饰键
            clean = false
            lastTapAt = nil
        }
        return false
    }

    mutating func otherKeyPressed() {
        clean = false
        lastTapAt = nil
    }
}

/// C 函数指针回调：不能捕获上下文，通过 userInfo 拿回 HotkeyMonitor 实例。
nonisolated private func hotkeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
    // 事件源挂在主 RunLoop 上，这里一定在主线程。
    return MainActor.assumeIsolated {
        monitor.handle(type: type, event: event)
    }
}
