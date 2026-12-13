import AppKit
import CoreGraphics
import LiveWallpaperCore
import SwiftUI

/// Pure float-layer geometry and wording — kept static so tests drive it without a window.
enum FloatLayerGeometry {
    static let panelWidthShare: CGFloat = 0.85
    static let panelHeightShare: CGFloat = 0.65
    static let panelInset = DesignTokens.EditDesk.Spacing.gutter
    static let nameHeight: CGFloat = 20
    static let highlightScale: CGFloat = 1.04
    static let minimumTileSide: CGFloat = 64

    static func layout(
        window: CGSize, frames: [(id: CGDirectDisplayID, frame: CGRect)]
    ) -> (panel: CGRect, displays: [CGDirectDisplayID: CGRect]) {
        let panelSize = CGSize(width: window.width * panelWidthShare, height: window.height * panelHeightShare)
        let panel = CGRect(
            origin: CGPoint(x: (window.width - panelSize.width) / 2, y: (window.height - panelSize.height) / 2),
            size: panelSize
        )
        let box = panel.insetBy(dx: panelInset, dy: panelInset)
        guard !box.isNull, box.width > 0, box.height > nameHeight, !frames.isEmpty else { return (panel, [:]) }
        let bounds = DisplayArrangementLayout.bounds(of: frames.map(\.frame))
        let scale = DisplayArrangementLayout.scale(
            bounds: bounds, in: CGSize(width: box.width, height: box.height - nameHeight)
        )
        let originX = box.minX + (box.width - bounds.width * scale) / 2
        let originY = box.minY + (box.height - nameHeight - bounds.height * scale) / 2
        let displays = Dictionary(uniqueKeysWithValues: frames.map {
            ($0.id, DisplayArrangementLayout.tileRect(for: $0.frame, bounds: bounds, scale: scale, gap: nameHeight)
                .offsetBy(dx: originX, dy: originY))
        })
        guard displays.values.contains(where: { min($0.width, $0.height) < minimumTileSide }) else { return (panel, displays) }

        let aspect: CGFloat = 16 / 10
        let spacing = DesignTokens.EditDesk.Spacing.s12
        var columns = 1
        var fittedWidth: CGFloat = 0
        for candidate in 1 ... frames.count {
            let rows = CGFloat((frames.count + candidate - 1) / candidate)
            let byWidth = (box.width - spacing * CGFloat(candidate - 1)) / CGFloat(candidate)
            let byHeight = (box.height - rows * nameHeight - spacing * (rows - 1)) / rows * aspect
            if min(byWidth, byHeight) > fittedWidth {
                columns = candidate
                fittedWidth = min(byWidth, byHeight)
            }
        }
        let tileWidth = max(fittedWidth, minimumTileSide * aspect)
        let tile = CGSize(width: tileWidth, height: tileWidth / aspect)
        let rows = (frames.count + columns - 1) / columns
        let gridSize = CGSize(
            width: CGFloat(columns) * tile.width + CGFloat(columns - 1) * spacing,
            height: CGFloat(rows) * (tile.height + nameHeight) + CGFloat(rows - 1) * spacing
        )
        let gridOrigin = CGPoint(x: box.midX - gridSize.width / 2, y: box.midY - gridSize.height / 2)
        let grid = Dictionary(uniqueKeysWithValues: frames.enumerated().map { index, entry in
            (entry.id, CGRect(
                origin: CGPoint(
                    x: gridOrigin.x + CGFloat(index % columns) * (tile.width + spacing),
                    y: gridOrigin.y + CGFloat(index / columns) * (tile.height + nameHeight + spacing)
                ),
                size: tile
            ))
        })
        return (panel, grid)
    }

    static func thumbnailAccessibilityLabel(displayName: String) -> String {
        String(localized: "Drop target: \(displayName)", bundle: .appLanguage)
    }
}

struct DisplayFloatLayer: View {
    let targets: [ModalDisplayTarget]
    let showsShortcuts: Bool
    let highlighted: CGDirectDisplayID?
    let preview: CGImage?
    let onTargetFrame: (FloatTargetFrame) -> Void

    var body: some View {
        GeometryReader { proxy in
            let layout = FloatLayerGeometry.layout(
                window: proxy.size, frames: targets.map { ($0.id, $0.frame) }
            )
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
                            showsShortcut: showsShortcuts && target.shortcutIndex <= 9,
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
    let showsShortcut: Bool
    let preview: CGImage?
    let isHighlighted: Bool
    let onTargetFrame: (FloatTargetFrame) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        artwork
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.chip))
            .overlay(alignment: .topTrailing) {
                if showsShortcut { shortcutBadge }
            }
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.chip)
                    .strokeBorder(
                        isHighlighted ? DesignTokens.Colors.accent : DesignTokens.EditDesk.Colors.strokeShell,
                        lineWidth: isHighlighted ? 2 : 1
                    )
            }
            .scaleEffect(isHighlighted && !reduceMotion ? FloatLayerGeometry.highlightScale : 1)
            .animation(DesignTokens.Motion.feedback, value: isHighlighted)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(EditDeskCoordinateSpace.name)) } action: {
                onTargetFrame(FloatTargetFrame(id: target.id, rect: $0))
            }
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
