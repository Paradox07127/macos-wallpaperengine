import CoreGraphics
import LiveWallpaperCore
import SwiftUI

/// Presents the display detail over the home page and runs the shared-element handshake with the
/// stage: `flyTile` → hero shown → tile concealed; back: tile revealed → hero hidden → `returnTile`.
/// `router.detailDisplayID` is the request; `shownDisplayID` is what is on screen, flight included.
struct DisplayDetailHost: View {
    let router: EditDeskRouter
    let stage: EditDeskStageModel
    let library: SavedLibraryModel?
    /// ESC belongs to the modal while it is open; the detail takes it back afterwards.
    let modalPresented: Bool
    let refreshCover: (CGDirectDisplayID) -> Void
    let chooseFile: (Screen) -> Void
    let pasteURL: (CGDirectDisplayID) -> Void
    let dropFiles: ([URL], Screen) -> Bool
    let apply: (ApplyIntent, CGDirectDisplayID) -> Void
    /// The home page's own display commands, which record themselves for undo.
    let clearWallpaper: (Screen) -> Void
    let applyToAllDisplays: (Screen) -> Void
    /// Displays with an apply still preparing; `cancelApply` stops one.
    let applying: Set<CGDirectDisplayID>
    let cancelApply: (CGDirectDisplayID) -> Void
    /// Held while a tile is in flight either way, so the stage stays locked through the return.
    @Binding var busy: Bool
    /// The page's own toast stack, so overlay copies and wallpaper applies queue in one place.
    let toasts: EditDeskToastCenter
    var onPresentationReady: (CGDirectDisplayID) -> Void = { _ in }
    var previewFallback: (CGDirectDisplayID) -> CGImage? = { _ in nil }
    var backLabel: LocalizedStringKey = "Overview"
    var onBack: (() -> Void)?
    var coveredPresentation = false
    var onPresentationClosed: () -> Void = {}

    @Environment(ScreenManager.self) private var screenManager
    @Environment(\.featureCatalog) private var featureCatalog
    @Environment(PageGuideSession.self) private var pageGuide: PageGuideSession?
    @Environment(EditDeskUndoStack.self) private var undo: EditDeskUndoStack?
    @State private var coordinator: DetailTransitionCoordinator?
    @State private var section: DetailSection = .wallpaper
    /// The side the shown display's preview enters from, set as each switch is requested.
    @State private var switchEdge: HorizontalEdge = .trailing
    @AppStorage("loomscreen.editDesk.inspectorWidth", store: .appScoped()) private var inspectorWidth = Double(DesignTokens.Inspector.defaultWidth)
    @AppStorage("loomscreen.editDesk.inspectorVisible", store: .appScoped()) private var inspectorVisible = true
    /// The overlay inspector opens and closes with its selection, so it has its own value: sharing the one
    /// above would hide the wallpaper inspector on every display after one visit to the overlays.
    @State private var overlayInspectorVisible = false
    @AppStorage("loomscreen.editDesk.layersVisible", store: .appScoped()) private var layersVisible = true
    @State private var liveInspectorWidth: Double?
    /// The same optimistic-write draft the old inspector uses; the HUD and the panel both write it.
    @State private var draft = DraftState.default
    @State private var overlaySessions: [String: OverlayEditorSession] = [:]
    @State private var overlaySession: OverlayEditorSession?
    @State private var schemeNameDraft = ""
    @State private var showSchemeCapture = false
    @State private var showAutomation = false
    /// Any `infoOverlay` under the page, the workspace's included: Escape is its to take then.
    @State private var infoOverlayPresented = false
    @State private var overlayCopy: OverlayCopyRequest?
    @State private var pendingDestructive: PendingDestructive?
    /// Set by Manage Schemes and Choose from Library: their page opens once the tile is home, not under
    /// the return flight.
    @State private var libraryHandoff: LibraryHandoff?
    /// "Adjust on the Preview" for a web wallpaper; off again whenever another display is shown.
    @State private var webTransformArmed = false
    #if !LITE_BUILD
    @State private var showsSceneLog = false
    #endif
    @AppStorage("Inspector.ColorExpanded", store: .appScoped()) private var isColorExpanded = false

    private enum LibraryHandoff {
        case schemes
        /// The wallpaper grid, choosing for this display.
        case wallpapers(for: CGDirectDisplayID)
    }

    /// The top bar copies every kind; a layer row's menu copies its own, named as the row names it.
    private enum OverlayCopyRequest {
        case all
        case kind(OverlayKind, name: String)
    }

    var body: some View {
        observingLayout(observingRouter(content.allowsHitTesting(!modalPresented).accessibilityHidden(modalPresented)))
            .onDisappear {
                overlaySession?.detach()
                closeShownFailure()
                // The hooks capture this view, whose state owns the coordinator: left set, neither is ever freed.
                coordinator?.onShow = { _ in }
                coordinator?.onRelease = {}
                coordinator?.abandon()
            }
    }

