import LiveWallpaperCore
import SwiftUI

struct DisplaySettingsView<Actions: View>: View {
    let screen: Screen
    let width: CGFloat?
    @ViewBuilder var actions: Actions

    @Environment(ScreenManager.self) private var screenManager
    @Environment(\.featureCatalog) private var featureCatalog
    @AppStorage("Inspector.ColorExpanded", store: .appScoped()) private var isColorExpanded = false
    @State private var draft = DraftState.default

    var body: some View {
        content
            .onAppear(perform: reload)
            .onChange(of: screenManager.wallpaperSessionStateVersion, reload)
            .onChange(of: screen.configurationRevision, reload)
    }

    @ViewBuilder
    private var content: some View {
        if let width {
            VStack(spacing: DesignTokens.Spacing.sm) {
                if draft.hasPreviewSource || draft.selectedWallpaperType != .video {
                    quickControls
                        .padding(.horizontal, DesignTokens.Inspector.horizontalPadding(for: width))
                        .padding(.top, DesignTokens.Spacing.md)
                }
                inspector(width: width)
            }
        } else {
            HStack(spacing: DesignTokens.Spacing.sm) {
                viewportControl
                playbackControls
                actions
            }
            .environment(\.previewControlsAsGlassButtons, true)
        }
    }

    private var quickControls: some View {
        ViewThatFits(in: .horizontal) {
            WallpaperPreviewHUD { viewportControl } playback: { playbackControls } actions: { EmptyView() }
            VStack(spacing: DesignTokens.Spacing.xs) {
                WallpaperPreviewHUD { viewportControl } playback: { EmptyView() } actions: { EmptyView() }
                WallpaperPreviewHUD { playbackControls } playback: { EmptyView() } actions: { EmptyView() }
            }
        }
    }

    @ViewBuilder
    private var viewportControl: some View {
        if draft.selectedWallpaperType == .html {
            WebTransformControl(screen: screen, config: $draft.htmlConfig, isArmed: nil)
        } else if width == nil {
            WallpaperFitModePopover(
                selection: $draft.selectedFitMode,
                modes: DisplayDetailHost.fitModes(for: draft.selectedWallpaperType),
                onChange: writeFitMode
            )
        } else {
            WallpaperFitModePicker(
                selection: $draft.selectedFitMode,
                modes: DisplayDetailHost.fitModes(for: draft.selectedWallpaperType),
                onChange: writeFitMode
            )
        }
    }

    private func writeFitMode(_ mode: VideoFitMode) {
        DisplayDetailHost.writeFitMode(mode, type: draft.selectedWallpaperType, screen: screen, screenManager: screenManager)
    }

    private var playbackControls: some View {
        WallpaperPlaybackControls(
            screen: screen,
            draft: $draft,
            screenManager: screenManager,
            onPlaybackSpeedChange: { screenManager.updatePlaybackSpeed($0, for: screen) },
            onResetPlayback: {
                screenManager.resetPlaybackSettings(for: screen)
                reload()
            }
        )
    }

    private func inspector(width: CGFloat) -> some View {
        DetailInspectorPanel(
            screen: screen,
            draft: $draft,
            screenManager: screenManager,
            featureCatalog: featureCatalog,
            inspectorPanelWidth: width,
            isColorExpanded: $isColorExpanded,
            showsResetDisplaySettings: false,
            onResetDisplaySettings: {}
        )
    }

    private func reload() {
        let next = DraftState.from(
            config: screenManager.getConfiguration(for: screen),
            fallbackHasPreviewSource: screen.videoPlayer?.videoURL != nil
        )
        if draft != next {
            draft = next
        }
    }
}

extension DisplaySettingsView where Actions == EmptyView {
    init(screen: Screen, width: CGFloat) {
        self.init(screen: screen, width: width) { EmptyView() }
    }
}
