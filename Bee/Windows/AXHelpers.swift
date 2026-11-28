import ApplicationServices

// MARK: - 私有 API
// 集中放在这里。macOS 没有公开方法把 AX 窗口对象对应到 CGWindowID，
// 但窗口 ID 是跨 API（CGWindowList、截图）识别同一个窗口的唯一稳定标识。
// AltTab、Rectangle 等主流工具都在用这个函数。

@_silgen_name("_AXUIElementGetWindow")
nonisolated func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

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

    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(self, &id) == .success && id != 0 ? id : nil
    }
}
