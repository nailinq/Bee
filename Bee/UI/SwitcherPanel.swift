import AppKit
import Observation
import SwiftUI

struct SwitcherItem: Identifiable {
    let id: CGWindowID
    /// 标题，已按同应用的其他窗口切分出共同部分（见 TitleDiff）
    let title: TitleDiff.Parts
    let appName: String
    let icon: NSImage?
    let hint: String?
    /// 最小化或所属应用已隐藏
    let isDimmed: Bool
}

/// 会话状态：决定面板材质、缩略图模式、提示栏内容、角标颜色、双字母输入时的高亮。
struct SwitcherPanelState {
    var style: PanelStyle = .liquidGlass
    var showThumbnails = false
    var isStick = false
    var action: WindowAction?
    /// 已输入的双字母前缀（大写）
    var pendingPrefix: String?
}

/// 切换器面板（液态玻璃）。
///
/// 用 nonactivatingPanel：显示时不抢走当前应用的焦点，所以键盘输入仍由全局监听处理。
final class SwitcherPanel {
    var onHover: ((Int) -> Void)?
    var onClick: ((Int) -> Void)?
    private(set) var columns = 1
    /// 面板显示在哪块屏幕（每次会话开始时由 Switcher 设置）。
    var targetScreen: NSScreen?

    private static let fadeDuration = 0.2
    private var relayoutTask: Task<Void, Never>?

    private let panel: NSPanel
    private let model = SwitcherModel()

    init() {
        panel = NSPanel(
            contentRect: .zero,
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
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let hosting = FirstMouseHostingView(rootView: SwitcherView(model: model))
        hosting.sizingOptions = []   // 窗口大小由我们计算，不让 SwiftUI 自动改
        panel.contentView = hosting

        model.onHover = { [weak self] in self?.onHover?($0) }
        model.onClick = { [weak self] in self?.onClick?($0) }
    }

    /// - Parameter animated: 为 true 时，被移除的项淡出、新增的项淡入；面板等动画结束后再调整大小。
    func update(items: [SwitcherItem], selected: Int, state: SwitcherPanelState, animated: Bool = false) {
        relayoutTask?.cancel()
        guard animated, panel.isVisible else {
            model.items = items
            model.selected = selected
            model.state = state
            layout(on: panel.isVisible ? panel.screen : targetScreen ?? Screens.withMouse())
            return
        }
        withAnimation(.easeOut(duration: Self.fadeDuration)) {
            model.items = items
            model.selected = selected
            model.state = state
        }
        relayoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.fadeDuration))
            guard let self, !Task.isCancelled else { return }
            self.layout(on: self.panel.screen)
        }
    }

    /// 只更新选中项和状态（列表不变）。
    func update(selected: Int, state: SwitcherPanelState) {
        model.selected = selected
        model.state = state
    }

    /// 一次性设置初始缓存缩略图（不触发布局重算或动画中断）。
    func setThumbnails(_ thumbnails: [CGWindowID: CGImage]) {
        model.thumbnails = thumbnails
    }

    /// 合并后台新截得的缩略图（不触发布局重算或动画中断）。
    func mergeThumbnails(_ batch: [CGWindowID: CGImage]) {
        for (id, image) in batch { model.thumbnails[id] = image }
    }

    /// 关闭面板或关闭缩略图开关时释放视图模型里的图片引用。
    func clearThumbnails() {
        guard !model.thumbnails.isEmpty else { return }
        model.thumbnails.removeAll()
    }

    func show() {
        layout(on: targetScreen ?? Screens.withMouse())
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }

    /// 根据窗口数量计算网格列数和面板大小，并居中到指定屏幕。
    private func layout(on screen: NSScreen?) {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        typealias L = SwitcherLayout
        let showThumbnails = model.state.showThumbnails
        let itemWidth = L.itemWidth(showThumbnails: showThumbnails)
        let itemHeight = L.itemHeight(showThumbnails: showThumbnails)
        let spacing = L.spacing(showThumbnails: showThumbnails)
        let maxWidthRatio: CGFloat = showThumbnails ? 0.92 : 0.85
        let maxHeightRatio: CGFloat = showThumbnails ? 0.88 : 0.85
        let count = max(model.items.count, 1)
        let maxColumns = max(1, Int((visible.width * maxWidthRatio - 2 * L.padding + spacing) / (itemWidth + spacing)))
        columns = min(count, maxColumns)
        let rows = Int((Double(count) / Double(columns)).rounded(.up))
        model.columns = columns

        let width = CGFloat(columns) * (itemWidth + spacing) - spacing + 2 * L.padding
        let footer = model.state.isStick ? L.footerHeight : 0
        let fullHeight = CGFloat(rows) * (itemHeight + spacing) - spacing + 2 * L.padding + footer
        let height = min(fullHeight, visible.height * maxHeightRatio)
        let frame = NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
        panel.setFrame(frame.integral, display: true)
    }
}

