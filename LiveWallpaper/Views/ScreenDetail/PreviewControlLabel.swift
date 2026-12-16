import LiveWallpaperCore
import SwiftUI

extension EnvironmentValues {
    @Entry var compactPreviewControls = false
    @Entry var previewControlsAsGlassButtons = false
}

struct PreviewControlLabel: View {
    let systemImage: String
    let title: LocalizedStringKey
    var isActive = false
    var tint: Color?
    var iconRotation = Angle.zero
    @Environment(\.compactPreviewControls) private var compact

    /// Wide enough for the longest caption at this size in every shipped
    /// language; past that the caption truncates rather than the row reflowing.
    static let width: CGFloat = 54

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: systemImage)
                .font(DesignTokens.Glyph.previewControl)
                .rotationEffect(iconRotation)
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

struct PreviewControlButton: View {
    let systemImage: String
    let title: LocalizedStringKey
    var isActive = false
    var isOn: Bool?
    var tint: Color?
    var badge = false
    let action: () -> Void
    @Environment(\.previewControlsAsGlassButtons) private var asGlassButton
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        if asGlassButton {
            GlassIconButton(systemImage, size: .regular, tint: isOn == true ? .accentColor : tint, action: action)
        } else {
            Button(action: action) {
                PreviewControlLabel(systemImage: systemImage, title: title, isActive: isOn ?? isActive, tint: tint)
                    .background {
                        if isOn == true {
                            // Negative padding matches the fit-mode segment's 3pt inset without changing the row height.
                            Capsule()
                                .fill(GlassSegmentedShell.flatSelectionFill(appearsActive: appearsActive))
                                .padding(.vertical, -3)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if badge {
                            Image(systemName: "checkmark.circle.fill")
                                .font(DesignTokens.Glyph.previewControlBadge)
                                .foregroundStyle(DesignTokens.Colors.Status.active)
                                .accessibilityHidden(true)
                        }
                    }
            }
        }
    }
}
