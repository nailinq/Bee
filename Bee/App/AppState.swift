import AppKit
import ApplicationServices
import Observation
import os

/// 应用的总控：持有权限状态、设置、窗口缓存、全局快捷键监听和切换器，负责把它们连起来。
@Observable
final class AppState {
    let permissions = Permissions()
    let prefs = Preferences()
    private(set) var isPaused = false
    private(set) var isListening = false

    @ObservationIgnored private let hotkey = HotkeyMonitor()
    @ObservationIgnored private let store = WindowStore()
    @ObservationIgnored private let thumbnailCache = ThumbnailCache()
    @ObservationIgnored private lazy var switcher = Switcher(
        store: store, prefs: prefs, permissions: permissions, thumbnails: thumbnailCache
    )
    @ObservationIgnored private lazy var recorder = ShortcutRecorder(
        hotkey: hotkey,
        onBeforeStart: { [weak self] in self?.switcher.cancel() }
    )
    @ObservationIgnored private var settings: SettingsWindowController?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var storeStarted = false
    @ObservationIgnored private let log = Logger(subsystem: "com.mulpet.Bee", category: "App")

    func start() {
        // 所有 AX 调用最多等 1 秒，避免卡住的应用拖死 Bee。
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)

        hotkey.onEvent = { [weak self] event in self?.handle(event) }
        switcher.onCaptureChange = { [weak self] capturing in self?.hotkey.isCapturing = capturing }
        store.onFocusLeave = { [weak self] id in self?.thumbnailCache.captureOnFocusLeave(id) }
        store.onLiveWindowsChanged = { [weak self] ids in self?.thumbnailCache.prune(keeping: ids) }
        applyPreferences()
        prefs.onChange = { [weak self] in self?.applyPreferences() }
        permissions.refresh()
        if !permissions.accessibility { showSettings(tab: .permissions) }
        syncListening()

        // 辅助功能权限没有变更通知，只能轮询；AXIsProcessTrusted 很轻量。
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                self.permissions.refresh()
                self.syncListening()
            }
        }
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        syncListening()
    }

    func showSettings(tab: SettingsTab? = nil) {
        if settings == nil {
            settings = SettingsWindowController(
                prefs: prefs,
                permissions: permissions,
                recorder: recorder
            )
        }
        settings?.show(tab: tab)
    }

    /// 把设置同步给不直接读设置的模块。其余设置由 Switcher 每次打开面板时读取。
    private func applyPreferences() {
        hotkey.configure(
            switchShortcut: prefs.switchShortcut,
            stickShortcut: prefs.stickShortcut,
            doubleTapIntervalMs: prefs.doubleTapIntervalMs
        )
        syncThumbnails()
        switcher.refreshAppearance()
    }

    private func syncThumbnails() {
        thumbnailCache.setEnabled(prefs.showThumbnails && permissions.screenRecording)
    }

    /// 根据「是否有权限、是否暂停」启动或停止全局监听。
    private func syncListening() {
        syncThumbnails()
        // 窗口枚举也依赖辅助功能权限，授权后才开始。
        if permissions.accessibility, !storeStarted {
            storeStarted = true
            store.start()
        }

        let shouldListen = permissions.accessibility && !isPaused
        if shouldListen, !hotkey.isRunning {
            recorder.cancel()
            isListening = hotkey.start()
            log.info("hotkey tap started: \(self.isListening)")
        } else if !shouldListen, hotkey.isRunning {
            recorder.cancel()
            hotkey.stop()
            switcher.cancel()
            isListening = false
            log.info("hotkey tap stopped")
        }
    }

    private func handle(_ event: HotkeyEvent) {
        switch event {
        case .trigger(let reverse): switcher.trigger(reverse: reverse)
        case .key(let keyCode, let shift): switcher.handleKey(keyCode, shift: shift)
        case .triggerModifiersReleased: switcher.triggerModifiersReleased()
        case .toggleStick: switcher.toggleStick()
        }
    }
}

/// 快捷键录制会话协调器。
///
/// 优先借助全局 CGEventTap 录制，避免 ⌘Tab / ⌥Tab / ⌃Tab 等系统快捷键在到达窗口前被系统抢走；
/// 当全局监听未运行（如已暂停或尚未授予辅助功能权限）时，自动回退到应用内 NSEvent 本地监听。
@Observable
final class ShortcutRecorder {
    enum Target: Equatable {
        case switchShortcut
        case stickCombo
    }

    private(set) var activeTarget: Target?
    private(set) var liveModifiers: ShortcutModifiers = []
    private(set) var usingGlobalTap = false

    @ObservationIgnored private let hotkey: HotkeyMonitor
    @ObservationIgnored private let onBeforeStart: () -> Void
    @ObservationIgnored private var onCapture: ((KeyShortcut) -> Void)?
    @ObservationIgnored private var onCancel: (() -> Void)?
    @ObservationIgnored private var localMonitor: Any?

    init(hotkey: HotkeyMonitor, onBeforeStart: @escaping () -> Void) {
        self.hotkey = hotkey
        self.onBeforeStart = onBeforeStart
    }

    var isRecording: Bool { activeTarget != nil }

    func isRecording(_ target: Target) -> Bool {
        activeTarget == target
    }

    func start(
        target: Target,
        onCapture: @escaping (KeyShortcut) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        cancel()
        onBeforeStart()
        activeTarget = target
        liveModifiers = []
        self.onCapture = onCapture
        self.onCancel = onCancel

        if hotkey.isRunning {
            usingGlobalTap = true
            hotkey.setRecordingHandler { [weak self] input in
                self?.handle(input)
            }
        } else {
            usingGlobalTap = false
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                guard let self else { return event }
                return self.handleLocalEvent(event)
            }
        }
    }

    /// 录制成功保存后结束会话（不触发 onCancel）。
    func finish() {
        tearDown(notifyCancel: false)
    }

    /// 取消录制（如按 Esc、切换标签页或窗口失焦）。
    func cancel() {
        tearDown(notifyCancel: true)
    }

    private func tearDown(notifyCancel: Bool) {
        let cancelCallback = notifyCancel ? onCancel : nil
        hotkey.setRecordingHandler(nil)
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        activeTarget = nil
        liveModifiers = []
        usingGlobalTap = false
        onCapture = nil
        onCancel = nil
        cancelCallback?()
    }

    private func handle(_ input: RecordedKeyInput) {
        switch input {
        case .modifiersChanged(let modifiers):
            liveModifiers = modifiers
        case .keyDown(let keyCode, let modifiers):
            if keyCode == KeyCode.escape, modifiers.isEmpty {
                cancel()
                return
            }
            onCapture?(KeyShortcut(keyCode: keyCode, modifiers: modifiers))
        }
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        let modifiers = ShortcutModifiers(nsEventFlags: event.modifierFlags)
        switch event.type {
        case .flagsChanged:
            liveModifiers = modifiers
            return event
        case .keyDown:
            let keyCode = Int64(event.keyCode)
            if KeyCode.modifierKeyCodes.contains(keyCode) { return event }
            if keyCode == KeyCode.escape, modifiers.isEmpty {
                cancel()
                return nil
            }
            onCapture?(KeyShortcut(keyCode: keyCode, modifiers: modifiers))
            return nil
        default:
            return event
        }
    }
}

private extension ShortcutModifiers {
    init(nsEventFlags flags: NSEvent.ModifierFlags) {
        var result: ShortcutModifiers = []
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option)  { result.insert(.option) }
        if flags.contains(.shift)   { result.insert(.shift) }
        if flags.contains(.command) { result.insert(.command) }
        self = result
    }
}
