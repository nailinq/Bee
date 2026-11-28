import AppKit
import Observation
import os

/// 应用的总控：持有权限状态、全局快捷键监听和面板，负责把它们连起来。
@Observable
final class AppState {
    let permissions = Permissions()
    private(set) var isPaused = false
    private(set) var isListening = false
    private(set) var triggerCount = 0

    @ObservationIgnored private let hotkey = HotkeyMonitor()
    @ObservationIgnored private let hud = HUDPanel()
    @ObservationIgnored private var onboarding: OnboardingWindowController?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.morus.Bee", category: "App")

    func start() {
        hotkey.onEvent = { [weak self] event in self?.handle(event) }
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
        let shouldListen = permissions.accessibility && !isPaused
        if shouldListen, !hotkey.isRunning {
            isListening = hotkey.start()
            log.info("hotkey tap started: \(self.isListening)")
        } else if !shouldListen, hotkey.isRunning {
            hotkey.stop()
            hud.hide()
            isListening = false
            log.info("hotkey tap stopped")
        }
    }

    private func handle(_ event: HotkeyEvent) {
        switch event {
        case .trigger(let reverse):
            triggerCount += 1
            hud.show(count: triggerCount, reverse: reverse)
        case .modifierReleased, .cancel:
            hud.hide()
        }
    }
}
