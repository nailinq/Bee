import AppKit
import Observation
import SwiftUI

/// M0 测试用的临时面板：验证 ⌥Tab 监听和液态玻璃效果。M1 会替换成真正的窗口列表面板。
///
/// 使用 nonactivatingPanel：显示时不会抢走当前应用的焦点。
final class HUDPanel {
    private let panel: NSPanel
    private let model = HUDModel()

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 140),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        // 在所有桌面（Space）和全屏应用之上都能显示
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: HUDView(model: model))
    }

    func show(count: Int, reverse: Bool) {
        model.count = count
        model.reverse = reverse
        if !panel.isVisible {
            center(on: screenWithMouse())
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        panel.orderOut(nil)
    }

    private func screenWithMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    private func center(on screen: NSScreen?) {
        guard let frame = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
    }
}

@Observable
private final class HUDModel {
    var count = 0
    var reverse = false
}

private struct HUDView: View {
    let model: HUDModel

    var body: some View {
        VStack(spacing: 8) {
            Text(model.reverse ? "⇧⌥Tab" : "⌥Tab")
                .font(.system(size: 36, weight: .semibold, design: .rounded))
            Text("第 \(model.count) 次触发 · 松开 ⌥ 或按 Esc 关闭")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }
}
