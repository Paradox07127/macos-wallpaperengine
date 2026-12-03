import LiveWallpaperCore
import SwiftUI

extension EnvironmentValues {
    @Entry var compactPreviewControls = false
}

struct PreviewControlLabel: View {
    let systemImage: String
    private let caption: Text
    var isActive = false
    var tint: Color?
    private var hugsCaption = false
    @Environment(\.compactPreviewControls) private var compact

    init(systemImage: String, title: LocalizedStringKey, isActive: Bool = false, tint: Color? = nil) {
        self.systemImage = systemImage
        caption = Text(title)
        self.isActive = isActive
        self.tint = tint
    }

    init(systemImage: String, value: String, isActive: Bool = true) {
        self.systemImage = systemImage
        caption = Text(verbatim: value)
        self.isActive = isActive
        hugsCaption = true
    }

    /// Wide enough for the longest caption at this size in every shipped
    /// language; past that the caption truncates rather than the row reflowing.
    static let width: CGFloat = 54

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: systemImage)
                .font(DesignTokens.Glyph.previewControl)
                .frame(height: 18)
            if !compact {
                caption
                    .font(DesignTokens.Typography.caption)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .foregroundStyle(resolvedTint)
        .frame(width: compact ? 32 : (hugsCaption ? nil : Self.width), height: 32)
        .frame(minWidth: compact ? nil : Self.width)
        .contentShape(Rectangle())
        .atlasRole("PreviewControl", label: systemImage)
    }

    private var resolvedTint: AnyShapeStyle {
        if let tint {
            return AnyShapeStyle(tint)
        }
        return AnyShapeStyle(
            DesignTokens.Colors.overlayForeground.opacity(isActive ? 1 : DesignTokens.Opacity.restingSegment)
        )
    }
}
