import AppKit
import Observation
import SwiftUI

struct SwitcherItem: Identifiable {
    let id: CGWindowID
    let title: String
    let appName: String
    let icon: NSImage?
    let hint: String?
    /// 最小化或所属应用已隐藏
    let isDimmed: Bool
}

/// 切换器面板（液态玻璃）。
///
/// 用 nonactivatingPanel：显示时不抢走当前应用的焦点，所以键盘输入仍由全局监听处理。
final class SwitcherPanel {
    var onHover: ((Int) -> Void)?
    var onClick: ((Int) -> Void)?
    private(set) var columns = 1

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

    func update(items: [SwitcherItem], selected: Int) {
        model.items = items
        model.selected = selected
        layout(on: panel.isVisible ? panel.screen : Self.screenWithMouse())
    }

    func select(_ index: Int) {
        model.selected = index
    }

    func show() {
        layout(on: Self.screenWithMouse())
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }

    /// 根据窗口数量计算网格列数和面板大小，并居中到指定屏幕。
    private func layout(on screen: NSScreen?) {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        typealias L = SwitcherLayout
        let count = max(model.items.count, 1)
        let maxColumns = max(1, Int((visible.width * 0.85 - 2 * L.padding + L.spacing) / (L.itemWidth + L.spacing)))
        columns = min(count, maxColumns)
        let rows = Int((Double(count) / Double(columns)).rounded(.up))
        model.columns = columns

        let width = CGFloat(columns) * (L.itemWidth + L.spacing) - L.spacing + 2 * L.padding
        let fullHeight = CGFloat(rows) * (L.itemHeight + L.spacing) - L.spacing + 2 * L.padding
        let height = min(fullHeight, visible.height * 0.85)
        let frame = NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
        panel.setFrame(frame.integral, display: true)
    }

    private static func screenWithMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }
}

/// 让面板在没有成为焦点窗口时也能响应第一次点击。
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private enum SwitcherLayout {
    static let itemWidth: CGFloat = 150
    static let itemHeight: CGFloat = 140
    static let spacing: CGFloat = 10
    static let padding: CGFloat = 18
    static let cornerRadius: CGFloat = 28
}

@Observable
private final class SwitcherModel {
    var items: [SwitcherItem] = []
    var selected = 0
    var columns = 1
    @ObservationIgnored var onHover: (Int) -> Void = { _ in }
    @ObservationIgnored var onClick: (Int) -> Void = { _ in }
}

private struct SwitcherView: View {
    let model: SwitcherModel

    var body: some View {
        Group {
            if model.items.isEmpty {
                Text("没有可切换的窗口")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                grid
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: SwitcherLayout.cornerRadius))
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.fixed(SwitcherLayout.itemWidth), spacing: SwitcherLayout.spacing),
                                   count: model.columns),
                    spacing: SwitcherLayout.spacing
                ) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        ItemView(item: item, isSelected: index == model.selected)
                            .id(item.id)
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

private struct ItemView: View {
    let item: SwitcherItem
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 6) {
            icon
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 64, height: 64)
            Text(item.title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
            Text(item.appName)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(10)
        .frame(width: SwitcherLayout.itemWidth, height: SwitcherLayout.itemHeight)
        .opacity(item.isDimmed ? 0.55 : 1)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.35) : .clear)
        }
        .overlay(alignment: .topLeading) {
            if let hint = item.hint {
                Text(hint)
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(Capsule().fill(Color.accentColor))
                    .padding(6)
            }
        }
        .contentShape(.rect)
    }

    private var icon: Image {
        if let nsImage = item.icon { Image(nsImage: nsImage) } else { Image(systemName: "macwindow") }
    }
}
