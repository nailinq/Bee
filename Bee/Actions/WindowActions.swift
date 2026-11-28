import AppKit
import ApplicationServices
import SwiftUI

/// Stick 模式下的动作（FEATURES §4）。p 待定。
enum WindowAction {
    case close        // w
    case quit         // q
    case minimize     // m
    case hide         // h
    case fullScreen   // f

    init?(key: Character) {
        switch key {
        case "w": self = .close
        case "q": self = .quit
        case "m": self = .minimize
        case "h": self = .hide
        case "f": self = .fullScreen
        default: return nil
        }
    }

    var key: String {
        switch self {
        case .close: "W"
        case .quit: "Q"
        case .minimize: "M"
        case .hide: "H"
        case .fullScreen: "F"
        }
    }

    var title: String {
        switch self {
        case .close: "关闭窗口"
        case .quit: "退出应用"
        case .minimize: "最小化 / 还原"
        case .hide: "隐藏 / 显示应用"
        case .fullScreen: "全屏切换"
        }
    }

    /// 动作前缀状态下角标的颜色
    var color: Color {
        switch self {
        case .close: .red
        case .quit: .orange
        case .minimize: .blue
        case .hide: .purple
        case .fullScreen: .green
        }
    }
}

/// 执行动作。所有 AX 调用放到后台线程（目标应用可能卡住）。
enum ActionRunner {
    /// 不允许退出的应用（Finder 退出后会被系统立即重启）。
    static let protectedBundleIDs: Set<String> = ["com.apple.finder"]

    /// 标记 Bee 自己合成的按键，让全局监听放行，不被 Stick 模式拦截。
    nonisolated static let syntheticEventTag: Int64 = 0x4245_4500   // "BEE"

    /// 后台关闭窗口，不激活目标。
    /// 0.5 秒后窗口仍在、且该应用出现了对话框或 sheet（多半是「是否保存」），调用 `needsAttention`。
    /// 只看「窗口仍在」不够：有些应用的关闭按钮只是隐藏窗口，窗口对象仍然有效。
    static func close(_ window: WindowInfo, needsAttention: @escaping @MainActor () -> Void) {
        let element = window.element
        let pid = window.pid
        Task.detached(priority: .userInitiated) {
            let closeButton: AXUIElement? = element.attribute(kAXCloseButtonAttribute)
            if closeButton?.perform(kAXPressAction) != true {
                // 兜底：把窗口设为该应用的主窗口，再向该进程发送 ⌘W。
                element.set(kAXMainAttribute, kCFBooleanTrue)
                element.perform(kAXRaiseAction)
                postCommandW(to: pid)
            }
            try? await Task.sleep(for: .milliseconds(500))
            let stillAlive = (element.attribute(kAXRoleAttribute) as String?) != nil
            if stillAlive, hasPendingPrompt(pid: pid) {
                await MainActor.run { needsAttention() }
            }
        }
    }

    /// 退出应用。之后若应用仍在运行且出现了对话框（多半在询问是否保存），调用 `needsAttention`。
    /// 分两次检查（1 秒、2.5 秒）：有的应用退出本身就慢，弹窗也可能晚一点出现。
    /// - Returns: false 表示该应用受保护，未执行。
    @discardableResult
    static func quit(pid: pid_t, needsAttention: @escaping @MainActor () -> Void) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return true }
        if let id = app.bundleIdentifier, protectedBundleIDs.contains(id) { return false }
        app.terminate()
        Task { @MainActor in
            for delay in [Duration.seconds(1), .milliseconds(1500)] {
                try? await Task.sleep(for: delay)
                if app.isTerminated { return }
                let prompting = await Task.detached { hasPendingPrompt(pid: pid) }.value
                if prompting {
                    needsAttention()
                    return
                }
            }
        }
        return true
    }

    /// 最小化 ↔ 还原。
    static func toggleMinimize(_ window: WindowInfo) {
        let element = window.element
        let minimize = !window.isMinimized
        Task.detached(priority: .userInitiated) {
            element.set(kAXMinimizedAttribute, minimize ? kCFBooleanTrue : kCFBooleanFalse)
        }
    }

    /// 该应用当前是否有对话框窗口，或某个窗口上挂着 sheet（从窗口顶部滑出的保存面板）。
    nonisolated private static func hasPendingPrompt(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        guard let windows: [AXUIElement] = app.attribute(kAXWindowsAttribute) else { return false }
        return windows.contains { window in
            let subrole: String? = window.attribute(kAXSubroleAttribute)
            if subrole == kAXDialogSubrole || subrole == kAXSystemDialogSubrole { return true }
            let children: [AXUIElement] = window.attribute(kAXChildrenAttribute) ?? []
            return children.contains { (($0.attribute(kAXRoleAttribute) as String?) == kAXSheetRole) }
        }
    }

    /// 隐藏 ↔ 显示整个应用。
    static func toggleHide(pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        if app.isHidden { app.unhide() } else { app.hide() }
    }

    /// 全屏 ↔ 退出全屏。系统会切换到全屏窗口所在的新桌面，所以调用方应先切到该窗口。
    static func toggleFullScreen(_ window: WindowInfo, after delay: Duration) {
        let element = window.element
        Task.detached(priority: .userInitiated) {
            try? await Task.sleep(for: delay)   // 等窗口切到前台
            let isFullScreen: Bool = element.attribute("AXFullScreen") ?? false
            element.set("AXFullScreen", isFullScreen ? kCFBooleanFalse : kCFBooleanTrue)
        }
    }

    nonisolated private static func postCommandW(to pid: pid_t) {
        let wKey: CGKeyCode = 13
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: wKey, keyDown: keyDown) else { continue }
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
            event.postToPid(pid)
        }
    }
}
