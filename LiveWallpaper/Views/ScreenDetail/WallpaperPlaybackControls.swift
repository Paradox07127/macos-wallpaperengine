import LiveWallpaperCore
import SwiftUI

struct WallpaperFitModePicker: View {
    @Binding var selection: VideoFitMode
    /// Scenes offer one mode video does not, so the list cannot be baked into the control.
    var modes: [VideoFitMode] = VideoFitMode.videoModes
    let onChange: (VideoFitMode) -> Void

    var body: some View {
        GlassSegmentedPicker(
            selection: Binding(
                get: { selection },
                set: { mode in
                    guard selection != mode else { return }
                    selection = mode
                    onChange(mode)
                }
            ),
            values: modes,
            shell: .flat
        ) { mode, isSelected in
            PreviewControlLabel(
                systemImage: mode.iconName,
                title: mode.titleKey,
                isActive: isSelected
            )
            .help(Text(mode.tooltipKey))
            .accessibilityLabel(Text(mode.titleKey))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Video fit mode"))
    }
}

struct WallpaperFitModePopover: View {
    @Binding var selection: VideoFitMode
    let modes: [VideoFitMode]
    let onChange: (VideoFitMode) -> Void
    @State private var showsModes = false

    var body: some View {
        PreviewControlButton(systemImage: selection.iconName, title: selection.titleKey, isActive: true) {
            showsModes = true
        }
        .help(Text(selection.tooltipKey))
        .accessibilityLabel(Text("Video fit mode"))
        .accessibilityValue(Text(selection.titleKey))
        .appLanguagePopover(isPresented: $showsModes, arrowEdge: .bottom) {
            Picker(selection: Binding(
                get: { selection },
                set: { mode in
                    guard selection != mode else { return }
                    selection = mode
                    onChange(mode)
                }
            )) {
                ForEach(modes) { mode in
                    Label(mode.titleKey, systemImage: mode.iconName).tag(mode)
                }
            } label: {
                Text("Video fit mode")
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .padding(DesignTokens.Spacing.md)
        }
    }
}

struct WebTransformControl: View {
    let screen: Screen
    @Binding var config: HTMLConfig
    var isArmed: Binding<Bool>?
    @State private var showsControls = false

    var body: some View {
        PreviewControlButton(systemImage: "move.3d", title: "Transform", isActive: isArmed?.wrappedValue == true || config.hasActiveTransform) {
            showsControls = true
        }
        .buttonStyle(.borderless)
        .help(Text("Scale, move, and rotate the page inside the display"))
        .accessibilityLabel(Text("Transform"))
        .appLanguagePopover(isPresented: $showsControls, arrowEdge: .bottom) {
            HTMLTransformControls(screen: screen, config: $config, isDragEnabled: isArmed)
        }
    }
}

struct WallpaperPlaybackControls: View {
    let screen: Screen
    @Binding var draft: DraftState
    let screenManager: ScreenManager
    let onPlaybackSpeedChange: (Double) -> Void
    let onResetPlayback: () -> Void

    var body: some View {
        PlaybackControls(
            screen: screen,
            wallpaperType: draft.selectedWallpaperType,
            muted: $draft.videoMuted,
            videoVolume: $draft.videoVolume,
            frameRateLimit: $draft.selectedFrameRateLimit,
            syncToLockScreen: $draft.setAsLockScreen,
            sceneMouseInteractionEnabled: $draft.sceneMouseInteractionEnabled,
            sceneClickCaptureEnabled: $draft.sceneClickCaptureEnabled,
            htmlConfig: draft.selectedWallpaperType == .html ? $draft.htmlConfig : nil,
            playbackSpeed: draft.selectedWallpaperType == .video ? speedBinding : nil,
            videoColorSpace: draft.videoColorSpace,
            showsResetPlayback: screenManager.displayPlaybackDiffersFromDefaults(for: screen),
            onResetPlayback: onResetPlayback
        )
    }

    private var speedBinding: Binding<Double> {
        Binding(
            get: { draft.playbackSpeed },
            set: { newValue in
                guard abs(draft.playbackSpeed - newValue) > 0.001 else { return }
                draft.playbackSpeed = newValue
                onPlaybackSpeedChange(newValue)
            }
        )
    }
}