/// 让面板在没有成为焦点窗口时也能响应第一次点击。
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private enum SwitcherLayout {
    static let iconItemWidth: CGFloat = 150
    static let iconItemHeight: CGFloat = 140
    static let thumbnailItemWidth: CGFloat = 376
    static let thumbnailItemHeight: CGFloat = 282
    static let thumbnailWidth: CGFloat = 360
    static let thumbnailHeight: CGFloat = 225
    static let iconSpacing: CGFloat = 10
    static let thumbnailSpacing: CGFloat = 12
    static let padding: CGFloat = 18
    static let liquidCornerRadius: CGFloat = 34
    static let frostedCornerRadius: CGFloat = 28
    static let footerHeight: CGFloat = 36

    static func itemWidth(showThumbnails: Bool) -> CGFloat {
        showThumbnails ? thumbnailItemWidth : iconItemWidth
    }

    static func itemHeight(showThumbnails: Bool) -> CGFloat {
        showThumbnails ? thumbnailItemHeight : iconItemHeight
    }

    static func spacing(showThumbnails: Bool) -> CGFloat {
        showThumbnails ? thumbnailSpacing : iconSpacing
    }
}

@Observable
private final class SwitcherModel {
    var items: [SwitcherItem] = []
    var thumbnails: [CGWindowID: CGImage] = [:]
    var selected = 0
    var columns = 1
    var state = SwitcherPanelState()
    @ObservationIgnored var onHover: (Int) -> Void = { _ in }
    @ObservationIgnored var onClick: (Int) -> Void = { _ in }
}

private struct SwitcherView: View {
    let model: SwitcherModel

    private var isLiquid: Bool { model.state.style == .liquidGlass }

    var body: some View {
        VStack(spacing: 0) {
            if model.items.isEmpty {
                Text("没有可切换的窗口")
                    .font(.title3)
                    .foregroundStyle(isLiquid ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                    .shadow(color: isLiquid ? .black.opacity(0.65) : .clear, radius: 2, y: 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                grid
            }
            if model.state.isStick {
                StickFooter(state: model.state)
                    .frame(height: SwitcherLayout.footerHeight)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelBackground(style: model.state.style)
    }

    private var grid: some View {
        let showThumbnails = model.state.showThumbnails
        let itemWidth = SwitcherLayout.itemWidth(showThumbnails: showThumbnails)
        let spacing = SwitcherLayout.spacing(showThumbnails: showThumbnails)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.fixed(itemWidth), spacing: spacing),
                                   count: model.columns),
                    spacing: spacing
                ) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        ItemView(
                            item: item,
                            thumbnail: model.state.showThumbnails ? model.thumbnails[item.id] : nil,
                            isSelected: index == model.selected,
                            state: model.state
                        )
                            .id(item.id)
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                            .onHover { inside in if inside { model.onHover(index) } }
                            .onTapGesture { model.onClick(index) }
                    }
                }
                .padding(SwitcherLayout.padding)
            }
            .scrollIndicators(.never)
            .onChange(of: model.selected) { _, index in
                guard model.items.indices.contains(index) else { return }
                proxy.scrollTo(model.items[index].id)
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func panelBackground(style: PanelStyle) -> some View {
        switch style {
        case .liquidGlass:
            self.background {
                ClearLensGlassBackground(cornerRadius: SwitcherLayout.liquidCornerRadius)
            }
        case .frosted:
            self.glassEffect(.regular, in: .rect(cornerRadius: SwitcherLayout.frostedCornerRadius))
        }
    }
}

