import AppKit
import ApplicationServices
import Observation

/// 系统权限状态。
/// - 辅助功能：必需。用于全局监听 ⌥Tab、读取和操作其他应用的窗口。
/// - 屏幕录制：可选。只用于窗口缩略图（M3），没有也能切换窗口。
@Observable
final class Permissions {
    private(set) var accessibility = AXIsProcessTrusted()
    private(set) var screenRecording = CGPreflightScreenCaptureAccess()

    func refresh() {
        let ax = AXIsProcessTrusted()
        if ax != accessibility { accessibility = ax }
        let sr = CGPreflightScreenCaptureAccess()
        if sr != screenRecording { screenRecording = sr }
    }

    /// 弹出系统授权提示，并打开「系统设置 › 隐私与安全性 › 辅助功能」。
    func requestAccessibility() {
        // "AXTrustedCheckOptionPrompt" 即 kAXTrustedCheckOptionPrompt。
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        openSettings(anchor: "Privacy_Accessibility")
    }

    /// 首次调用会弹系统提示；之后系统不再弹，只能去设置里手动开。
    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            openSettings(anchor: "Privacy_ScreenCapture")
        }
    }

    /// 屏幕录制权限通常要重启应用后才生效。
    func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    private func openSettings(anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
