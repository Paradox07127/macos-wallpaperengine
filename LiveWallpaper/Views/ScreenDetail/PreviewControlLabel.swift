import LiveWallpaperCore
import SwiftUI

extension EnvironmentValues {
    @Entry var compactPreviewControls = false
}

struct PreviewControlLabel: View {
    let systemImage: String
    let title: LocalizedStringKey
    var isActive = false
    var tint: Color?
    @Environment(\.compactPreviewControls) private var compact

    /// Wide enough for the longest caption at this size in every shipped
    /// language; past that the caption truncates rather than the row reflowing.
    static let width: CGFloat = 54

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: systemImage)
                .font(DesignTokens.Glyph.previewControl)
                .frame(height: 18)
                .foregroundStyle(tint ?? captionColor)
            if !compact {
                Text(title)
                    .font(DesignTokens.Typography.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .foregroundStyle(captionColor)
        .frame(width: compact ? 32 : Self.width, height: 32)
        .contentShape(Rectangle())
        .atlasRole("PreviewControl", label: systemImage)
    }

    private var captionColor: Color {
        DesignTokens.Colors.overlayForeground.opacity(isActive ? 1 : DesignTokens.Opacity.restingSegment)
    }
}
