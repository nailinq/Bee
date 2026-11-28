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
    @ObservationIgnored private lazy var switcher = Switcher(store: store, prefs: prefs)
    @ObservationIgnored private var onboarding: OnboardingWindowController?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var storeStarted = false
    @ObservationIgnored private let log = Logger(subsystem: "com.morus.Bee", category: "App")

    func start() {
        // 所有 AX 调用最多等 1 秒，避免卡住的应用拖死 Bee。
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)

        hotkey.onEvent = { [weak self] event in self?.handle(event) }
        switcher.onCaptureChange = { [weak self] capturing in self?.hotkey.isCapturing = capturing }
        permissions.refresh()
        if !permissions.accessibility { showOnboarding() }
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

    func showOnboarding() {
        if onboarding == nil { onboarding = OnboardingWindowController(state: self) }
        onboarding?.show()
    }

    /// 根据「是否有权限、是否暂停」启动或停止全局监听。
    private func syncListening() {
        // 窗口枚举也依赖辅助功能权限，授权后才开始。
        if permissions.accessibility, !storeStarted {
            storeStarted = true
            store.start()
        }

        let shouldListen = permissions.accessibility && !isPaused
        if shouldListen, !hotkey.isRunning {
            isListening = hotkey.start()
            log.info("hotkey tap started: \(self.isListening)")
        } else if !shouldListen, hotkey.isRunning {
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
        case .optionReleased: switcher.optionReleased()
        case .doubleCommand: switcher.toggleStick()
        }
    }
}
