import LiveWallpaperCore
import SwiftUI

enum WallpaperOptionsPanelMode: String {
    case collapsed
    case small
    case large

    static let margin = DesignTokens.EditDesk.Spacing.s12

    func width(available: CGFloat) -> CGFloat {
        switch self {
        case .collapsed: DesignTokens.iconButtonDiameter(.large)
        case .small: min(DesignTokens.Inspector.defaultWidth, available)
        case .large: min(available, max(DesignTokens.Inspector.defaultWidth, available / 2))
        }
    }
}

enum WallpaperOptionsPanelPlacement {
    static func origin(beside object: CGRect, panel: CGSize, in bounds: CGRect) -> CGPoint {
        let gap = DesignTokens.Spacing.sm
        let aligned = clamp(object.origin, panel: panel, in: bounds)
        let candidates = [
            CGPoint(x: object.maxX + gap, y: aligned.y),
            CGPoint(x: object.minX - gap - panel.width, y: aligned.y),
            CGPoint(x: aligned.x, y: object.minY - gap - panel.height),
            CGPoint(x: aligned.x, y: object.maxY + gap),
        ]
        return candidates.first { bounds.contains(CGRect(origin: $0, size: panel)) }
            ?? clamp(candidates[0], panel: panel, in: bounds)
    }

    static func clamp(_ origin: CGPoint, panel: CGSize, in bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(origin.x, bounds.minX), max(bounds.minX, bounds.maxX - panel.width)),
                y: min(max(origin.y, bounds.minY), max(bounds.minY, bounds.maxY - panel.height)))
    }
}

struct WallpaperOptionsPanel<Content: View>: View {
    @Binding var mode: WallpaperOptionsPanelMode
    let bottomLimit: CGFloat?
    var title = Text("Wallpaper Properties")
    var showLabel = Text("Show Wallpaper Properties")
    var hideLabel = Text("Hide Wallpaper Properties")
    var edge: HorizontalEdge = .trailing
    var anchor: CGRect?
    var anchorID: AnyHashable?
    @ViewBuilder let content: (CGFloat) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var size = CGSize.zero
    @State private var dragged: CGPoint?
    @State private var dragStart: CGPoint?
    /// Resets on cancellation too, which `onEnded` never sees.
    @GestureState private var isDragging = false

    var body: some View {
        GeometryReader { proxy in
            let inset = WallpaperOptionsPanelMode.margin
            let available = CGSize(width: max(0, proxy.size.width - 2 * inset),
                                   height: max(0, min(bottomLimit ?? proxy.size.height, proxy.size.height) - 2 * inset))
            let bounds = CGRect(origin: CGPoint(x: inset, y: inset), size: available)
            // The width is known before the panel measures itself, so an anchored panel picks its side on the first frame.
            let footprint = CGSize(width: mode.width(available: available.width), height: size.height)
            let placed = mode == .collapsed ? nil : dragged ?? (mode == .large ? nil : anchor.map {
                WallpaperOptionsPanelPlacement.origin(beside: $0, panel: footprint, in: bounds)
            })
            let origin = placed.map { WallpaperOptionsPanelPlacement.clamp($0, panel: footprint, in: bounds) }
            let resting = origin ?? CGPoint(x: edge == .leading ? bounds.minX : bounds.maxX - footprint.width, y: bounds.minY)
            Group {
                switch mode {
                case .collapsed:
                    GlassIconButton("slider.horizontal.3") { mode = .small }
                        .help(showLabel)
                        .accessibilityLabel(showLabel)
                case .small, .large:
                    panel(available: available, move: move(from: resting, panel: footprint, in: bounds))
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .pageGuideTarget(.optionsPanel)
            .offset(x: origin?.x ?? 0, y: origin?.y ?? 0)
            .padding(origin == nil ? inset : 0)
            .frame(width: proxy.size.width, height: proxy.size.height,
                   alignment: origin == nil && edge == .trailing ? .topTrailing : .topLeading)
        }
        .animation(animation, value: mode)
        .animation(animation, value: anchorID)
        .animation(animation, value: size)
        .onChange(of: anchorID) { dragged = nil }
        .onChange(of: mode) { dragged = nil }
        .onChange(of: isDragging) { _, dragging in
            if !dragging { dragStart = nil }
        }
    }

    /// nil under Reduce Motion: any curve, even a fade's, still slides and resizes the panel.
    private var animation: Animation? {
        reduceMotion ? nil : DesignTokens.Motion.disclosure
    }

    private func move(from resting: CGPoint, panel: CGSize, in bounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                let start = dragStart ?? resting
                dragStart = start
                dragged = WallpaperOptionsPanelPlacement.clamp(
                    CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height),
                    panel: panel, in: bounds
                )
            }
    }

    /// One layout for both sizes: separate branches would rebuild `content` and drop its state on every resize.
    private func panel(available: CGSize, move: some Gesture) -> some View {
        let width = mode.width(available: available.width)
        return ContentHeightCap(maxHeight: available.height, fillsHeight: mode == .large) {
            VStack(spacing: 0) {
                header
                    .contentShape(Rectangle())
                    .gesture(move)
                    .grabCursor(dragging: isDragging)
                content(width)
                    .environment(\.groupBoxOverGlass, true)
            }
            .frame(width: width)
        }
        .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.panel))
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Corner.panel, style: .continuous)
                .fill(DesignTokens.EditDesk.Colors.panel.opacity(DesignTokens.Opacity.dimmedIcon))
        )
    }

    private var header: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            title
                .font(DesignTokens.Typography.bodyEmphasized)
                .lineLimit(1)
            Spacer(minLength: 0)
            GlassIconButton("minus", size: .regular) { mode = .collapsed }
                .help(hideLabel)
                .accessibilityLabel(hideLabel)
            let enlarged = mode == .large
            GlassIconButton(enlarged ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", size: .regular) {
                mode = enlarged ? .small : .large
            }
            .help(Text(enlarged ? "Shrink Panel" : "Expand Panel"))
            .accessibilityLabel(Text(enlarged ? "Shrink Panel" : "Expand Panel"))
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.top, DesignTokens.Spacing.md)
    }
}

private extension View {
    @ViewBuilder
    func grabCursor(dragging: Bool) -> some View {
        if #available(macOS 15.0, *) {
            pointerStyle(dragging ? .grabActive : .grabIdle)
        } else {
            self
        }
    }
}

private struct ContentHeightCap: Layout {
    let maxHeight: CGFloat
    /// Takes the whole `maxHeight` whatever the content's own height.
    let fillsHeight: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: ideal.width, height: fillsHeight ? maxHeight : min(ideal.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
