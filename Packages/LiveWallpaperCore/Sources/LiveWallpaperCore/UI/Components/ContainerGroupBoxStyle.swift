import SwiftUI

public extension EnvironmentValues {
    @Entry var groupBoxOverGlass = false
}

public struct ContainerGroupBoxStyle: GroupBoxStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        ContainerGroupBox(configuration: configuration)
    }
}

private struct ContainerGroupBox: View {
    let configuration: GroupBoxStyleConfiguration
    @Environment(\.groupBoxOverGlass) private var overGlass

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            configuration.label
                .font(DesignTokens.Typography.sectionTitle)
            configuration.content
        }
        .padding(.horizontal, DesignTokens.GroupBox.inset)
        .padding(.vertical, DesignTokens.GroupBox.inset)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Corner.panel, style: .continuous)
                .fill(overGlass ? DesignTokens.EditDesk.Colors.fillNavPill : DesignTokens.Colors.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Corner.panel, style: .continuous)
                .strokeBorder(
                    DesignTokens.Colors.separator.opacity(DesignTokens.Opacity.strongStroke),
                    lineWidth: DesignTokens.Card.strokeWidth
                )
        )
        .atlasRole("ContainerGroupBoxStyle")
    }
}
