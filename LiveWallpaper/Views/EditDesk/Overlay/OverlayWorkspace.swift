import AppKit
import LiveWallpaperCore
import SwiftUI

/// The floating panels hang from a fixed strip above the canvas; opening them never resizes the artwork.
struct OverlayWorkspace: View {
    /// Shared by the add strip's tile drags, the canvas frame and the drag ghost.
    nonisolated static let dragSpace = "overlayWorkspace"

    let session: OverlayEditorSession
    let cover: CGImage?
    let screen: Screen
    let size: CGSize
    @Binding var layersVisible: Bool
    let recapture: () -> Void
    let swipe: (DetailSwipeStep) -> Void
    /// The side this display's canvas slides in from when another display is switched to.
    let switchEdge: HorizontalEdge
    let copyLayer: ((OverlayKind, String) -> Void)?

    @Environment(ScreenManager.self) private var screenManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var interaction: InteractionModel
    @State private var libraryOpen = false
    @State private var libraryEscape: Any?
    @State private var boardFull = false
    @State private var addDrag: OverlayAddDragController
    @AppStorage(MonitorBoardPreviewMode.defaultsKey, store: .appScoped()) private var previewMode: MonitorBoardPreviewMode = .snapshot
    @AppStorage("loomscreen.editDesk.overlaySettingsPanel", store: .appScoped()) private var settingsPanel = WallpaperOptionsPanelMode.small
    @State private var settingsEdge: HorizontalEdge = .trailing

    init(session: OverlayEditorSession, cover: CGImage?, screen: Screen, size: CGSize,
         layersVisible: Binding<Bool>,
         recapture: @escaping () -> Void,
         swipe: @escaping (DetailSwipeStep) -> Void, switchEdge: HorizontalEdge,
         dragController: OverlayAddDragController = OverlayAddDragController(),
         copyLayer: ((OverlayKind, String) -> Void)? = nil) {
        self.session = session
        self.copyLayer = copyLayer
        _addDrag = State(initialValue: dragController)
        self.cover = cover
        self.screen = screen
        self.size = size
        _layersVisible = layersVisible
        self.recapture = recapture
        self.swipe = swipe
        self.switchEdge = switchEdge
        interaction = session.interaction
    }

    private var editorHeight: CGFloat {
        max(1, size.height - AddOverlayDrawer.height)
    }

