import LiveWallpaperCore
import SwiftUI

enum WallpaperOptionsPanelMode: String {
    case collapsed
    case small
    case large
}

struct WallpaperOptionsPanel<Content: View>: View {
    @Binding var mode: WallpaperOptionsPanelMode
    let bottomLimit: CGFloat?
    @ViewBuilder let content: (CGFloat) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let inset = DesignTokens.EditDesk.Spacing.s12
            let available = CGSize(width: max(0, proxy.size.width - 2 * inset),
                                   height: max(0, min(bottomLimit ?? proxy.size.height, proxy.size.height) - 2 * inset))
            Group {
                switch mode {
                case .collapsed:
                    GlassIconButton("slider.horizontal.3") { mode = .small }
                        .help(Text("Show Wallpaper Properties"))
                        .accessibilityLabel(Text("Show Wallpaper Properties"))
                case .small, .large:
                    panel(available: available)
                }
            }
            .padding(inset)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
        }
        .animation(reduceMotion ? DesignTokens.Motion.reducedMotionFade : DesignTokens.Motion.disclosure, value: mode)
    }

    @ViewBuilder
    private func panel(available: CGSize) -> some View {
        let width = mode == .large ? available.width / 2 : min(DesignTokens.Inspector.defaultWidth, available.width)
        let stack = VStack(spacing: 0) {
            header
            content(width)
        }
        .frame(width: width)
        if mode == .large {
            stack
                .frame(height: available.height, alignment: .top)
                .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.panel))
        } else {
            ContentHeightCap(maxHeight: available.height) { stack }
                .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.panel))
        }
    }

    private var header: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Text("Wallpaper Properties")
                .font(DesignTokens.Typography.bodyEmphasized)
                .lineLimit(1)
            Spacer(minLength: 0)
            GlassIconButton("minus", size: .regular) { mode = .collapsed }
                .help(Text("Hide Wallpaper Properties"))
                .accessibilityLabel(Text("Hide Wallpaper Properties"))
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
