import LiveWallpaperCore
import SwiftUI

struct OverlayWidgetLibrary: View {
    let session: OverlayEditorSession
    @Binding var boardFull: Bool
    let close: () -> Void
    let onDrag: (OverlayAddDragPhase) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var scrolledID: OverlayAddItem.ID?
    @State private var draggedCard: String?
    @State private var hoveredCard: String?
    @State private var hoveredRow: String?

    static let gripRow: CGFloat = 20
    static let listWidth: CGFloat = 220
    static let inset = DesignTokens.Spacing.lg
    static let titleHeight: CGFloat = 24
    static let titleGap = DesignTokens.EditDesk.Spacing.s8
    static let previewGap = DesignTokens.Spacing.lg
    static let previewScale: CGFloat = 0.6
    private static let sectionGap = DesignTokens.Spacing.xl
    private static let dragThreshold: CGFloat = 6

    private var items: [OverlayAddItem] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return OverlayLayerList.addItems }
        return OverlayLayerList.addItems.filter { AddOverlayTileFace.name($0).localizedStandardContains(query) }
    }

    private var effectName: String {
        String(localized: "Effect Layer", bundle: .appLanguage)
    }

    var body: some View {
        VStack(spacing: 0) {
            OverlayLibraryGrip(height: Self.gripRow) { pulled in
                if pulled > OverlayLibraryGrip.pullDistance {
                    close()
                }
            }
            HStack(spacing: 0) {
                sidebar
                    .frame(width: Self.listWidth)
                    .overlay(alignment: .trailing) { Divider() }
                gallery
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.panel))
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Corner.panel, style: .continuous)
                .fill(DesignTokens.EditDesk.Colors.panel.opacity(DesignTokens.Opacity.dimmedIcon))
        )
        .accessibilityAction(.escape, close)
    }

    private var sidebar: some View {
        let query = search.trimmingCharacters(in: .whitespaces)
        let selected = scrolledID ?? items.first?.id
        return VStack(alignment: .leading, spacing: DesignTokens.EditDesk.Spacing.s8) {
            LibrarySearchField(text: $search, prompt: "Search overlays", maxWidth: .infinity)
            ScrollView {
                VStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(items) { item in
                        row(icon: AddOverlayTileFace.icon(item), name: AddOverlayTileFace.name(item), selected: item.id == selected) {
                            withAnimation(OverlayWorkspace.panelAnimation(reduceMotion: reduceMotion)) {
                                scrolledID = item.id
                            }
                        }
                    }
                    if query.isEmpty || effectName.localizedStandardContains(query) {
                        row(icon: "sparkles", name: effectName, selected: false) {
                            session.setEffectVisible(true)
                            close()
                        }
                    }
                }
            }
        }
        .padding(Self.inset)
    }

    private func row(icon: String, name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DesignTokens.EditDesk.Spacing.s8) {
                Image(systemName: icon)
                    .frame(width: 20)
                Text(verbatim: name)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(DesignTokens.EditDesk.Typography.body)
            .foregroundStyle(DesignTokens.EditDesk.Colors.textPrimary)
            .padding(.horizontal, DesignTokens.EditDesk.Spacing.s8)
            .frame(height: OverlayWorkspaceLayout.rowHeight)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Corner.sm, style: .continuous)
                    .fill(selected || hoveredRow == name ? DesignTokens.EditDesk.Colors.fillSelectedChip : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredRow = name
            } else if hoveredRow == name {
                hoveredRow = nil
            }
        }
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var gallery: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Self.sectionGap) {
                ForEach(items) { item in
                    section(item)
                }
            }
            .scrollTargetLayout()
            .padding(Self.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition(id: $scrolledID, anchor: .top)
    }

    private func section(_ item: OverlayAddItem) -> some View {
        VStack(alignment: .leading, spacing: Self.titleGap) {
            Text(verbatim: AddOverlayTileFace.name(item))
                .font(DesignTokens.Typography.bodyEmphasized)
                .foregroundStyle(DesignTokens.EditDesk.Colors.textPrimary)
                .frame(height: Self.titleHeight)
            HStack(alignment: .top, spacing: Self.previewGap) {
                if case let .widget(kind) = item {
                    ForEach(kind.allowedSizes, id: \.self) { size in
                        card(item, size: size)
                    }
                } else {
                    card(item, size: nil)
                }
            }
        }
    }

    private func card(_ item: OverlayAddItem, size: MonitorWidgetSize?) -> some View {
        let key = "\(item.id).\(size?.rawValue ?? "")"
        let onCanvas = OverlayLayerList.isOnCanvas(
            item, musicEnabled: session.overlay.music.enabled, clockEnabled: session.overlay.clock.enabled
        )
        return Button { add(item, size: size) } label: {
            VStack(spacing: DesignTokens.Spacing.xs) {
                OverlayLibraryPreview(item: item, size: size, onCanvas: onCanvas)
                    .cardHoverEffect(isActive: hoveredCard == key, reduceMotion: reduceMotion)
                if let size {
                    Text(WidgetSettingsPopover.sizeLabel(size))
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settledHover { inside in
            if inside {
                hoveredCard = key
            } else if hoveredCard == key {
                hoveredCard = nil
            }
        }
        .highPriorityGesture(dragGesture(item, size: size, key: key))
        .accessibilityLabel(Text(verbatim: AddOverlayTileFace.name(item)))
        .accessibilityValue(size.map { Text(WidgetSettingsPopover.sizeLabel($0)) } ?? (onCanvas ? Text("On Canvas") : Text(verbatim: "")))
    }

    private func dragGesture(_ item: OverlayAddItem, size: MonitorWidgetSize?, key: String) -> some Gesture {
        DragGesture(minimumDistance: Self.dragThreshold, coordinateSpace: .named(OverlayWorkspace.dragSpace))
            .onChanged { value in
                if draggedCard == key {
                    onDrag(.moved(value.location))
                } else {
                    draggedCard = key
                    onDrag(.began(item, size, value.location))
                }
            }
            .onEnded { value in
                draggedCard = nil
                onDrag(.ended(value.location))
            }
    }

    private func add(_ item: OverlayAddItem, size: MonitorWidgetSize?) {
        switch item {
        case let .widget(kind):
            boardFull = !session.addWidget(kind: kind, size: size)
        case .music:
            session.addSingleton(.music)
        case .clock:
            session.addSingleton(.clock)
        }
        close()
    }
}

struct OverlayLibraryPreview: View {
    let item: OverlayAddItem
    let size: MonitorWidgetSize?
    var onCanvas = false

    static func frameSize(_ item: OverlayAddItem, _ size: MonitorWidgetSize?) -> CGSize {
        let cells = if case let .widget(kind) = item, let size { kind.cellSize(for: size) } else { (columns: 2, rows: 1) }
        let side = { (count: Int) in
            CGFloat(Double(count) * MonitorBoardMetrics.tileSide + Double(count - 1) * MonitorBoardMetrics.gutter)
                * OverlayWidgetLibrary.previewScale
        }
        return CGSize(width: side(cells.columns), height: side(cells.rows))
    }

    var body: some View {
        let frame = Self.frameSize(item, size)
        Group {
            if case let .widget(kind) = item {
                MonitorWidgetNameTile(kind: kind, cellHeight: frame.height,
                                      cornerRadius: MonitorBoardGeometry.appleCornerRadius * OverlayWidgetLibrary.previewScale)
            } else {
                AddOverlayTileFace(item: item, onCanvas: onCanvas)
            }
        }
        .frame(width: frame.width, height: frame.height)
    }
}