    var body: some View {
        VStack(spacing: 0) {
            editor
                .frame(height: editorHeight)
            AddOverlayDrawer(session: session, boardFull: $boardFull) { libraryOpen = true }
                .overlay(alignment: .top) { Divider() }
                .contentColumnBackground()
        }
        .pageGuideTarget(.overlayCanvas)
        .overlay(alignment: .bottom) { library }
        .coordinateSpace(name: Self.dragSpace)
        .overlay(alignment: .topLeading) { ghost }
        .agentActivityOverlay()
        .animation(Self.panelAnimation(reduceMotion: reduceMotion), value: layersVisible)
        .animation(Self.panelAnimation(reduceMotion: reduceMotion), value: libraryOpen)
        .onChange(of: libraryOpen) { _, open in
            if open {
                let isOpen = $libraryOpen
                libraryEscape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard event.keyCode == 53 else { return event }
                    MainActor.assumeIsolated { isOpen.wrappedValue = false }
                    return nil
                }
            } else {
                stopWatchingLibraryEscape()
            }
        }
        .onChange(of: previewMode) { _, _ in session.capturePreview() }
        .onChange(of: sessionKey) { addDrag.cancel() }
        .onDisappear {
            addDrag.cancel()
            stopWatchingLibraryEscape()
        }
    }

    private func stopWatchingLibraryEscape() {
        if let libraryEscape {
            NSEvent.removeMonitor(libraryEscape)
            self.libraryEscape = nil
        }
    }

    @ViewBuilder
    private var library: some View {
        if libraryOpen || addDrag.ghost != nil {
            ZStack(alignment: .bottom) {
                if libraryOpen {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { libraryOpen = false }
                }
                OverlayWidgetLibrary(session: session, boardFull: $boardFull, close: { libraryOpen = false }, onDrag: { phase in
                    if case .began = phase {
                        libraryOpen = false
                    }
                    addDrag.handle(phase, session: session)
                })
                .frame(height: max(0, size.height - OverlayWorkspaceLayout.topBarHeight - OverlayGeometry.canvasInset))
                .padding([.horizontal, .bottom], OverlayGeometry.canvasInset)
                .offset(y: libraryOpen ? 0 : size.height)
            }
            .transition(reduceMotion ? .opacity : .move(edge: .bottom))
        }
    }

    /// Shared by the strip's panels and the add drawer.
    static func panelAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? DesignTokens.Motion.reducedMotionFade : DesignTokens.Motion.disclosure
    }

    /// Reduce Motion fades in place instead of sliding down.
    static func panelTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))
    }

    static func settingsPanelEdge(object: CGRect, column: CGSize, mode: WallpaperOptionsPanelMode) -> HorizontalEdge {
        let margin = WallpaperOptionsPanelMode.margin
        let width = mode.width(available: max(0, column.width - 2 * margin))
        let panel = CGRect(x: column.width - margin - width, y: margin, width: width, height: max(0, column.height - 2 * margin))
        return panel.intersects(object) ? .leading : .trailing
    }

    /// A tile drag belongs to one session: it ends when that session is detached or another display's replaces it.
    private var sessionKey: SessionKey {
        SessionKey(session: ObjectIdentifier(session), generation: session.gestureGeneration)
    }

    private struct SessionKey: Equatable {
        /// A swap to another display's session can arrive with the generation the old one had.
        let session: ObjectIdentifier
        /// Bumped by every `detach()`, which the host calls on the old session before switching displays.
        let generation: Int
    }

    private var rows: [OverlayLayerRow] {
        OverlayLayerList.rows(placements: interaction.placements,
                              boardEnabled: session.boardEnabled,
                              clockEnabled: session.overlay.clock.enabled,
                              musicEnabled: session.overlay.music.enabled)
            .filter { row in
                // Disabled singleton layers are available in the add strip, rather than empty rows.
                // The widget group has no add-strip entry, so it always stays.
                if row.kind != .board, case let .toggle(isOn) = row.action {
                    return isOn || row.selection == session.selection
                }
                return true
            }
    }

    /// The canvas under a strip it never takes; the strip's panels open over the canvas.
    private var editor: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: OverlayWorkspaceLayout.topBarHeight)
            canvas
        }
        .overlay(alignment: .top) { topBar }
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: DesignTokens.EditDesk.Spacing.s8) {
            HStack(alignment: .top, spacing: DesignTokens.EditDesk.Spacing.s8) {
                floatingLayers(availableHeight: editorHeight)
                    .frame(minWidth: 0, maxWidth: 220)
                GlassIconButton(session.boardEnabled ? "eye" : "eye.slash", size: .extraLarge) {
                    session.setAllOverlaysVisible(!session.boardEnabled)
                }
                .help(Text(session.boardEnabled ? "Hide Overlays" : "Show Overlays"))
                .accessibilityLabel(Text(session.boardEnabled ? "Hide Overlays" : "Show Overlays"))
                .frame(height: OverlayWorkspaceLayout.panelTitleHeight)
                OverlayEffectPanel(session: session, screen: screen, availableHeight: editorHeight, copyLayer: copyLayer)
                    .frame(minWidth: 0, maxWidth: OverlayEffectPanel.width)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Picker("", selection: $previewMode) {
                ForEach(MonitorBoardPreviewMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(Text("Preview Contents"))
            .frame(height: OverlayWorkspaceLayout.panelTitleHeight)
            GlassIconButton("arrow.clockwise", size: .extraLarge, action: recapture)
                .help(Text("Recapture preview"))
                .accessibilityLabel(Text("Recapture preview"))
                .frame(height: OverlayWorkspaceLayout.panelTitleHeight)
        }
        .padding([.horizontal, .top], OverlayGeometry.canvasInset)
    }

    private var canvas: some View {
        GeometryReader { proxy in
            let box = OverlayGeometry.aspectFit(
                logicalSize: session.logicalSize,
                in: CGRect(origin: .zero, size: proxy.size).insetBy(dx: OverlayGeometry.canvasInset, dy: OverlayGeometry.canvasInset)
            )
            ZStack(alignment: .topLeading) {
                OverlayCanvas(session: session, cover: cover, size: box.size)
                    .frame(width: box.width, height: box.height)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: DetailPreviewFrameKey.self,
                                                   value: [screen.id: geometry.frame(in: .named(DetailPreviewSpace.name))])
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(screen.id)
                    .transition(.detailSwitch(from: switchEdge, reduceMotion: reduceMotion))
            }
            .animation(.detailSwitch(reduceMotion: reduceMotion), value: screen.id)
            // Off the column, not the canvas: mid-switch the arriving canvas is still sliding and the leaving one still reports.
            .onGeometryChange(for: CGRect.self) { geometry in
                let column = geometry.frame(in: .named(Self.dragSpace))
                return box.offsetBy(dx: column.minX, dy: column.minY)
            } action: { addDrag.canvasFrame = $0 }
            // Outside the per-display identity: rebuilt mid-swipe, it would count the rest of the gesture as a second step.
            .background(DetailSwipeNavigator(enabled: true, navigate: swipe))
            .overlay { settings }
            .onChange(of: session.inspectorRequest) {
                if settingsPanel == .collapsed { settingsPanel = .small }
            }
            .onChange(of: session.selection) { _, selection in
                guard let selection else { return }
                let rect = if case let .widget(id) = selection, let placement = interaction.placements.first(where: { $0.id == id }) {
                    CGRect(origin: interaction.pixelOrigin(for: placement), size: interaction.footprint(for: placement))
                } else {
                    session.rect(for: selection)
                }
                let scale = OverlayGeometry.validScale(session.renderScale)
                settingsEdge = Self.settingsPanelEdge(
                    object: CGRect(x: box.minX + rect.minX * scale, y: box.minY + rect.minY * scale,
                                   width: rect.width * scale, height: rect.height * scale),
                    column: proxy.size, mode: settingsPanel
                )
            }
        }
    }

    @ViewBuilder
    private var settings: some View {
        if let title = ObjectInspector.title(for: session.selection, placements: interaction.placements) {
            WallpaperOptionsPanel(mode: $settingsPanel, bottomLimit: nil, title: Text(verbatim: title),
                                  showLabel: Text("Show details"), hideLabel: Text("Hide details"), edge: settingsEdge) { width in
                ObjectInspector(session: session, screen: screen, screenManager: screenManager,
                                placements: interaction.placements, width: width)
            }
        }
    }

    /// Follows the pointer off the canvas; over it the canvas draws the landing instead.
    @ViewBuilder
    private var ghost: some View {
        if let ghost = addDrag.ghost {
            OverlayLibraryPreview(item: ghost.item, size: ghost.size)
                .shadow(color: DesignTokens.EditDesk.Shadow.hoverCard.color, radius: DesignTokens.EditDesk.Shadow.hoverCard.radius,
                        y: DesignTokens.EditDesk.Shadow.hoverCard.y)
                .opacity(ghost.overCanvas ? 0 : OverlayGeometry.ghostOpacity)
                .animation(.easeOut(duration: OverlayGeometry.dropDuration), value: ghost.overCanvas)
                .position(ghost.point)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func floatingLayers(availableHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            Button { layersVisible.toggle() } label: {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    Image(systemName: "square.3.layers.3d")
                    Text("Layers")
                    Text(verbatim: "\(OverlayLayerList.layerCount(rows))").foregroundStyle(.secondary)
                    Spacer(minLength: DesignTokens.Spacing.sm)
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(layersVisible ? 180 : 0))
                }
                .font(DesignTokens.EditDesk.Typography.body)
                .padding(.horizontal, DesignTokens.Spacing.md)
                .frame(height: OverlayWorkspaceLayout.panelTitleHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Layers"))
            .accessibilityValue(Text(layersVisible ? "Expanded" : "Collapsed"))
            if layersVisible {
                Divider().padding(.horizontal, DesignTokens.Spacing.md)
                LayerNavigator(session: session, rows: rows,
                               height: min(CGFloat(rows.count) * OverlayWorkspaceLayout.rowHeight,
                                           max(30, min(300, availableHeight - 76 - OverlayWorkspaceLayout.rowHeight))),
                               copyLayer: copyLayer)
                    .padding(.vertical, 6)
                    .transition(Self.panelTransition(reduceMotion: reduceMotion))
                VStack(spacing: 0) {
                    Divider().padding(.horizontal, DesignTokens.Spacing.md)
                    Button(role: .destructive) { session.removeAllObjects() } label: {
                        Label("Remove All", systemImage: "trash")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .disabled(!session.hasObjects)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .frame(height: OverlayWorkspaceLayout.rowHeight)
                }
                .transition(Self.panelTransition(reduceMotion: reduceMotion))
            }
        }
        .clipped()
        .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.lg))
    }
}

