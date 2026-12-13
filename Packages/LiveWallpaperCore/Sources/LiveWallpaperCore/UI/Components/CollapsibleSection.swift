import SwiftUI

/// The `trailingAccessory` slot is kept outside the expand `Button` so its taps don't fight collapse/expand.
public struct CollapsibleSection<Content: View, TrailingAccessory: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    @Binding var isExpanded: Bool
    @ViewBuilder var trailingAccessory: () -> TrailingAccessory
    @ViewBuilder var content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var minimumHitSize: CGFloat {
        28
    }

    public init(
        title: LocalizedStringKey,
        systemImage: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder trailingAccessory: @escaping () -> TrailingAccessory,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self._isExpanded = isExpanded
        self.trailingAccessory = trailingAccessory
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Button {
                    withAnimation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.disclosure)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: DesignTokens.Spacing.sm) {
                        Label(title, systemImage: systemImage)
                            .font(DesignTokens.Typography.sectionTitle)
                            .foregroundStyle(DesignTokens.Colors.textPrimary)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: Self.minimumHitSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(title))
                .accessibilityHint(isExpanded
                    ? Text("Click to collapse", comment: "A11y hint for an expanded collapsible section header.")
                    : Text("Click to expand", comment: "A11y hint for a collapsed section header."))
                .accessibilityAddTraits(isExpanded ? [.isHeader, .isSelected] : .isHeader)

                trailingAccessory()

                Button {
                    withAnimation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.disclosure)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(DesignTokens.EditDesk.Typography.floatName)
                        .foregroundStyle(DesignTokens.Colors.textSecondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: Self.minimumHitSize, height: Self.minimumHitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityHidden(true)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    Divider()
                    content()
                }
                .padding(.top, DesignTokens.Spacing.md)
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .top)),
                        removal: .opacity
                    )
                )
            }
        }
    }
}

extension CollapsibleSection where TrailingAccessory == EmptyView {
    public init(
        title: LocalizedStringKey,
        systemImage: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title: title,
            systemImage: systemImage,
            isExpanded: isExpanded,
            trailingAccessory: { EmptyView() },
            content: content
        )
    }
}