/// 无雾化通透液态玻璃背景（AppKit NSGlassEffectView 透镜变体，见 PrivateAPI.LiquidGlass）。
/// 作为独立背景视图放置，避免 NSGlassEffectView 对前景应用图标叠加 vibrancy 滤镜或边缘位移扭曲。
private struct ClearLensGlassBackground: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.cornerRadius = cornerRadius
        LiquidGlass.configureClearLens(view)
        return view
    }

    func updateNSView(_ view: NSGlassEffectView, context: Context) {
        if view.cornerRadius != cornerRadius {
            view.cornerRadius = cornerRadius
        }
    }
}

/// Stick 模式底部提示栏。
private struct StickFooter: View {
    let state: SwitcherPanelState

    private var isLiquid: Bool { state.style == .liquidGlass }

    var body: some View {
        HStack(spacing: 14) {
            if let action = state.action {
                Text(action.title)
                    .fontWeight(.semibold)
                    .foregroundStyle(action.color)
                Text("按角标选择目标 · 再按 \(action.key) 作用于选中项 · Esc 取消")
            } else {
                Text("Stick")
                    .fontWeight(.semibold)
                    .foregroundStyle(isLiquid ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                Text("角标 跳转")
                Text("W 关闭")
                Text("Q 退出")
                Text("M 最小化")
                Text("H 隐藏")
                Text("F 全屏")
                Text("Esc 退出")
            }
        }
        .font(.system(size: 12, weight: isLiquid ? .medium : .regular))
        .foregroundStyle(isLiquid ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
        .shadow(color: isLiquid ? .black.opacity(0.75) : .clear, radius: 2, y: 1)
        .frame(maxWidth: .infinity)
    }
}

private struct ItemView: View {
    let item: SwitcherItem
    let thumbnail: CGImage?
    let isSelected: Bool
    let state: SwitcherPanelState

    private var isLiquid: Bool { state.style == .liquidGlass }

    /// 正在输入双字母时，不匹配前缀的项变暗。
    private var isFilteredOut: Bool {
        guard let prefix = state.pendingPrefix else { return false }
        return !(item.hint?.hasPrefix(prefix) ?? false)
    }

    var body: some View {
        Group {
            if state.showThumbnails {
                thumbnailContent
            } else {
                iconContent
            }
        }
        .padding(state.showThumbnails ? 8 : 10)
        .frame(
            width: SwitcherLayout.itemWidth(showThumbnails: state.showThumbnails),
            height: SwitcherLayout.itemHeight(showThumbnails: state.showThumbnails)
        )
        .opacity(!isLiquid && item.isDimmed ? 0.55 : 1)
        .background {
            if isSelected {
                if isLiquid {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.white.opacity(0.12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(0.7), .white.opacity(0.2)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 1.2
                                )
                        }
                } else {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.accentColor.opacity(0.35))
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if let hint = item.hint {
                hintLabel(hint)
                    .font(.system(size: state.showThumbnails ? 15 : 14, weight: .bold, design: .monospaced))
                    .padding(.horizontal, state.showThumbnails ? 6 : 5)
                    .frame(minWidth: state.showThumbnails ? 26 : 24, minHeight: state.showThumbnails ? 26 : 24)
                    .background(Capsule().fill(state.action?.color ?? Color.accentColor))
                    .overlay {
                        if isLiquid {
                            Capsule().strokeBorder(.white.opacity(0.32), lineWidth: 0.5)
                        }
                    }
                    .shadow(color: isLiquid ? .black.opacity(0.28) : .clear, radius: 3, y: 1)
                    .padding(state.showThumbnails ? 14 : 6)
            }
        }
        .opacity(isFilteredOut ? 0.2 : 1)
        .contentShape(.rect)
    }

    private var iconContent: some View {
        VStack(spacing: 6) {
            icon
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 64, height: 64)
                .opacity(isLiquid && item.isDimmed ? 0.55 : 1)
                .shadow(color: isLiquid ? .black.opacity(0.28) : .clear, radius: 5, y: 2)
            titleText
                .font(.system(size: 12, weight: isLiquid ? .semibold : .medium))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .opacity(isLiquid && item.isDimmed ? 0.65 : 1)
                .shadow(color: isLiquid ? .black.opacity(0.8) : .clear, radius: 2, y: 1)
            Text(item.appName)
                .font(.system(size: 10, weight: isLiquid ? .medium : .regular))
                .foregroundStyle(isLiquid ? AnyShapeStyle(.white.opacity(0.78)) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .opacity(isLiquid && item.isDimmed ? 0.65 : 1)
                .shadow(color: isLiquid ? .black.opacity(0.8) : .clear, radius: 2, y: 1)
        }
    }

    private var thumbnailContent: some View {
        VStack(spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isLiquid ? Color.black.opacity(0.22) : Color.primary.opacity(0.06))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isLiquid ? Color.white.opacity(0.14) : Color.primary.opacity(0.08),
                                lineWidth: 0.5
                            )
                    }

                if let thumbnail {
                    Image(decorative: thumbnail, scale: 2.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                        .padding(2)
                } else {
                    icon
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 64, height: 64)
                        .opacity(0.85)
                        .shadow(color: isLiquid ? .black.opacity(0.28) : .clear, radius: 4, y: 2)
                }
            }
            .frame(width: SwitcherLayout.thumbnailWidth, height: SwitcherLayout.thumbnailHeight)
            .overlay(alignment: .bottomTrailing) {
                if thumbnail != nil {
                    icon
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 30, height: 30)
                        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                        .padding(7)
                }
            }
            .opacity(isLiquid && item.isDimmed ? 0.55 : 1)

            VStack(spacing: 2) {
                titleText
                    .font(.system(size: 13, weight: isLiquid ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .opacity(isLiquid && item.isDimmed ? 0.65 : 1)
                    .shadow(color: isLiquid ? .black.opacity(0.8) : .clear, radius: 2, y: 1)
                Text(item.appName)
                    .font(.system(size: 11, weight: isLiquid ? .medium : .regular))
                    .foregroundStyle(isLiquid ? AnyShapeStyle(.white.opacity(0.78)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .opacity(isLiquid && item.isDimmed ? 0.65 : 1)
                    .shadow(color: isLiquid ? .black.opacity(0.8) : .clear, radius: 2, y: 1)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var titleText: Text {
        let title = item.title
        if isLiquid {
            return Text("\(Text(title.prefix).foregroundStyle(.white.opacity(0.68)))\(Text(title.distinct).foregroundStyle(.white))\(Text(title.suffix).foregroundStyle(.white.opacity(0.68)))")
        }
        return Text("\(Text(title.prefix).foregroundStyle(.tertiary))\(Text(title.distinct))\(Text(title.suffix).foregroundStyle(.tertiary))")
    }

    /// 已输入的前缀部分淡化，剩下要按的字母保持醒目。
    private func hintLabel(_ hint: String) -> Text {
        if let prefix = state.pendingPrefix, hint.hasPrefix(prefix) {
            let rest = String(hint.dropFirst(prefix.count))
            return Text("\(Text(prefix).foregroundStyle(.white.opacity(0.45)))\(Text(rest).foregroundStyle(.white))")
        }
        return Text(hint).foregroundStyle(.white)
    }

    private var icon: Image {
        if let nsImage = item.icon { Image(nsImage: nsImage) } else { Image(systemName: "macwindow") }
    }
}
