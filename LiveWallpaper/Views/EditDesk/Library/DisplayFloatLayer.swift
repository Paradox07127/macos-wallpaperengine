import AppKit
import CoreGraphics
import LiveWallpaperCore
import SwiftUI

/// Pure float-layer geometry and wording — kept static so tests drive it without a window.
enum FloatLayerGeometry {
    /// Read only by `LibraryGridPreviewTests.stripShows`, which no test calls.
    static let panelTop: CGFloat = 14
    static let panelHeight: CGFloat = 104

    static let panelWidthShare: CGFloat = 0.85
    static let panelHeightShare: CGFloat = 0.65
    static let panelInset = DesignTokens.EditDesk.Spacing.gutter
    /// A display's name row under it, and the gap between displays, so a name never sits on the display below.
    static let nameHeight: CGFloat = 20
    static let highlightScale: CGFloat = 1.04

    /// The panel centred in a `window`-sized space, and each display's rect in it, both top-left origin.
    /// `frames` are global display frames (AppKit, y-up): the arrangement keeps their positions and proportions.
    static func layout(
        window: CGSize, frames: [CGDirectDisplayID: CGRect]
    ) -> (panel: CGRect, displays: [CGDirectDisplayID: CGRect]) {
        let panelSize = CGSize(width: window.width * panelWidthShare, height: window.height * panelHeightShare)
        let panel = CGRect(
            origin: CGPoint(x: (window.width - panelSize.width) / 2, y: (window.height - panelSize.height) / 2),
            size: panelSize
        )
        let box = panel.insetBy(dx: panelInset, dy: panelInset)
        let bounds = DisplayArrangementLayout.bounds(of: Array(frames.values))
        let scale = DisplayArrangementLayout.scale(
            bounds: bounds, in: CGSize(width: box.width, height: box.height - nameHeight)
        )
        let originX = box.minX + (box.width - bounds.width * scale) / 2
        let originY = box.minY + (box.height - nameHeight - bounds.height * scale) / 2
        let displays = frames.mapValues {
            DisplayArrangementLayout.tileRect(for: $0, bounds: bounds, scale: scale, gap: nameHeight)
                .offsetBy(dx: originX, dy: originY)
        }
        return (panel, displays)
    }

    static func thumbnailAccessibilityLabel(displayName: String) -> String {
        String(localized: "Drop target: \(displayName)", bundle: .appLanguage)
    }
}

/// The drop panel a library drag brings in over the modal or the grid: the window dims and every display sits in
/// the panel where it really is. It reports where each display landed and never hit-tests the drag itself —
/// `LibraryDragController` owns the hit test and the apply.
struct DisplayFloatLayer: View {
    let targets: [ModalDisplayTarget]
    /// Global display frames by display; a target without one is not drawn.
    let frames: [CGDirectDisplayID: CGRect]
    let highlighted: CGDirectDisplayID?
    /// The dragged wallpaper, shown inside the highlighted display.
    let preview: CGImage?
    let onTargetFrame: (FloatTargetFrame) -> Void

    var body: some View {
        GeometryReader { proxy in
            let layout = FloatLayerGeometry.layout(window: proxy.size, frames: frames)
            ZStack(alignment: .topLeading) {
                DesignTokens.EditDesk.Colors.modalScrim
                Color.clear
                    .adaptiveGlassSurface(.roundedRectangle(DesignTokens.EditDesk.Corner.floatPanel))
                    .shadow(
                        color: DesignTokens.EditDesk.Shadow.floatPanel.color,
                        radius: DesignTokens.EditDesk.Shadow.floatPanel.radius,
                        y: DesignTokens.EditDesk.Shadow.floatPanel.y
                    )
                    .frame(width: layout.panel.width, height: layout.panel.height)
                    .position(x: layout.panel.midX, y: layout.panel.midY)
                ForEach(targets) { target in
                    if let rect = layout.displays[target.id] {
                        FloatDisplayThumbnail(
                            target: target,
                            size: rect.size,
                            preview: preview,
                            isHighlighted: highlighted == target.id,
                            onTargetFrame: onTargetFrame
                        )
                        .position(x: rect.midX, y: rect.midY)
                        Text(verbatim: target.name)
                            .font(DesignTokens.EditDesk.Typography.floatName)
                            .foregroundStyle(DesignTokens.EditDesk.Colors.textSecondary)
                            .lineLimit(1)
                            .frame(width: rect.width, height: FloatLayerGeometry.nameHeight)
                            .position(x: rect.midX, y: rect.maxY + FloatLayerGeometry.nameHeight / 2)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct FloatDisplayThumbnail: View {
    let target: ModalDisplayTarget
    let size: CGSize
    let preview: CGImage?
    let isHighlighted: Bool
    let onTargetFrame: (FloatTargetFrame) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        artwork
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.chip))
            .overlay(alignment: .topTrailing) { shortcutBadge }
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.chip)
                    .strokeBorder(
                        isHighlighted ? DesignTokens.Colors.accent : DesignTokens.EditDesk.Colors.strokeShell,
                        lineWidth: isHighlighted ? 2 : 1
                    )
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(EditDeskCoordinateSpace.name)) } action: {
                onTargetFrame(FloatTargetFrame(id: target.id, rect: $0))
            }
            .scaleEffect(isHighlighted && !reduceMotion ? FloatLayerGeometry.highlightScale : 1)
            .animation(DesignTokens.Motion.feedback, value: isHighlighted)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: FloatLayerGeometry.thumbnailAccessibilityLabel(displayName: target.name)))
    }

    @ViewBuilder
    private var artwork: some View {
        if isHighlighted, let preview {
            Image(decorative: preview, scale: 1)
                .resizable()
                .scaledToFill()
        } else if let thumbnail = target.thumbnail {
            Image(decorative: thumbnail, scale: 1)
                .resizable()
                .scaledToFill()
        } else {
            DesignTokens.Colors.surfaceRaised
        }
    }

    private var shortcutBadge: some View {
        Text(verbatim: "⌘\(target.shortcutIndex)")
            .font(DesignTokens.EditDesk.Typography.badgeMono)
            .foregroundStyle(DesignTokens.Colors.overlayForeground)
            .padding(.horizontal, 4)
            .frame(height: 16)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.badge)
                    .fill(DesignTokens.EditDesk.Colors.mediaChipFill)
            )
            .padding(4)
    }
}
