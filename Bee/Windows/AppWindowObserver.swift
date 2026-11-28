import ApplicationServices

/// 监听单个应用的窗口事件（AXObserver）。
///
/// - 应用级：窗口新建、焦点窗口变化（含同一应用内 ⌘` 切换）
/// - 窗口级：关闭、标题变化、最小化 / 还原（每个窗口要单独注册，见 `watch`）
///
/// 创建和注册都是跨进程调用，在后台线程进行；事件源挂到主 RunLoop，`onEvent` 在主线程回调。
nonisolated final class AppWindowObserver: @unchecked Sendable {
    let pid: pid_t
    /// 主线程设置、主线程调用。参数：通知名、相关元素（窗口）。
    var onEvent: ((String, AXUIElement) -> Void)?

    private let observer: AXObserver
    private let source: CFRunLoopSource

    private static let appNotifications = [
        kAXWindowCreatedNotification,
        kAXFocusedWindowChangedNotification,
    ]
    private static let windowNotifications = [
        kAXUIElementDestroyedNotification,
        kAXTitleChangedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
    ]

    private init(pid: pid_t, observer: AXObserver) {
        self.pid = pid
        self.observer = observer
        self.source = AXObserverGetRunLoopSource(observer)
    }

    /// 后台线程调用。应用还没启动完成时注册会失败，返回 nil，之后的全量刷新会重试。
    static func make(pid: pid_t) -> AppWindowObserver? {
        var created: AXObserver?
        guard AXObserverCreate(pid, appWindowObserverCallback, &created) == .success, let created else { return nil }
        let result = AppWindowObserver(pid: pid, observer: created)
        let app = AXUIElementCreateApplication(pid)
        for name in appNotifications {
            let error = AXObserverAddNotification(created, app, name as CFString, result.refcon)
            guard error == .success || error == .notificationAlreadyRegistered else { return nil }
        }
        return result
    }

    /// 后台线程调用：为一个窗口注册窗口级通知。重复注册会被系统忽略。
    func watch(window: AXUIElement) {
        for name in Self.windowNotifications {
            AXObserverAddNotification(observer, window, name as CFString, refcon)
        }
    }

    /// 开始接收事件。调用方必须持有本对象直到 `detach`（回调里用的是未持有的指针）。
    func attach() {
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    func detach() {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        onEvent = nil
    }

    private var refcon: UnsafeMutableRawPointer {
        Unmanaged.passUnretained(self).toOpaque()
    }
}

nonisolated private func appWindowObserverCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let target = Unmanaged<AppWindowObserver>.fromOpaque(refcon).takeUnretainedValue()
    let name = notification as String
    // 事件源挂在主 RunLoop 上，这里一定在主线程。
    MainActor.assumeIsolated {
        target.onEvent?(name, element)
    }
}
