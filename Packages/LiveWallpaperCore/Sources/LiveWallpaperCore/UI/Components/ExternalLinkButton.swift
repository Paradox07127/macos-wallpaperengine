import SwiftUI

public struct ExternalLinkButton: View {
    private let title: Text
    private let action: () -> Void

    public init(_ title: Text, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.init(Text(title), action: action)
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                title
                Image(systemName: "arrow.up.right")
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}