    private func observingRouter(_ view: some View) -> some View {
        view
            .onChange(of: router.detailDisplayID, initial: true) { _, id in
                request(id)
            }
            .onChange(of: router.pendingFailureID, initial: true) { openPendingFailure() }
            .onChange(of: router.pendingDetailSection, initial: true) { openPendingSection() }
            .onChange(of: coordinator?.busy ?? false, initial: true) { _, value in
                busy = value
                if !value, let libraryHandoff {
                    openLibrary(libraryHandoff)
                }
            }
            .onChange(of: coordinator?.presentedDisplayID) { _, id in
                if let id {
                    onPresentationReady(id)
                }
            }
    }

    private func observingLayout(_ view: some View) -> some View {
        view
            .onChange(of: stage.stageSize) { coordinator?.windowDidResize() }
            .onChange(of: inspectorWidth) { coordinator?.windowDidResize() }
            .onChange(of: inspectorVisible) { coordinator?.windowDidResize() }
            .onChange(of: screenManager.screens.map(\.id)) {
                if let id = overlaySession?.identity?.displayID, !screenManager.screens.contains(where: { $0.id == id }) {
                    overlaySession?.detach()
                    overlaySession = nil
                    overlayCopy = nil
                }
            }
    }

    private var content: some View {
        ZStack {
            if let id = coordinator?.shownDisplayID, let screen = screenManager.screens.first(where: { $0.id == id }) {
                presentations(refreshes(detail(for: screen, id: id), for: screen), for: screen)
                if !modalPresented, !infoOverlayPresented, !showAutomation, pageGuide?.context == nil {
                    Button(action: requestBack) { EmptyView() }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                    shortcuts(for: screen)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(name: DetailPreviewSpace.name)
        .onPreferenceChange(DetailPreviewFrameKey.self) { frames in
            for (display, frame) in frames {
                coordinator?.heroDidLayout(display: display, frame: frame)
            }
        }
        .onPreferenceChange(InfoOverlayPresentedKey.self) { infoOverlayPresented = $0 }
    }

    private func detail(for screen: Screen, id: CGDirectDisplayID) -> some View {
        let status = heroStatus(screen)
        let preview = previewState(for: screen)
        return DisplayDetail(
            displayName: screen.name,
            tags: tags(current: id),
            hero: status,
            heroImage: cover(id),
            section: sectionBinding,
            heroVisible: coordinator?.heroVisible ?? false,
            returning: coordinator?.phase == .returning,
            actions: actions(for: screen),
            hud: { hud(for: screen).pageGuideTarget(.playback) },
            inspector: { width in inspector(for: screen, width: width) },
            overlayCanvas: { size in
                if let overlaySession {
                    OverlayWorkspace(session: overlaySession, cover: cover(id), screen: screen,
                                     size: size, layersVisible: $layersVisible,
                                     inspectorVisible: $overlayInspectorVisible,
                                     inspectorWidth: shownInspectorWidth, liveInspectorWidth: $liveInspectorWidth,
                                     recapture: { refreshCover(id); overlaySession.capturePreview() },
                                     swipe: { swipe($0) }, switchEdge: switchEdge,
                                     copyLayer: { requestOverlayCopy(.kind($0, name: $1)) })
                }
            },
            isEmpty: screenManager.getConfiguration(for: screen) == nil && screenManager.inspectedWallpaperAttempt(for: screen) == nil,
            preview: preview,
            wallpaperStatus: { wallpaperStatus(for: screen, preview: preview) },
            screen: screen, webTransform: webTransform(for: screen),
            switchEdge: switchEdge,
            inspectorVisible: sectionInspectorVisible,
            inspectorWidth: shownInspectorWidth, liveInspectorWidth: $liveInspectorWidth,
            automation: automation(for: screen)
        )
        .dropDestination(for: URL.self) { urls, _ in
            !showAutomation && !infoOverlayPresented && section == .wallpaper && dropFiles(urls, screen)
        }
    }

    private func refreshes(_ content: some View, for screen: Screen) -> some View {
        content
            .onChange(of: screenManager.inspectedWallpaperAttempt(for: screen)?.id) { reloadDraft(for: screen) }
            .onChange(of: screenManager.inspectedWallpaperAttempt(for: screen)?.configuration) { reloadDraft(for: screen) }
            .onChange(of: screenManager.wallpaperSessionStateVersion) { reloadDraft(for: screen) }
            .onChange(of: screenManager.monitorOverlay(for: screen)) { overlaySession?.refreshAppliedConfiguration() }
            .onChange(of: screen.configurationRevision) { reloadDraft(for: screen) }
    }

    private func automation(for screen: Screen) -> DetailAutomation? {
        guard showAutomation, let library else { return nil }
        return DetailAutomation(page: { presentation in
            AnyView(WallpaperAutomationSheet(
                screen: screen, library: library,
                initialConfiguration: screenManager.getConfiguration(for: screen),
                presentation: presentation
            ))
        }, dismiss: { showAutomation = false })
    }

    private func presentations(_ content: some View, for screen: Screen) -> some View {
        content
            .confirmDestructive($pendingDestructive)
            .confirmationDialog(
                "Copy overlays to other displays?",
                isPresented: overlayCopyPresented, titleVisibility: .visible, presenting: overlayCopy
            ) { request in
                Button("Copy to Other Displays") { copyOverlays(request, on: screen) }
                Button("Cancel", role: .cancel) {}
            } message: { request in
                switch request {
                case .all:
                    Text("This replaces overlays on every other connected display. Effects are skipped on displays without a wallpaper.")
                case let .kind(_, name):
                    Text(
                        "This replaces the \(name) overlay on \(screenManager.screens.count - 1) other displays. Their wallpapers are left alone.",
                        comment: "Destructive confirm message. Placeholders are the overlay's name and the number of other displays."
                    )
                }
            }
            #if !LITE_BUILD
            .infoOverlay(isPresented: $showsSceneLog) { dismiss in
                DetailSceneStatus(screen: screen, configuration: screenManager.getConfiguration(for: screen))?
                    .logSheet(onDismiss: dismiss)
            }
            #endif
    }

    private func openLibrary(_ handoff: LibraryHandoff) {
        libraryHandoff = nil
        guard coordinator?.shownDisplayID == nil else { return }
        switch handoff {
        case .schemes:
            router.select(.schemes)
        case let .wallpapers(displayID):
            router.libraryTarget = displayID
            router.select(.library)
        }
    }

    private var sectionInspectorVisible: Binding<Bool> {
        section == .overlay ? $overlayInspectorVisible : $inspectorVisible
    }

    private var shownInspectorWidth: Binding<Double> {
        Binding(
            get: { Self.inspectorWidth(stored: inspectorWidth, windowWidth: stage.stageSize.width) },
            set: { inspectorWidth = $0 }
        )
    }

    /// A width the user resized to is kept; only the untouched default gives way on a minimum-size window.
    static func inspectorWidth(stored: Double, windowWidth: CGFloat) -> Double {
        guard stored == Double(DesignTokens.Inspector.defaultWidth),
              windowWidth <= DesignTokens.Inspector.compactWindowWidth else { return stored }
        return Double(DesignTokens.Inspector.compactWidth)
    }

    // MARK: Handshake

    /// The hooks are reassigned here rather than at init so they capture the installed view.
    private func request(_ id: CGDirectDisplayID?) {
        if let id, let shown = coordinator?.shownDisplayID, id != shown {
            switchEdge = Self.switchEdge(from: shown, to: id, in: Self.displayOrder(stage.displays).map(\.id))
        }
        if id != coordinator?.shownDisplayID {
            overlaySession?.detach()
            overlayCopy = nil
            webTransformArmed = false
            showAutomation = false
            closeShownFailure()
        } else if let session = overlaySession, section == .overlay, !session.isActive {
            session.transition(to: session.identity, store: OverlayEditorScreenStore(manager: screenManager), editing: true)
        }
        let coordinator = coordinator ?? DetailTransitionCoordinator(stage: stage, usesMeasuredFrame: true) { .zero }
        if self.coordinator == nil {
            self.coordinator = coordinator
        }
        coordinator.onShow = { target in
            // Synchronous: a deferred load would paint the previous display's draft for a frame.
            if let screen = screenManager.screens.first(where: { $0.id == target }) {
                reloadDraft(for: screen)
                if cover(target) == nil {
                    refreshCover(target)
                }
                if let library, let item = libraryItem(on: target), item.metadata == nil {
                    Task { await library.probeMetadata(for: [item.id]) }
                }
                let session = overlaySessions[screen.displayFingerprint] ?? OverlayEditorSession()
                overlaySessions[screen.displayFingerprint] = session
                undo?.overlayEditor = session
                session.onObjectMoved = { [weak session, undo] identity, move in
                    guard identity.fingerprint == screen.displayFingerprint else { return }
                    undo?.recordMove(move, from: screen) { session?.flushPendingEdits() }
                }
                session.onWidgetsRemoved = { [weak session, undo] removed in
                    undo?.recordRemoval(of: removed, from: screen) { session?.flushPendingEdits() }
                }
                session.onObjectsRemoved = { [weak session, undo] objects in
                    undo?.recordRemoveAll(of: objects, from: screen) { session?.flushPendingEdits() }
                }
                overlaySession = session
                session.transition(
                    to: OverlayEditorIdentity(displayID: screen.id, fingerprint: screen.displayFingerprint),
                    store: OverlayEditorScreenStore(manager: screenManager), editing: section == .overlay
                )
                session.capturePreview()
            }
        }
        coordinator.onRelease = {
            overlaySession = nil
            // The Display page reports no hero frame, so a detail reopened on it would wait for one forever.
            if section == .display {
                section = .wallpaper
            }
            onPresentationClosed()
        }
        coordinator.request(id, covered: coveredPresentation)
    }

    private func reloadDraft(for screen: Screen) {
        overlaySession?.refreshAppliedConfiguration()
        let config = screenManager.inspectedWallpaperAttempt(for: screen)?.configuration
            ?? screenManager.getConfiguration(for: screen)
        let next = DraftState.from(config: config, fallbackHasPreviewSource: screen.videoPlayer?.videoURL != nil)
        // The equality guard is load-bearing: an identical draft would rebuild the whole panel on every settings commit.
        if draft != next {
            draft = next
        }
    }

    private func closeShownFailure() {
        guard let shown = screenManager.screens.first(where: { $0.id == coordinator?.shownDisplayID }) else { return }
        Self.closeFailure(on: shown, manager: screenManager)
    }

    private func openPendingFailure() {
        guard let failureID = router.pendingFailureID else { return }
        router.pendingFailureID = nil
        guard let screen = screenManager.screens.first(where: { $0.id == router.detailDisplayID }),
              Self.openFailure(failureID, on: screen, manager: screenManager) else { return }
        sectionBinding.wrappedValue = .wallpaper
    }

    private func openPendingSection() {
        guard let pending = router.pendingDetailSection else { return }
        router.pendingDetailSection = nil
        sectionBinding.wrappedValue = pending
    }

    private var sectionBinding: Binding<DetailSection> {
        Binding(get: { section }, set: { next in
            guard section != next else { return }
            if let session = overlaySession {
                session.transition(to: session.identity, store: OverlayEditorScreenStore(manager: screenManager), editing: next == .overlay)
                if next == .overlay {
                    session.capturePreview()
                }
            }
            section = next
        })
    }

    // MARK: HUD

    private func hud(for screen: Screen) -> some View {
        hudBar(for: screen) {
            if draft.selectedWallpaperType == .html, let source = draft.htmlSource {
                WebRenderingButton(screen: screen, source: source, config: draft.htmlConfig)
            } else {
                #if !LITE_BUILD
                if let scene = DetailSceneStatus(screen: screen, configuration: screenManager.getConfiguration(for: screen)) {
                    if let query = DetailSceneStatus.workshopSearchQuery(for: scene.origin) {
                        WorkshopSearchButton(workshopID: scene.origin.workshopID, query: query)
                    }
                    if scene.renderFailure != nil {
                        SceneDiagnosticsButton { showsSceneLog = true }
                    }
                }
                #endif
            }
            Button { screenManager.reloadWallpaperForScreen(screen) } label: {
                PreviewControlLabel(systemImage: "arrow.triangle.2.circlepath", title: "Reload")
            }
            .buttonStyle(.borderless)
            .help(Text("Reload display content"))
            .accessibilityLabel(Text("Reload display"))
            .disabled(screenManager.getConfiguration(for: screen) == nil || previewState(for: screen).showsAttempt)
        }
    }

    private func hudBar(for screen: Screen, @ViewBuilder actions: () -> some View) -> some View {
        WallpaperPreviewHUD {
            viewportControl(for: screen)
        } playback: {
            WallpaperPlaybackControls(
                screen: screen,
                draft: $draft,
                screenManager: screenManager,
                onPlaybackSpeedChange: { screenManager.updatePlaybackSpeed($0, for: screen) },
                onResetPlayback: { resetPlaybackSettings(for: screen) }
            )
        } actions: {
            actions()
        }
        // Rebuilt per display, so a popover left open cannot go on editing the next display.
        .id(screen.id)
    }

    private func webTransform(for screen: Screen) -> DetailWebTransform? {
        guard draft.selectedWallpaperType == .html else { return nil }
        return DetailWebTransform(screen: screen, config: $draft.htmlConfig, isArmed: webTransformArmed)
    }

    @ViewBuilder
    private func viewportControl(for screen: Screen) -> some View {
        if draft.selectedWallpaperType == .html {
            WebTransformControl(screen: screen, config: $draft.htmlConfig, isArmed: $webTransformArmed)
        } else {
            WallpaperFitModePicker(selection: $draft.selectedFitMode, modes: Self.fitModes(for: draft.selectedWallpaperType)) { mode in
                Self.writeFitMode(mode, type: draft.selectedWallpaperType, screen: screen, screenManager: screenManager)
            }
        }
    }

    /// A scene can be centred; video cannot, and a segment missing the mode a display is already on
    /// shows nothing selected and offers no way back to it.
    static func fitModes(for type: WallpaperType) -> [VideoFitMode] {
        usesSceneFitWriter(type) ? VideoFitMode.sceneModes : VideoFitMode.videoModes
    }

    /// Both writers persist the same `fitMode`, but `updateFitMode` only reaches `videoPlayer`: a
    /// running scene routed through it keeps its old scale until the next load.
    static func usesSceneFitWriter(_ type: WallpaperType) -> Bool {
        type == .scene
    }

    static func writeFitMode(
        _ mode: VideoFitMode, type: WallpaperType, screen: Screen, screenManager: ScreenManager
    ) {
        if usesSceneFitWriter(type) {
            screenManager.updateSceneFitMode(mode, for: screen)
        } else {
            screenManager.updateFitMode(mode, for: screen)
        }
    }

    private func resetPlaybackSettings(for screen: Screen) {
        screenManager.resetPlaybackSettings(for: screen)
        reloadDraft(for: screen)
    }

    /// What the web address prompt starts from: the running URL, or nothing for any other source.
    static func editableWebAddress(_ content: WallpaperContent?) -> String {
        guard case let .html(.url(url), _)? = content else { return "" }
        return url.absoluteString
    }

    /// The saved video or web page this display keeps but is not showing, which the old page's type
    /// picker switched back to.
    static func switchBackTypes(_ configuration: ScreenConfiguration?) -> [WallpaperType] {
        guard let configuration else { return [] }
        var types: [WallpaperType] = []
        if configuration.savedVideoBookmarkData != nil, configuration.wallpaperType != .video {
            types.append(.video)
        }
        if configuration.savedHTMLSource != nil, configuration.wallpaperType != .html {
            types.append(.html)
        }
        return types
    }

    // MARK: Failure inspection

    private func previewState(for screen: Screen) -> DetailPreviewState {
        .resolve(
            hasConfiguration: screenManager.getConfiguration(for: screen) != nil,
            attempt: screenManager.wallpaperLoads.attempt(for: screen),
            hasRuntimeError: screenManager.runtimeError(for: screen) != nil,
            applying: applying.contains(screen.id)
        )
    }

    @ViewBuilder
    private func wallpaperStatus(for screen: Screen, preview: DetailPreviewState) -> some View {
        switch preview {
        case .preparing, .prepareFailed:
            if let attempt = screenManager.inspectedWallpaperAttempt(for: screen) {
                WallpaperAttemptPreview(
                    screen: screen, attempt: attempt, onCancel: { cancelApply(screen.id) }, apply: { apply($0, screen.id) },
                    clearWallpaper: { clearWallpaper(screen) }
                )
            } else if applying.contains(screen.id) {
                WallpaperPreparingView(title: screen.name) { cancelApply(screen.id) }
            }
        case .lastAttemptFailed:
            if let failure = screenManager.wallpaperLoads.attempt(for: screen)?.failure {
                LastApplyFailureBanner(failure: failure) { screenManager.inspectWallpaperAttempt(true, for: screen) }
            }
        case .runtimeError, .empty, .hero:
            EmptyView()
        }
        if preview.showsRuntimeError, let error = screenManager.runtimeError(for: screen) {
            let type = screen.runtimeSession?.wallpaperType ?? draft.selectedWallpaperType
            RuntimeErrorBanner(
                error: error, canRePick: type == .video || type == .html,
                onRetry: { screenManager.retryRuntimeSession(for: screen) },
                onRePick: { chooseFile(screen) }
            )
        }
        // An attempt's page is laid out alone in the column, so a notice beside it would draw over it.
        if section == .wallpaper, !preview.showsAttempt, let until = draft.schedulePausedUntil {
            InlineNoticeBanner(
                tint: DesignTokens.Colors.Status.info, symbol: "pause.circle",
                title: Text(
                    "Schedule paused until \(until, format: .dateTime.hour().minute())",
                    comment: "Detail notice: this display's daily schedule is paused until the given time."
                ),
                surface: .content
            ) {
                Button { screenManager.resumeSchedule(for: screen) } label: {
                    Text("Resume", comment: "Detail top bar button that resumes this display's paused daily schedule.")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(Text("Apply this time slot's wallpaper now", comment: "Tooltip on the button that resumes a paused daily schedule."))
                .accessibilityLabel(Text("Resume Schedule", comment: "Resumes this display's paused daily schedule."))
            }
            .padding(.horizontal, DesignTokens.Spacing.md)
            .padding(.top, DesignTokens.Spacing.sm)
        }
        #if !LITE_BUILD
        if !preview.showsAttempt,
           let scene = DetailSceneStatus(screen: screen, configuration: screenManager.getConfiguration(for: screen)) {
            SceneRenderFailureBanner(state: scene.state, origin: scene.origin, surface: .content) {
                screenManager.retryRuntimeSession(for: screen)
            }
            .padding(.horizontal, DesignTokens.Spacing.md)
            .padding(.top, DesignTokens.Spacing.sm)
            EngineAssetsBanner(margins: EdgeInsets(
                top: DesignTokens.Spacing.sm, leading: DesignTokens.Spacing.md,
                bottom: 0, trailing: DesignTokens.Spacing.md
            ))
        }
        #endif
    }

    /// A failure route names the attempt it came from, so a stale ID from an older failure opens nothing.
    static func openFailure(_ failureID: UUID, on screen: Screen, manager: ScreenManager) -> Bool {
        guard manager.wallpaperLoads.attempt(for: screen)?.id == failureID else { return false }
        manager.inspectWallpaperAttempt(true, for: screen)
        return true
    }

    /// Only a failed attempt steps back; one still preparing keeps its page and its Cancel.
    static func closeFailure(on screen: Screen, manager: ScreenManager) {
        guard manager.wallpaperLoads.attempt(for: screen)?.phase == .failed else { return }
        manager.inspectWallpaperAttempt(false, for: screen)
    }

    // MARK: Inspector

    /// Same branch as the old page: while a load attempt is being inspected its own properties take
    /// the column, because the draft still describes the wallpaper that attempt is replacing.
    @ViewBuilder
    private func inspector(for screen: Screen, width: CGFloat) -> some View {
        #if !LITE_BUILD
        if let attempt = screenManager.inspectedWallpaperAttempt(for: screen) {
            AttemptSceneProperties(screen: screen, attempt: attempt)
                .id(attempt.id)
                .frame(width: width)
        } else {
            wallpaperInspector(for: screen, width: width)
        }
        #else
        wallpaperInspector(for: screen, width: width)
        #endif
    }

    private func wallpaperInspector(for screen: Screen, width: CGFloat) -> some View {
        DetailInspectorPanel(
            screen: screen,
            draft: $draft,
            screenManager: screenManager,
            featureCatalog: featureCatalog,
            inspectorPanelWidth: width,
            isColorExpanded: $isColorExpanded,
            showsResetDisplaySettings: screenManager.displaySettingsDifferFromDefaults(for: screen),
            onResetDisplaySettings: { requestResetDisplaySettings(for: screen) }
        )
    }

    private func requestResetDisplaySettings(for screen: Screen) {
        pendingDestructive = PendingDestructive(
            .resetDisplaySettings(
                displayName: screen.name,
                sceneCapable: featureCatalog.isEnabled(.scene),
                mentionsOnLock: featureCatalog.isEnabled(.lockScreenSnapshots)
            )
        ) {
            Self.resetDisplaySettings(for: screen, manager: screenManager, undo: undo, toasts: toasts)
        }
    }

    /// Recorded as one step, so undo puts back the whole configuration the reset replaced.
    static func resetDisplaySettings(
        for screen: Screen, manager: ScreenManager, undo: EditDeskUndoStack?, toasts: EditDeskToastCenter
    ) {
        let recording = undo?.begin(.resetDisplaySettings, displays: [screen])
        let content = manager.getConfiguration(for: screen)?.activeWallpaper
        manager.resetDisplaySettings(for: screen)
        recording?.announce(
            String(
                localized: "Settings reset for \(screen.name)", bundle: .appLanguage,
                comment: "Toast after a display's settings went back to the defaults in the Edit Desk; it offers Undo. Placeholder is a display name."
            ),
            showing: content, to: toasts
        )
    }

    private func requestClearWallpaper(for screen: Screen) {
        #if MAS_BUILD
        let action = DestructiveAction.clearCurrentWallpaper(displayName: screen.name, mentionsMusicOverlay: false)
        #else
        let action = DestructiveAction.clearCurrentWallpaper(displayName: screen.name)
        #endif
        pendingDestructive = PendingDestructive(action) {
            clearWallpaper(screen)
            // Clearing only bumps the session version; the draft would keep the old wallpaper's panel.
            reloadDraft(for: screen)
        }
    }

    /// Through the apply path, which records the overlay a scheme replaces, so undo puts both back.
    private func requestApplyScheme(_ scheme: ScreenScheme, to screen: Screen) {
        pendingDestructive = PendingDestructive(.applyScheme(schemeName: scheme.name, displayName: screen.name)) {
            apply(.scheme(scheme), screen.id)
        }
    }

    private func requestApplyToAll(from screen: Screen) {
        #if MAS_BUILD
        let action = DestructiveAction.applyConfigurationToAllDisplays(
            otherCount: screenManager.screens.count - 1, mentionsMusicOverlay: false
        )
        #else
        let action = DestructiveAction.applyConfigurationToAllDisplays(otherCount: screenManager.screens.count - 1)
        #endif
        pendingDestructive = PendingDestructive(action) {
            applyToAllDisplays(screen)
        }
    }

    private func switchToSaved(_ type: WallpaperType, on screen: Screen) {
        var switched = screenManager.getConfiguration(for: screen)
        let recording = undo?.begin(.applyWallpaper, displays: [screen])
        if type == .video {
            switched?.activateSavedVideoWallpaper()
            screenManager.switchToVideoWallpaper(for: screen)
        } else {
            switched?.activateSavedHTMLWallpaper()
            screenManager.switchToHTMLWallpaper(for: screen)
        }
        recording?.announce(
            ApplyOutcome.appliedText(on: screen.name, wallpapersOn: screenManager.wallpapersGloballyEnabled),
            showing: switched?.activeWallpaper, to: toasts
        )
    }

    // MARK: Content

    private func cover(_ id: CGDirectDisplayID) -> CGImage? {
        stage.displays.first { $0.id == id }?.cover ?? previewFallback(id)
    }

    private func tags(current: CGDirectDisplayID) -> [DetailDisplayTag] {
        Self.displayOrder(stage.displays).map { display in
            DetailDisplayTag(id: display.id, name: display.name, thumbnail: display.cover, isCurrent: display.id == current)
        }
    }

    // MARK: Display order and swipes

    enum SwipeTarget: Equatable {
        case home
        case display(CGDirectDisplayID)
    }

    /// Left to right as arranged in System Settings › Displays, the upper of a stacked pair first; tags, ⌘1–9 and swipes share it.
    static func displayOrder(_ displays: [StageDisplay]) -> [StageDisplay] {
        // A switched-off placeholder has no detail page to show.
        displays.filter { $0.state != .switchedOff }.sorted { lhs, rhs in
            if lhs.frame.minX != rhs.frame.minX {
                return lhs.frame.minX < rhs.frame.minX
            }
            if lhs.frame.maxY != rhs.frame.maxY {
                return lhs.frame.maxY > rhs.frame.maxY
            }
            return lhs.id < rhs.id
        }
    }

    /// `nil` past the rightmost display, or when `current` is no longer connected.
    static func swipeTarget(
        _ step: DetailSwipeStep, from current: CGDirectDisplayID, in order: [CGDirectDisplayID]
    ) -> SwipeTarget? {
        guard let index = order.firstIndex(of: current) else { return nil }
        switch step {
        case .previous:
            return index == 0 ? .home : .display(order[index - 1])
        case .next:
            return index + 1 < order.count ? .display(order[index + 1]) : nil
        }
    }

    /// A display later in `order` arrives from the trailing side.
    static func switchEdge(
        from old: CGDirectDisplayID, to new: CGDirectDisplayID, in order: [CGDirectDisplayID]
    ) -> HorizontalEdge {
        guard let from = order.firstIndex(of: old), let to = order.firstIndex(of: new) else { return .trailing }
        return to > from ? .trailing : .leading
    }

    /// Ignored while the hero is not up, so a swipe during a flight cannot start another.
    private func swipe(_ step: DetailSwipeStep) {
        guard !modalPresented, !showAutomation, !infoOverlayPresented, coordinator?.heroVisible == true, let current = router.detailDisplayID else { return }
        switch Self.swipeTarget(step, from: current, in: Self.displayOrder(stage.displays).map(\.id)) {
        case .home?:
            requestBack()
        case let .display(id)?:
            router.showDetail(id)
        case nil:
            break
        }
    }

    private func heroStatus(_ screen: Screen) -> DetailHeroStatus {
        let configuration = screenManager.getConfiguration(for: screen)
        let item = libraryItem(on: screen.id)
        return DetailHeroStatus(
            title: item?.title ?? screen.name,
            kindLine: Self.kindLine(configuration?.activeWallpaper),
            intendsToPlay: screen.playbackController?.userIntendsToPlay,
            pauseReason: SuspendReasonText.localized(for: screenManager.suspendReasonsByScreen[screen.id] ?? []),
            canNavigatePlaylist: featureCatalog.isEnabled(.playlists) && configuration?.canNavigatePlaylist == true,
            facts: facts(for: screen, configuration: configuration, item: item)
        )
    }

    private func libraryItem(on displayID: CGDirectDisplayID) -> LibraryItem? {
        library?.items.first { $0.onDisplays.contains(displayID) }
    }

    private func facts(for screen: Screen, configuration: ScreenConfiguration?, item: LibraryItem?) -> [DetailFact] {
        switch configuration?.activeWallpaper {
        case .video:
            var fileSize: Int64?
            if case let .video(video)? = item?.metadata {
                fileSize = video.fileSize
            }
            return DetailFacts.video(format: screen.videoPlayer?.formatInfo, fileSize: fileSize)
        case .html:
            guard let source = draft.htmlSource else { return [] }
            return DetailFacts.web(
                source: source, config: draft.htmlConfig,
                trust: HTMLTrust.evaluate(source: source, trustedOrigins: TrustedHostStore.shared.originSet),
                sharedWith: screenManager.htmlCoordinator.screensRunningSameSource(as: source, excluding: screen.id).count
            )
        case .scene:
            #if !LITE_BUILD
            if let scene = DetailSceneStatus(screen: screen, configuration: configuration) {
                return DetailFacts.scene(origin: scene.origin, descriptor: scene.descriptor)
            }
            #endif
            return []
        case nil:
            return []
        }
    }

    /// Also the stage's on-screen type line, so both pages name a wallpaper's kind the same way.
    static func kindLine(_ content: WallpaperContent?) -> String {
        switch content {
        case .video: String(localized: "Video", bundle: .appLanguage)
        case .html: String(localized: "Web", bundle: .appLanguage)
        case .scene: String(localized: "Scene", bundle: .appLanguage)
        case nil: ""
        }
    }

    // MARK: Actions

    private func requestBack() {
        if let onBack {
            onBack()
        } else {
            router.closeDetail()
        }
    }

    private func actions(for screen: Screen) -> DetailActions {
        let switchBack = Self.switchBackTypes(screenManager.getConfiguration(for: screen))
        return DetailActions(
            back: requestBack,
            selectDisplay: { router.showDetail($0) },
            saveAsScheme: { showSchemeCapture = true },
            applyToAll: { requestApplyToAll(from: screen) },
            clearWallpaper: { requestClearWallpaper(for: screen) },
            playback: { action in
                switch action {
                case .toggle:
                    togglePlayback(on: screen)
                case .next:
                    screenManager.advancePlaylist(for: screen)
                case .previous:
                    screenManager.regressPlaylist(for: screen)
                }
            },
            recapture: { refreshCover(screen.id) },
            copyOverlays: { requestOverlayCopy(.all) },
            snapEnabled: Binding(get: { overlaySession?.snapEnabled ?? true }, set: { overlaySession?.snapEnabled = $0 }),
            openAutomation: featureCatalog.isEnabled(.playlists) ? { showAutomation = true } : nil,
            schemeCapturePresented: $showSchemeCapture,
            schemeNameDraft: $schemeNameDraft,
            applyScheme: { requestApplyScheme($0, to: screen) },
            manageSchemes: {
                libraryHandoff = .schemes
                router.closeDetail()
            },
            bookmark: bookmarkTarget(for: screen),
            chooseFromLibrary: library?.items.isEmpty == false ? {
                libraryHandoff = .wallpapers(for: screen.id)
                router.closeDetail()
            } : nil,
            importFile: { chooseFile(screen) },
            enterWebAddress: { pasteURL(screen.id) },
            switchBackToVideo: switchBack.contains(.video) ? { switchToSaved(.video, on: screen) } : nil,
            switchBackToWebPage: switchBack.contains(.html) ? { switchToSaved(.html, on: screen) } : nil,
            applyWebSource: { apply(.html($0), screen.id) },
            swipe: { swipe($0) },
            reportDisplayFailure: { toasts.post($0, style: .failure, screenID: screen.id) },
            backLabel: backLabel
        )
    }

    private func bookmarkTarget(for screen: Screen) -> DetailBookmarkTarget? {
        guard let configuration = screenManager.getConfiguration(for: screen) else { return nil }
        let source = DetailBookmark.sourceDisplayName(for: configuration.activeWallpaper) {
            screenManager.bookmarkDisplayName(for: $0)
        }
        return DetailBookmark.target(
            for: configuration, itemID: library?.itemID(showing: configuration), sourceDisplayName: source,
            store: .shared, marks: .shared, undo: undo
        ) { screenManager.captureCover(forBookmark: $0, from: screen) }
    }

    private func togglePlayback(on screen: Screen) {
        Self.togglePlayback(on: screen, manager: screenManager)
    }

    /// Flips what the user asked for, which the button shows: under a policy pause the intent to play
    /// stays set while nothing plays, and the button reads Pause, so it must pause rather than play.
    static func togglePlayback(on screen: Screen, manager: ScreenManager) {
        manager.togglePlayback(for: screen)
    }

    /// ⌘n picks the n-th display in the top bar's order.
    private func shortcuts(for screen: Screen) -> some View {
        ZStack {
            Button { pressSpace(on: screen) } label: { EmptyView() }
                .keyboardShortcut(.space, modifiers: [])
            ForEach(Array(Self.displayOrder(stage.displays).prefix(9).enumerated()), id: \.element.id) { index, display in
                Button {
                    // A sheet holds the key window; switching under it would hand it another display.
                    guard NSApp.keyWindow === NSApp.mainWindow else { return }
                    router.showDetail(display.id)
                } label: { EmptyView() }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    /// A key equivalent can be offered the key before the focused field, which then gets its Space back;
    /// while a sheet holds the key window the desktop does not toggle either.
    private func pressSpace(on screen: Screen) {
        guard let key = NSApp.keyWindow else { return }
        if let field = key.firstResponder as? NSText {
            if let event = NSApp.currentEvent, event.type == .keyDown {
                field.keyDown(with: event)
            }
        } else if key === NSApp.mainWindow {
            togglePlayback(on: screen)
        }
    }

    private var overlayCopyPresented: Binding<Bool> {
        Binding(get: { overlayCopy != nil }, set: { presented in
            if !presented {
                overlayCopy = nil
            }
        })
    }

    private func requestOverlayCopy(_ request: OverlayCopyRequest) {
        if let session = overlaySession {
            session.transition(to: session.identity, store: OverlayEditorScreenStore(manager: screenManager), editing: true)
        }
        overlayCopy = request
    }

    private func copyOverlays(_ request: OverlayCopyRequest, on screen: Screen) {
        let kinds: [OverlayKind] = switch request {
        case .all: OverlayKind.allCases
        case let .kind(kind, _): [kind]
        }
        guard let result = overlaySession?.copyToOtherDisplays(kinds) else { return }
        toasts.post(
            String(format: String(localized: "Copied to %lld / %lld displays", bundle: .appLanguage),
                   Int64(result.copied), Int64(result.total)),
            style: result.copied == result.total ? .success : .info
        )
        reloadDraft(for: screen)
    }
}

private struct WebRenderingButton: View {
    let screen: Screen
    let source: HTMLSource
    let config: HTMLConfig
    @State private var isPresented = false

    var body: some View {
        Button { isPresented = true } label: {
            PreviewControlLabel(systemImage: "ruler", title: "Web Rendering")
        }
        .buttonStyle(.borderless)
        .help(Text("Web Rendering"))
        .accessibilityLabel(Text("Web Rendering"))
        .appLanguagePopover(isPresented: $isPresented, arrowEdge: .bottom) {
            HTMLRenderingDiagnosticsGrid(diagnostics: HTMLRenderingDiagnostics(screen: screen, source: source, config: config))
                .accessibilityElement(children: .combine)
                // Two 172pt grid columns and their 12pt gap, plus the chrome's 16pt padding on each side.
                .settingsPopoverChrome(width: 388)
        }
    }
}

#if !LITE_BUILD
private struct WorkshopSearchButton: View {
    let workshopID: String
    let query: String

    var body: some View {
        Button {
            WorkshopDeepLink.requestSearch(query)
            NotificationCenter.default.post(name: .openWorkshopPane, object: nil)
        } label: {
            PreviewControlLabel(systemImage: "cube.transparent.fill", title: "Workshop")
        }
        .buttonStyle(.borderless)
        .help(Text("Find this item in the Workshop"))
        .accessibilityLabel(Text(
            "Workshop ID \(workshopID). Find in Workshop.",
            comment: "A11y label for the Workshop button on the scene preview bar. The placeholder is the numeric Workshop ID."
        ))
    }
}
#endif
