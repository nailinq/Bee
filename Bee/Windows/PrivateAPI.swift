import ApplicationServices
import Darwin

// 所有私有 API 集中在这里（CLAUDE.md 约定）。
// 私有 API 没有官方文档，系统大版本更新后可能失效；每处都要有公开 API 的退路。
// 参考：开源项目 AltTab（github.com/lwouis/alt-tab-macos）。

// MARK: - AX 窗口 → CGWindowID

/// macOS 没有公开方法把 AX 窗口对象对应到 CGWindowID，
/// 但窗口 ID 是跨 API（CGWindowList、截图、SkyLight）识别同一个窗口的唯一稳定标识。
@_silgen_name("_AXUIElementGetWindow")
nonisolated func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

// MARK: - 只把某一个窗口切到前台

/// 公开 API 只能「激活应用」，系统会把该应用的所有窗口一起提到最前。
/// SkyLight（WindowServer 的私有框架）可以指定窗口：只把它切到前台并设为焦点窗口。
///
/// 运行时通过 dlsym 动态加载，不需要在项目里链接私有框架；
/// 找不到符号时 `focus` 返回 false，调用方退回公开 API。
nonisolated enum SkyLight {
    private typealias SetFrontProcessFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostEventRecordFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

    private static let skyLightPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let appServicesPath = "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"

    private static let setFrontProcess: SetFrontProcessFn? = load(skyLightPath, "_SLPSSetFrontProcessWithOptions")
    private static let postEventRecord: PostEventRecordFn? = load(skyLightPath, "SLPSPostEventRecordTo")
    /// 已废弃的 Carbon 函数，但仍然存在；SkyLight 需要旧式的进程序列号（PSN）而不是 pid。
    private static let getProcessForPID: GetProcessForPIDFn? = load(appServicesPath, "GetProcessForPID")

    /// 只激活这一个窗口（模式 0x200 = userGenerated，等同用户点击该窗口）。
    static func focus(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let setFrontProcess, let postEventRecord, let getProcessForPID else { return false }
        var psn = ProcessSerialNumber()
        guard getProcessForPID(pid, &psn) == noErr,
              setFrontProcess(&psn, windowID, 0x200) == .success
        else { return false }
        makeKeyWindow(windowID, psn: &psn, post: postEventRecord)
        return true
    }

    /// 向目标进程发送两条事件记录，让该窗口成为 key window（接收键盘输入）。
    /// 字节布局来自 AltTab 的逆向结果。
    private static func makeKeyWindow(_ windowID: CGWindowID, psn: inout ProcessSerialNumber, post: PostEventRecordFn) {
        for eventType: UInt8 in [0x01, 0x02] {
            var bytes = [UInt8](repeating: 0, count: 0xF8)
            bytes[0x04] = 0xF8
            bytes[0x08] = eventType
            bytes[0x3A] = 0x10
            withUnsafeBytes(of: windowID) { raw in
                for i in 0..<raw.count { bytes[0x3C + i] = raw[i] }
            }
            for i in 0x20..<0x30 { bytes[i] = 0xFF }
            bytes.withUnsafeMutableBufferPointer { buffer in
                _ = post(&psn, buffer.baseAddress!)
            }
        }
    }

    private static func load<T>(_ path: String, _ symbol: String) -> T? {
        guard let handle = dlopen(path, RTLD_LAZY), let pointer = dlsym(handle, symbol) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}
