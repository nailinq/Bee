import CoreGraphics
import os

enum HotkeyEvent {
    /// 切换快捷键（reverse = 同时按着 ⇧）。任何时候都会拦截。
    case trigger(reverse: Bool)
    /// 切换快捷键要求的修饰键不再全部按住（松开即确认切换）
    case triggerModifiersReleased
    /// 拦截模式下按下的键（角标、动作键、方向键、Esc……）
    case key(Int64, shift: Bool)
    /// 直接打开 / 关闭 Stick 模式（双击修饰键或自定义组合键）
    case toggleStick
}

/// 录制快捷键期间上报的底层键盘输入。
enum RecordedKeyInput {
    case keyDown(keyCode: Int64, modifiers: ShortcutModifiers)
    case modifiersChanged(ShortcutModifiers)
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
    /// 是否正在设置界面录制快捷键。
    var isRecording: Bool { recordingHandler != nil }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var switchShortcut: KeyShortcut = .defaultSwitch
    private var stickShortcut: StickShortcut = .defaultStick
    private var triggerModifiersHeld = false
    private var doubleTap = ModifierDoubleTapDetector()
    private var recordingHandler: ((RecordedKeyInput) -> Void)?
    /// 已吞掉 keyDown 的按键，等待对应 keyUp 一并吞掉，避免残留 keyUp 漏给前台应用。
    private var swallowedKeyCodes: Set<Int64> = []
    private let log = Logger(subsystem: "com.mulpet.Bee", category: "Hotkey")

    func configure(
        switchShortcut: KeyShortcut,
        stickShortcut: StickShortcut,
        doubleTapIntervalMs: Int
    ) {
        if self.switchShortcut != switchShortcut {
            self.switchShortcut = switchShortcut
            triggerModifiersHeld = false
        }
        self.stickShortcut = stickShortcut
        doubleTap.target = stickShortcut.doubleTapModifier
        doubleTap.interval = UInt64(doubleTapIntervalMs) * 1_000_000
    }

    /// 进入或退出快捷键录制模式。录制期间暂停正常热键触发，所有非修饰按键都会吞掉并回调给设置界面。
    func setRecordingHandler(_ handler: ((RecordedKeyInput) -> Void)?) {
        recordingHandler = handler
        triggerModifiersHeld = false
        doubleTap.reset()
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
        triggerModifiersHeld = false
        recordingHandler = nil
        swallowedKeyCodes.removeAll()
        doubleTap.reset()
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            log.warning("event tap disabled by system (\(type.rawValue)), re-enabling")
            swallowedKeyCodes.removeAll()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass

        case .flagsChanged:
            let modifiers = ShortcutModifiers(cgEventFlags: event.flags)
            if let recordingHandler {
                recordingHandler(.modifiersChanged(modifiers))
                return pass
            }
            let held = switchShortcut.areRequiredModifiersHeld(modifiers)
            if triggerModifiersHeld, !held { onEvent?(.triggerModifiersReleased) }
            triggerModifiersHeld = held
            if doubleTap.flagsChanged(
                modifiers: modifiers,
                hasFn: event.flags.contains(.maskSecondaryFn),
                at: event.timestamp
            ) {
                onEvent?(.toggleStick)
            }
            return pass   // 修饰键本身不拦截，单独按修饰键对应用没有作用

        case .keyDown, .keyUp:
            // Bee 自己合成的按键（如兜底关闭窗口的 ⌘W）直接放行。
            if event.getIntegerValueField(.eventSourceUserData) == ActionRunner.syntheticEventTag { return pass }

            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let isKeyDown = type == .keyDown
            let modifiers = ShortcutModifiers(cgEventFlags: event.flags)

            // 录制模式：直接拦截并上报给设置页，这样连 ⌘Tab / ⌥Tab 也能正常录制。
            if let recordingHandler {
                if KeyCode.modifierKeyCodes.contains(keyCode) { return pass }
                if isKeyDown {
                    swallowedKeyCodes.insert(keyCode)
                    recordingHandler(.keyDown(keyCode: keyCode, modifiers: modifiers))
                } else {
                    swallowedKeyCodes.remove(keyCode)
                }
                return nil
            }

            if !isKeyDown, swallowedKeyCodes.remove(keyCode) != nil {
                return nil
            }

            if isKeyDown { doubleTap.otherKeyPressed() }   // ⌘C、⌘V 等组合键不算双击

            if let match = switchShortcut.matchSwitch(keyCode: keyCode, modifiers: modifiers) {
                if isKeyDown {
                    swallowedKeyCodes.insert(keyCode)
                    triggerModifiersHeld = switchShortcut.areRequiredModifiersHeld(modifiers)
                    onEvent?(.trigger(reverse: match == .reverse))
                }
                return nil
            }

            if let stickCombo = stickShortcut.comboShortcut,
               stickCombo.matchExact(keyCode: keyCode, modifiers: modifiers) {
                if isKeyDown {
                    swallowedKeyCodes.insert(keyCode)
                    onEvent?(.toggleStick)
                }
                return nil
            }

            if isCapturing {
                if isKeyDown {
                    swallowedKeyCodes.insert(keyCode)
                    onEvent?(.key(keyCode, shift: modifiers.contains(.shift)))
                }
                return nil   // 面板打开期间按键全部吞掉，避免输入到当前应用
            }

            if isKeyDown { swallowedKeyCodes.remove(keyCode) }
            return pass

        default:
            return pass
        }
    }
}

extension ShortcutModifiers {
    nonisolated init(cgEventFlags flags: CGEventFlags) {
        var result: ShortcutModifiers = []
        if flags.contains(.maskControl)   { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskShift)     { result.insert(.shift) }
        if flags.contains(.maskCommand)   { result.insert(.command) }
        self = result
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