/// One add-strip drag at a time: where the ghost is, whether the pointer is over the canvas, and Escape.
@MainActor
@Observable
final class OverlayAddDragController {
    struct Ghost: Equatable {
        var item: OverlayAddItem
        var size: MonitorWidgetSize?
        var point: CGPoint
        var overCanvas: Bool
    }

    private(set) var ghost: Ghost?
    /// The canvas in `OverlayWorkspace.dragSpace`.
    @ObservationIgnored var canvasFrame = CGRect.zero
    /// Set by Escape; the rest of that gesture's events are ignored until its release.
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var escapeMonitor: Any?
    @ObservationIgnored private weak var session: OverlayEditorSession?

    func handle(_ phase: OverlayAddDragPhase, session: OverlayEditorSession) {
        switch phase {
        case let .began(item, size, point):
            finish()
            self.session = session
            cancelled = false
            ghost = Ghost(item: item, size: size, point: point, overCanvas: false)
            watchEscape()
            track(point)
        case let .moved(point):
            guard !cancelled, ghost != nil else { return }
            track(point)
        case let .ended(point):
            guard !cancelled, ghost != nil else {
                cancelled = false
                return
            }
            track(point)
            session.endAddDrag(commit: canvasFrame.contains(point))
            finish()
        }
    }

    func cancel() {
        guard ghost != nil else { return }
        session?.endAddDrag(commit: false)
        cancelled = true
        finish()
    }

    private func track(_ point: CGPoint) {
        guard let session, var ghost else { return }
        ghost.point = point
        ghost.overCanvas = canvasFrame.contains(point)
        self.ghost = ghost
        let scale = OverlayGeometry.validScale(session.renderScale)
        let boardPoint = ghost.overCanvas
            ? CGPoint(x: (point.x - canvasFrame.minX) / scale, y: (point.y - canvasFrame.minY) / scale)
            : nil
        let flags = NSEvent.modifierFlags
        session.updateAddDrag(ghost.item, size: ghost.size, boardPoint: boardPoint, bypassSnap: flags.contains(.command) || flags.contains(.option))
    }

    private func finish() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
            NSCursor.pop()
        }
        ghost = nil
    }

    /// A local monitor sees the key before the detail page's Escape shortcut, which would otherwise close the page.
    private func watchEscape() {
        NSCursor.closedHand.push()
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.ghost != nil else { return false }
                self.cancel()
                return true
            }
            return consumed ? nil : event
        }
    }
}
