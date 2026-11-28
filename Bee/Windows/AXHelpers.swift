import ApplicationServices

// MARK: - 便捷读写
// AX 调用是同步的跨进程通信，目标应用卡住时会阻塞（最多到 messaging timeout）。
// 因此这些方法标为 nonisolated，供后台线程使用。

nonisolated extension AXUIElement {
    func attribute<T>(_ name: String, as type: T.Type = T.self) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    @discardableResult
    func set(_ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, name as CFString, value) == .success
    }

    @discardableResult
    func perform(_ action: String) -> Bool {
        AXUIElementPerformAction(self, action as CFString) == .success
    }

    /// 位置 + 大小（Quartz 全局坐标）。
    var frame: CGRect? {
        guard let positionValue: AXValue = attribute(kAXPositionAttribute),
              let sizeValue: AXValue = attribute(kAXSizeAttribute)
        else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(self, &id) == .success && id != 0 ? id : nil
    }
}
