import LiveWallpaperCore
import SwiftUI

extension View {
    func foldTransition() -> some View {
        modifier(FoldTransition())
    }
}

private struct FoldTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : .modifier(active: Fold(fraction: 0), identity: Fold(fraction: 1)))
    }
}

private struct Fold: ViewModifier, Animatable {
    var fraction: CGFloat

    nonisolated var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    private static let bleed = DesignTokens.Spacing.xl

    func body(content: Content) -> some View {
        // An overshooting curve carries the interpolated value past either end; a height can't go negative or past full.
        let shown = min(max(fraction, 0), 1)
        FoldLayout(fraction: shown) { content }
            .mask {
                Rectangle().padding(EdgeInsets(
                    top: -Self.bleed, leading: -Self.bleed, bottom: shown < 1 ? 0 : -Self.bleed, trailing: -Self.bleed
                ))
            }
            .opacity(shown)
    }
}

private struct FoldLayout: Layout {
    let fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let full = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: full.width, height: full.height * fraction)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
