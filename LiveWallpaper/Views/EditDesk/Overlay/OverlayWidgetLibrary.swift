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
    @State private var viewportHeight: CGFloat = 0
    @State private var lastSectionHeight: CGFloat = 0
    @State private var scrollFrames: [String: CGRect] = [:]
    @State private var scrolledAway: Set<String> = []

    static let gripRow: CGFloat = 20
    static let listWidth: CGFloat = 220
    static let inset = DesignTokens.Spacing.lg
    static let titleHeight: CGFloat = 24
    static let titleGap = DesignTokens.EditDesk.Spacing.s8
    static let previewGap = DesignTokens.Spacing.lg
    static let previewScale: CGFloat = 0.6
    private static let sectionGap = DesignTokens.Spacing.xl
    private static let dragThreshold: CGFloat = 6
    private static let swipeSpace = "OverlayWidgetLibrary"

    private var query: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var items: [OverlayAddItem] {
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
        .coordinateSpace(.named(Self.swipeSpace))
        .background(DetailSwipeNavigator(
            enabled: true, excluding: scrolledAway.compactMap { scrollFrames[$0] }, allowsDown: true
        ) { step in
            if step == .down {
                close()
            }
        })
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Corner.panel, style: .continuous))
        .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.panel))
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Corner.panel, style: .continuous)
                .fill(DesignTokens.EditDesk.Colors.panel.opacity(DesignTokens.Opacity.dimmedIcon))
        )
        .accessibilityAction(.escape, close)
    }

    private var sidebar: some View {
        let selected = scrolledID.flatMap { id in items.contains { $0.id == id } ? id : nil } ?? items.first?.id
        return VStack(alignment: .leading, spacing: DesignTokens.EditDesk.Spacing.s8) {
            LibrarySearchField(text: $search, prompt: "Search widgets", maxWidth: .infinity)
                .onChange(of: search) { scrolledID = nil }
            scrollArea("sidebar") {
                VStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(items) { item in
                        row(icon: AddOverlayTileFace.icon(item), name: AddOverlayTileFace.name(item), atlasLabel: item.id,
                            selected: item.id == selected) {
                            withAnimation(OverlayWorkspace.panelAnimation(reduceMotion: reduceMotion)) {
                                scrolledID = item.id
                            }
                        }
                    }
                    if query.isEmpty || effectName.localizedStandardContains(query) {
                        row(icon: "sparkles", name: effectName, atlasLabel: "effect", selected: false) {
                            session.setEffectVisible(true)
                            boardFull = false
                            close()
                        }
                    }
                }
            }
        }
        .padding(Self.inset)
    }

    private func row(icon: String, name: String, atlasLabel: String, selected: Bool, action: @escaping () -> Void) -> some View {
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
        .atlasRole("OverlayLibrarySection", label: atlasLabel)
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

    private func scrollArea(_ key: String, @ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            content()
                .onGeometryChange(for: Bool.self) { $0.frame(in: .named(key)).minY < -1 } action: { away in
                    if away {
                        scrolledAway.insert(key)
                    } else {
                        scrolledAway.remove(key)
                    }
                }
        }
        .coordinateSpace(.named(key))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.swipeSpace)) } action: { scrollFrames[key] = $0 }
    }

    private var gallery: some View {
        scrollArea("gallery") {
            VStack(alignment: .leading, spacing: 0) {
                LazyVStack(alignment: .leading, spacing: Self.sectionGap) {
                    ForEach(items) { item in
                        let isLast = item.id == items.last?.id
                        section(item)
                            .onGeometryChange(for: CGFloat?.self) { @Sendable geometry in
                                isLast ? geometry.size.height : nil
                            } action: { height in
                                if let height { lastSectionHeight = height }
                            }
                    }
                }
                .scrollTargetLayout()
                Color.clear
                    .frame(height: Self.tailSpace(viewport: viewportHeight, lastSection: lastSectionHeight))
            }
            .padding(Self.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
        .scrollPosition(id: $scrolledID, anchor: .top)
    }

    static func tailSpace(viewport: CGFloat, lastSection: CGFloat) -> CGFloat {
        max(0, viewport - lastSection)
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
                        .foregroundStyle(DesignTokens.EditDesk.Colors.textSecondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .atlasRole("OverlayLibraryPreview", label: size.map { "\(item.id)-\($0.rawValue)" } ?? item.id)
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
            boardFull = false
        case .clock:
            session.addSingleton(.clock)
            boardFull = false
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

    static func context(_ kind: MonitorWidgetKind, _ size: MonitorWidgetSize) -> MonitorWidgetContext {
        let sample = OverlayLibrarySample.board
        return MonitorWidgetContext(snapshot: sample.snapshot, history: sample.history,
                                    placement: MonitorWidgetPlacement(kind: kind, size: size),
                                    isEditing: false, reduceMotion: true, now: sample.capturedAt)
    }

    var body: some View {
        let frame = Self.frameSize(item, size)
        Group {
            switch item {
            case let .widget(kind):
                if let size, kind == .weather {
                    scaled(WeatherWidgetView(context: Self.context(kind, size), sampleReading: OverlayLibrarySample.weather), to: frame)
                } else if let size {
                    scaled(WidgetFactory.tile(context: Self.context(kind, size)), to: frame)
                } else {
                    MonitorWidgetNameTile(kind: kind, cellHeight: frame.height,
                                          cornerRadius: MonitorBoardGeometry.appleCornerRadius * OverlayWidgetLibrary.previewScale)
                }
            case .clock:
                singletonCard(scaled(ClockOverlayFace(configuration: ClockOverlayConfiguration(),
                                                      now: OverlayLibrarySample.board.capturedAt, animates: false), to: frame))
            case .music:
                #if !MAS_BUILD
                singletonCard(scaled(NowPlayingWidgetView(context: MusicOverlayContext(
                    snapshot: OverlayLibrarySample.music, size: .small, options: [:], isEditing: false, reduceMotion: true,
                    now: OverlayLibrarySample.board.capturedAt
                )), to: frame))
                #else
                EmptyView()
                #endif
            }
        }
        .frame(width: frame.width, height: frame.height)
        .allowsHitTesting(false)
    }

    private func scaled(_ content: some View, to frame: CGSize) -> some View {
        let scale = OverlayWidgetLibrary.previewScale
        return content
            .frame(width: frame.width / scale, height: frame.height / scale)
            .environment(\.monitorSuspended, true)
            .environment(\.monitorReduceMotion, true)
            .environment(\.monitorRenderScale, scale)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
    }

    private func singletonCard(_ content: some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.EditDesk.Corner.gridCard, style: .continuous)
        return content
            .background(shape.fill(DesignTokens.EditDesk.Colors.fillShell))
            .clipShape(shape)
            .overlay(shape.strokeBorder(DesignTokens.EditDesk.Colors.strokeRegular, lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if onCanvas {
                    Image(systemName: "checkmark.circle.fill")
                        .font(DesignTokens.EditDesk.Typography.footnote)
                        .foregroundStyle(DesignTokens.EditDesk.Colors.success)
                        .padding(DesignTokens.Spacing.xs)
                        .accessibilityHidden(true)
                }
            }
    }
}
