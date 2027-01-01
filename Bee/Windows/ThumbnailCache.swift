import CoreGraphics
import Foundation
import ScreenCaptureKit
import os

/// 缩略图像素尺寸计算（纯逻辑，不依赖系统截图权限，便于单元测试）。
nonisolated enum ThumbnailSizing {
    /// 目标像素边界（对应卡片内 360 × 225 pt @2x Retina，留少量余量保持文字清晰锐利）。
    static let maxPixelWidth: CGFloat = 800
    static let maxPixelHeight: CGFloat = 500
    /// 避免把小窗口过度放大造成模糊与内存浪费。
    static let maxScale: CGFloat = 2.0

    /// 按窗口原比例计算等比缩放后的目标像素尺寸；无效尺寸返回 nil。
    static func pixelSize(for windowSize: CGSize) -> (width: Int, height: Int)? {
        guard windowSize.width > 1, windowSize.height > 1 else { return nil }
        let scale = min(maxPixelWidth / windowSize.width, maxPixelHeight / windowSize.height, maxScale)
        let width = max(1, Int((windowSize.width * scale).rounded()))
        let height = max(1, Int((windowSize.height * scale).rounded()))
        return (width, height)
    }
}

/// 窗口缩略图异步截取与内存缓存（FEATURES §1）。
///
/// 设计原则：
/// - 开关关闭或未授予「屏幕录制」权限时绝不调用 ScreenCaptureKit（零系统弹窗、零后台开销）；
/// - 面板呼出时先同步提供内存缓存（不阻塞面板弹出），显示后再后台并发刷新并分批回填；
/// - 切走窗口（失焦）时顺手抓拍一张（带节流），最小化或切到其他桌面后仍保留最近画面；
/// - 空闲时无定时轮询，窗口关闭或开关关闭时及时释放缓存。
final class ThumbnailCache {
    struct Target: Sendable {
        let id: CGWindowID
        /// 最小化或所属应用已隐藏的窗口：已有缓存时不覆盖（系统此时往往无法截出有效内容）。
        let preferExistingCache: Bool
    }

    /// 面板刷新期间新截得的缩略图批量回调（主线程）。
    var onBatchUpdate: (([CGWindowID: CGImage]) -> Void)?

    private(set) var isEnabled = false
    private var images: [CGWindowID: CGImage] = [:]
    private var lastCapturedAt: [CGWindowID: ContinuousClock.Instant] = [:]
    private var refreshTask: Task<Void, Never>?
    private var focusCaptureTask: Task<Void, Never>?
    private var pendingBatch: [CGWindowID: CGImage] = [:]
    private var flushTask: Task<Void, Never>?

