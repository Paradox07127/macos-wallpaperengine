import SwiftUI

public struct DisclosureDivider: View {
    private let title: Text
    @Binding private var isExpanded: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    public init(_ title: Text, isExpanded: Binding<Bool>) {
        self.title = title
        _isExpanded = isExpanded
    }

    public var body: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            line
            Button {
                withAnimation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.disclosure)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    title
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .padding(.horizontal, DesignTokens.Spacing.sm)
                .padding(.vertical, DesignTokens.Spacing.xxs)
            }
            .buttonStyle(PillStyle(isHovered: isHovered))
            .onHover { isHovered = $0 }
            .accessibilityValue(isExpanded
                ? Text("Expanded", comment: "A11y value of a show more / show less control whose content is fully shown.")
                : Text("Collapsed", comment: "A11y value of a show more / show less control whose content is cut short."))
            line
        }
    }

    private var line: some View {
        Rectangle()
            .fill(DesignTokens.Colors.separator)
            .frame(height: 0.5)
            .frame(maxWidth: .infinity)
    }
}

/// The compact pill drawn inside a taller transparent hit region.
private struct PillStyle: ButtonStyle {
    let isHovered: Bool
    private static let minimumHitHeight: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        let wash = configuration.isPressed ? DesignTokens.Opacity.activeFill : isHovered ? DesignTokens.Opacity.hoverFill : 0
        return configuration.label
            .background {
                Capsule().fill(DesignTokens.Colors.surfaceRaised)
                Capsule().fill(DesignTokens.Colors.textPrimary.opacity(wash))
            }
            .overlay(Capsule().strokeBorder(DesignTokens.Colors.separator, lineWidth: 0.5))
            .frame(minHeight: Self.minimumHitHeight)
            .contentShape(Rectangle())
    }
}
