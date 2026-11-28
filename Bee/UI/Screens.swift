import AppKit

/// 屏幕定位工具。
///
/// 坐标系注意：AppKit（NSScreen、NSWindow）用左下角为原点、y 向上；
/// Quartz / 辅助功能 API（窗口位置）用主显示器左上角为原点、y 向下。
enum Screens {
    static func withMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    /// 主显示器（有菜单栏的那块）。
    static var primary: NSScreen? { NSScreen.screens.first }

    /// 按中心点判断一个 Quartz 坐标矩形（如窗口位置）在哪块屏幕上。
    static func containing(quartzRect rect: CGRect) -> NSScreen? {
        guard let primaryHeight = primary?.frame.maxY else { return nil }
        let center = CGPoint(x: rect.midX, y: primaryHeight - rect.midY)
        return NSScreen.screens.first { NSPointInRect(center, $0.frame) }
    }
}