    private static let maxConcurrency = 4
    private static let focusCaptureCooldown: Duration = .milliseconds(1500)
    private static let batchFlushInterval: Duration = .milliseconds(40)
    private let log = Logger(subsystem: "com.mulpet.Bee", category: "Thumbnails")

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if !enabled {
            cancelRefresh()
            focusCaptureTask?.cancel()
            focusCaptureTask = nil
            images.removeAll()
            lastCapturedAt.removeAll()
            log.debug("thumbnail cache disabled and cleared")
        }
    }

    func image(for id: CGWindowID) -> CGImage? {
        images[id]
    }

    func snapshot(for ids: [CGWindowID]) -> [CGWindowID: CGImage] {
        var result: [CGWindowID: CGImage] = [:]
        result.reserveCapacity(ids.count)
        for id in ids {
            if let image = images[id] { result[id] = image }
        }
        return result
    }

    /// 面板显示后异步刷新缩略图，按传入顺序（MRU）优先截取。
    func refresh(targets: [Target]) {
        guard isEnabled, !targets.isEmpty, CGPreflightScreenCaptureAccess() else { return }
        cancelRefresh()

        let captureIDs = targets.compactMap { target -> CGWindowID? in
            if target.preferExistingCache, images[target.id] != nil { return nil }
            return target.id
        }
        guard !captureIDs.isEmpty else { return }

        let log = self.log
        let deliver: @Sendable (CGWindowID, CGImage) async -> Void = { [weak self] id, image in
            await self?.receive(image, for: id, notifyPanel: true)
        }
        refreshTask = Task { [weak self] in
            let clock = ContinuousClock()
            let started = clock.now
            let worker = Task.detached(priority: .userInitiated) {
                await ThumbnailCapturer.captureBatch(
                    windowIDs: captureIDs,
                    maxConcurrency: Self.maxConcurrency,
                    log: log,
                    onCaptured: deliver
                )
            }
            let capturedCount = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            self.flushPendingBatch()
            self.log.debug("refreshed \(capturedCount)/\(captureIDs.count) thumbnails in \((clock.now - started).milliseconds) ms")
        }
    }

    func cancelRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        flushTask?.cancel()
        flushTask = nil
        pendingBatch.removeAll()
    }

    /// 焦点离开某个窗口时顺手抓拍一张快照（带节流），避免窗口随后最小化或切走后无画面。
    func captureOnFocusLeave(_ id: CGWindowID) {
        guard isEnabled, CGPreflightScreenCaptureAccess() else { return }
        let now = ContinuousClock.now
        if let last = lastCapturedAt[id], now - last < Self.focusCaptureCooldown { return }
        lastCapturedAt[id] = now

        focusCaptureTask?.cancel()
        let log = self.log
        focusCaptureTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) {
                await ThumbnailCapturer.captureSingle(windowID: id, log: log)
            }
            let image = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.isEnabled, let image else { return }
            self.receive(image, for: id, notifyPanel: false)
        }
    }

    /// 清理已关闭窗口的缓存，防止长期运行内存增长。
    func prune(keeping liveIDs: Set<CGWindowID>) {
        guard !images.isEmpty || !lastCapturedAt.isEmpty else { return }
        images = images.filter { liveIDs.contains($0.key) }
        lastCapturedAt = lastCapturedAt.filter { liveIDs.contains($0.key) }
    }

    private func receive(_ image: CGImage, for id: CGWindowID, notifyPanel: Bool) {
        guard isEnabled else { return }
        images[id] = image
        lastCapturedAt[id] = ContinuousClock.now
        guard notifyPanel else { return }
        pendingBatch[id] = image
        if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: Self.batchFlushInterval)
                guard let self, !Task.isCancelled else { return }
                self.flushPendingBatch()
            }
        }
    }

    private func flushPendingBatch() {
        flushTask?.cancel()
        flushTask = nil
        guard !pendingBatch.isEmpty else { return }
        let batch = pendingBatch
        pendingBatch.removeAll()
        onBatchUpdate?(batch)
    }
}

/// 后台 ScreenCaptureKit 截图执行器（脱离主线程运行）。
nonisolated private enum ThumbnailCapturer {
    static func captureBatch(
        windowIDs: [CGWindowID],
        maxConcurrency: Int,
        log: Logger,
        onCaptured: @escaping @Sendable (CGWindowID, CGImage) async -> Void
    ) async -> Int {
        guard !Task.isCancelled else { return 0 }
        let windowsByID: [CGWindowID: SCWindow]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            windowsByID = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        } catch {
            log.debug("SCShareableContent failed: \(error.localizedDescription)")
            return 0
        }

        let ordered = windowIDs.compactMap { windowsByID[$0] }
        guard !ordered.isEmpty, !Task.isCancelled else { return 0 }

        var captured = 0
        await withTaskGroup(of: (CGWindowID, CGImage)?.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                while nextIndex < ordered.count, !Task.isCancelled {
                    let window = ordered[nextIndex]
                    nextIndex += 1
                    guard let size = ThumbnailSizing.pixelSize(for: window.frame.size) else { continue }
                    group.addTask {
                        guard !Task.isCancelled else { return nil }
                        guard let image = await captureWindow(window, size: size, log: log) else { return nil }
                        return (window.windowID, image)
                    }
                    return
                }
            }

            for _ in 0..<min(maxConcurrency, ordered.count) {
                enqueueNext()
            }

            for await result in group {
                if let (id, image) = result {
                    captured += 1
                    await onCaptured(id, image)
                }
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                enqueueNext()
            }
        }
        return captured
    }

    static func captureSingle(windowID: CGWindowID, log: Logger) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard !Task.isCancelled,
                  let window = content.windows.first(where: { $0.windowID == windowID }),
                  let size = ThumbnailSizing.pixelSize(for: window.frame.size)
            else { return nil }
            return await captureWindow(window, size: size, log: log)
        } catch {
            log.debug("single capture SCShareableContent failed: \(error.localizedDescription)")
            return nil
        }
    }

    private static func captureWindow(
        _ window: SCWindow,
        size: (width: Int, height: Int),
        log: Logger
    ) async -> CGImage? {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCScreenshotConfiguration()
        config.width = size.width
        config.height = size.height
        config.showsCursor = false
        config.ignoreShadows = true
        config.dynamicRange = .sdr

        do {
            let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
            return output.sdrImage
        } catch {
            log.debug("capture failed for window \(window.windowID): \(error.localizedDescription)")
            return nil
        }
    }
}
