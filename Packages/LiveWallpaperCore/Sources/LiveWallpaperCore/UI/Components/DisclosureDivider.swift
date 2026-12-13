import SwiftUI

/// Full-width hairline with a centred capsule that expands or collapses the content above it.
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
                }
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .padding(.horizontal, DesignTokens.Spacing.sm)
                .padding(.vertical, DesignTokens.Spacing.xxs)
                .background {
                    Capsule().fill(DesignTokens.Colors.surfaceRaised)
                    Capsule().fill(DesignTokens.Colors.textPrimary.opacity(isHovered ? DesignTokens.Opacity.hoverFill : 0))
                }
                .overlay(Capsule().strokeBorder(DesignTokens.Colors.separator, lineWidth: 0.5))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .accessibilityValue(isExpanded
                ? Text("Expanded", bundle: .appLanguage, comment: "A11y value of a show more / show less control whose content is fully shown.")
                : Text("Collapsed", bundle: .appLanguage, comment: "A11y value of a show more / show less control whose content is cut short."))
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
