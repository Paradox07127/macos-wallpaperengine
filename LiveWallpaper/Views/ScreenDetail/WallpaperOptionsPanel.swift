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
        case .large: available / 2
        }
    }
}

struct WallpaperOptionsPanel<Content: View>: View {
    @Binding var mode: WallpaperOptionsPanelMode
    let bottomLimit: CGFloat?
    var title = Text("Wallpaper Properties")
    var showLabel = Text("Show Wallpaper Properties")
    var hideLabel = Text("Hide Wallpaper Properties")
    var edge: HorizontalEdge = .trailing
    @ViewBuilder let content: (CGFloat) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let inset = WallpaperOptionsPanelMode.margin
            let available = CGSize(width: max(0, proxy.size.width - 2 * inset),
                                   height: max(0, min(bottomLimit ?? proxy.size.height, proxy.size.height) - 2 * inset))
            Group {
                switch mode {
                case .collapsed:
                    GlassIconButton("slider.horizontal.3") { mode = .small }
                        .help(showLabel)
                        .accessibilityLabel(showLabel)
                case .small, .large:
                    panel(available: available)
                }
            }
            .padding(inset)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: edge == .leading ? .topLeading : .topTrailing)
        }
        .animation(reduceMotion ? DesignTokens.Motion.reducedMotionFade : DesignTokens.Motion.disclosure, value: mode)
    }

    @ViewBuilder
    private func panel(available: CGSize) -> some View {
        let width = mode.width(available: available.width)
        let stack = VStack(spacing: 0) {
            header
            content(width)
        }
        .frame(width: width)
        let base = RoundedRectangle(cornerRadius: DesignTokens.Corner.panel, style: .continuous)
            .fill(DesignTokens.EditDesk.Colors.panel.opacity(DesignTokens.Opacity.dimmedIcon))
        if mode == .large {
            stack
                .frame(height: available.height, alignment: .top)
                .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.panel))
                .background(base)
        } else {
            ContentHeightCap(maxHeight: available.height) { stack }
                .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.panel))
                .background(base)
        }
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

private struct ContentHeightCap: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: ideal.width, height: min(ideal.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
