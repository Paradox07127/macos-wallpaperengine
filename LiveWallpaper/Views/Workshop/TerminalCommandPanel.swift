#if !LITE_BUILD
import AppKit
import LiveWallpaperCore
import SwiftUI

struct TerminalCommandPanel: View {
    let command: String
    var onCopied: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: DesignTokens.Spacing.md) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(command)
                    .font(DesignTokens.Typography.codeCaption)
                    .foregroundStyle(.primary)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: DesignTokens.Spacing.xs) {
                Button(action: copyToClipboard) {
                    Label("Copy", systemImage: "doc.on.clipboard")
                        .font(DesignTokens.Typography.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(Text("Copy command to clipboard"))

                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
                } label: {
                    Label("Terminal", systemImage: "terminal")
                        .font(DesignTokens.Typography.caption)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityLabel(Text("Open Terminal.app"))
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, DesignTokens.Spacing.sm)
        .background(Color(.controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Corner.sm, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.Corner.sm, style: .continuous)
                .strokeBorder(Color.primary.opacity(DesignTokens.Card.strokeOpacity), lineWidth: DesignTokens.Card.strokeWidth)
        }
    }

    private func copyToClipboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(command, forType: .string) {
            onCopied()
        }
    }
}
#endif
