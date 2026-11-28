import AppKit
import ApplicationServices
import Darwin
import Foundation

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

// MARK: - 所有桌面（Space）上的窗口

/// 辅助功能 API 的 kAXWindows 只返回**当前桌面**上的窗口（以及最小化窗口），
/// 全屏窗口、其他桌面上的窗口都拿不到。这里分两步补齐（做法参考 AltTab）：
/// 1. `snapshot`：用 WindowServer（CGS）私有函数列出所有桌面上的窗口 ID、所属进程、所在桌面；
/// 2. `windowElements`：为这些窗口「暴力」构造 AX 对象——AX 对象本质是 (pid, 元素编号) 的令牌，
///    逐个尝试编号 0..<1000，找出窗口 ID 对得上的那些。比较慢，所以只对缺少的窗口做，并且有缓存。
nonisolated enum Spaces {
    typealias SpaceID = UInt64

    struct Snapshot: Sendable {
        /// 每块显示器当前显示的桌面
        let currentSpaces: Set<SpaceID>
        /// 所有桌面上普通窗口层（layer 0）的窗口 → 所属进程
        let windowOwners: [CGWindowID: pid_t]
        /// 窗口 → 所在桌面（最小化窗口可能为空）
        let windowSpaces: [CGWindowID: Set<SpaceID>]

        func isOnCurrentSpace(_ id: CGWindowID) -> Bool {
            guard let spaces = windowSpaces[id], !spaces.isEmpty else { return true }
            return !spaces.isDisjoint(with: currentSpaces)
        }
    }

    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopyWindowsWithOptionsAndTagsFn = @convention(c) (
        Int32, Int32, CFArray, Int32, UnsafeMutablePointer<Int64>, UnsafeMutablePointer<Int64>
    ) -> Unmanaged<CFArray>?
    private typealias CreateWithRemoteTokenFn = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    private static let skyLightPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let appServicesPath = "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"

    private static let mainConnection: MainConnectionFn? = load(skyLightPath, "CGSMainConnectionID")
    private static let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn? = load(skyLightPath, "CGSCopyManagedDisplaySpaces")
    private static let copyWindowsWithOptionsAndTags: CopyWindowsWithOptionsAndTagsFn? = load(skyLightPath, "CGSCopyWindowsWithOptionsAndTags")
    private static let createWithRemoteToken: CreateWithRemoteTokenFn? = load(appServicesPath, "_AXUIElementCreateWithRemoteToken")

    /// 取不到（私有函数不存在）时返回 nil，调用方退回「只看当前桌面」。
    static func snapshot() -> Snapshot? {
        guard let mainConnection, let copyManagedDisplaySpaces, let copyWindowsWithOptionsAndTags else { return nil }
        let connection = mainConnection()

        // 1. 所有桌面，及每块显示器当前的桌面
        guard let displays = copyManagedDisplaySpaces(connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        var allSpaces: [SpaceID] = []
        var current = Set<SpaceID>()
        for display in displays {
            for space in display["Spaces"] as? [[String: Any]] ?? [] {
                if let id = (space["id64"] as? NSNumber)?.uint64Value { allSpaces.append(id) }
            }
            if let id = ((display["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value {
                current.insert(id)
            }
        }

        // 2. 逐个桌面列出窗口（选项 7 = 包括不可见 / 最小化的窗口），同时得到「窗口 → 所在桌面」。
        //    桌面只有几个，比逐个窗口查询所在桌面快一个数量级。
        var spaces: [CGWindowID: Set<SpaceID>] = [:]
        for space in allSpaces {
            var setTags: Int64 = 0
            var clearTags: Int64 = 0
            let ids = copyWindowsWithOptionsAndTags(connection, 0, [space] as CFArray, 7, &setTags, &clearTags)?
                .takeRetainedValue() as? [NSNumber] ?? []
            for id in ids { spaces[id.uint32Value, default: []].insert(space) }
        }
        let ids = Array(spaces.keys)

        // 3. 所属进程和层级。注意这个函数要的是原始 CGWindowID 数组，不能传 NSNumber 数组。
        let rawIDs = CFArrayCreateMutable(nil, ids.count, nil)!
        for id in ids { CFArrayAppendValue(rawIDs, UnsafeRawPointer(bitPattern: UInt(id))) }
        let descriptions = CGWindowListCreateDescriptionFromArray(rawIDs) as? [[String: Any]] ?? []
        var owners: [CGWindowID: pid_t] = [:]
        for info in descriptions where (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 {
            guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            else { continue }
            owners[id] = pid
        }
        return Snapshot(currentSpaces: current, windowOwners: owners, windowSpaces: spaces.filter { owners[$0.key] != nil })
    }

    /// 为指定进程的这些窗口构造 AX 对象（暴力枚举元素编号）。找到全部即提前结束。
    static func windowElements(pid: pid_t, wanted: Set<CGWindowID>) -> [CGWindowID: AXUIElement] {
        guard let createWithRemoteToken, !wanted.isEmpty else { return [:] }
        // 令牌格式（20 字节）：pid(4) | 0(4) | "coco"(4) | 元素编号(8)
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(4..<8, with: withUnsafeBytes(of: Int32(0)) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636F_636F)) { Data($0) })

        var found: [CGWindowID: AXUIElement] = [:]
        for elementID: UInt64 in 0..<1000 {
            token.replaceSubrange(12..<20, with: withUnsafeBytes(of: elementID) { Data($0) })
            guard let element = createWithRemoteToken(token as CFData)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(element, 0.1)   // 每次尝试都很短，应用卡住时不拖太久
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value)
            if error == .cannotComplete { break }   // 应用无响应，放弃
            guard error == .success, let subrole = value as? String,
                  subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole,
                  let id = element.windowID, wanted.contains(id)
            else { continue }
            found[id] = element
            if found.count == wanted.count { break }
        }
        return found
    }

    private static func load<T>(_ path: String, _ symbol: String) -> T? {
        guard let handle = dlopen(path, RTLD_LAZY), let pointer = dlsym(handle, symbol) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}

// MARK: - 液态玻璃透镜材质

/// macOS 27 公开的 `NSGlassEffectView.Style.clear`（及 SwiftUI `.glassEffect(.clear)`）底层仍带有
/// 0.5x 降采样 + 10pt 高斯模糊与 10% 浅白底色，会把背景画面糊成雾面。
/// `NSGlassEffectView` 内部的 `_variant = 20`（对应 DesignLibrary 的 `loupe` 透镜配置）是真正的无雾化水滴玻璃：
/// 1x 原始清晰度、0 模糊、0 底色提亮，同时保留四周 17pt 弧面折射与高光描边。
///
/// 先设公开的 `.clear` 保底；若未来系统移除 `set_variant:`，自动退回公开样式，不会崩溃。
enum LiquidGlass {
    private static let setVariantSelector = Selector(("set_variant:"))
    /// `DesignLibrary.GlassMaterialProvider.Configuration.loupe` 在 `NSGlassEffectView` 中的枚举值
    private static let loupeVariant = 20

    static func configureClearLens(_ view: NSGlassEffectView) {
        if view.responds(to: setVariantSelector) {
            view.setValue(loupeVariant, forKey: "_variant")
        } else {
            view.style = .clear
        }
    }
}
