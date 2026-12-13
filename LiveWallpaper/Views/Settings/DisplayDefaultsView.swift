import AppKit
import LiveWallpaperCore
import SwiftUI

private enum DisplayDefaultsKind {
    case video
    case html
    case scene
}

struct DisplayDefaultsView: View {
    @Environment(\.featureCatalog) private var featureCatalog
    @Environment(ScreenManager.self) private var screenManager
    @State private var displayFrameRate = NSScreen.main?.configuredFramesPerSecond ?? 60
    @State private var displayDefaults = SettingsManager.shared.loadDisplayDefaults()
    @State private var renamingScreen: Screen?
    @Binding private var pendingSearchAnchor: SettingsSearchAnchor?

    init(pendingSearchAnchor: Binding<SettingsSearchAnchor?> = .constant(nil)) {
        _pendingSearchAnchor = pendingSearchAnchor
    }

    var body: some View {
        Form {
            arrangementSection
            if featureCatalog.capabilities.canRender(.video) {
                videoSection
            }
            if featureCatalog.capabilities.canRender(.html) {
                webSection
            }
            if featureCatalog.capabilities.canRender(.scene) {
                sceneSection
            }
        }
        .settingsFormChrome()
        .settingsSearchAnchorScroller(page: .displayDefaults, pendingSearchAnchor: $pendingSearchAnchor)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displayFrameRate = NSScreen.main?.configuredFramesPerSecond ?? 60
        }
    }

    @ViewBuilder
    private var arrangementSection: some View {
        if !screenManager.screens.isEmpty {
            Section {
                // The button takes its own row: side-by-side displays fill the map's width, so a floating one would cover a tile.
                VStack(alignment: .trailing, spacing: DesignTokens.Spacing.xs) {
                    renameDisplayControl
                    DisplayArrangementMap(
                        items: screenManager.screens.map {
                            DisplayArrangementItem(id: $0.id, frame: $0.frame)
                        },
                        height: 150
                    ) { item, size in
                        if let screen = screenManager.screens.first(where: { $0.id == item.id }) {
                            arrangementTile(screen, size: size)
                        }
                    }
                }
                .padding(.vertical, DesignTokens.Spacing.xs)
            } header: {
                HStack {
                    SettingsSearchSectionHeader("Displays", anchor: .displayDefaultsArrangement)
                        .fixedSize()
                    DisplayPageLinks(screens: screenManager.screens, section: .wallpaper)
                }
            } footer: {
                Text("The defaults below apply when a display gets its first wallpaper. A display that already has one keeps its own settings; when they differ from these defaults, its playback controls show Reset playback (↺).")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var renameDisplayControl: some View {
        Group {
            if screenManager.screens.count == 1, let screen = screenManager.screens.first {
                Button("Rename Display") { renamingScreen = screen }
                    .buttonStyle(.bordered)
            } else {
                Menu("Rename Display") {
                    let screens = screenManager.screens
                    ForEach(Array(zip(screens, DisplayPageLinks.distinctNames(screens.map(\.name)))), id: \.0.id) { screen, name in
                        Button { renamingScreen = screen } label: { Text(verbatim: name) }
                    }
                }
            }
        }
        .controlSize(.small)
        .fixedSize()
        .screenRenameAlert(renaming: $renamingScreen)
    }

    private func arrangementTile(_ screen: Screen, size: CGSize) -> some View {
        let pixels = screen.pixelSize
        let label = if let pixels {
            Text("\(screen.name), \(Int(pixels.width)) by \(Int(pixels.height)) pixels", comment: "Arrangement map tile VoiceOver label: display name, then width and height in pixels.")
        } else {
            Text(verbatim: screen.name)
        }
        return RoundedRectangle(cornerRadius: DesignTokens.Corner.sm, style: .continuous)
            .fill(DesignTokens.Colors.surfaceRaised.opacity(0.72))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.Corner.sm, style: .continuous)
                    .stroke(DesignTokens.Colors.separator.opacity(0.55), lineWidth: DesignTokens.Card.strokeWidth)
            }
            .overlay {
                VStack(spacing: 2) {
                    Text(verbatim: screen.name)
                        .font(DesignTokens.Typography.caption)
                        .marqueeOnHover(truncationMode: .tail)
                    // Only the taller tiles have room for a second line.
                    if size.height >= 46, let pixels {
                        Text(verbatim: "\(Int(pixels.width))×\(Int(pixels.height))")
                            .font(DesignTokens.Typography.metric)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.xs)
            }
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.Corner.sm, style: .continuous))
            .screenRenameMenu(for: screen)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
    }

    private var videoSection: some View {
        Section {
            audioRows(for: .video)
            frameRateRow(for: .video)
            scalingRow(for: .video, modes: VideoFitMode.videoModes)
            colorSpaceRow
        } header: {
            SettingsSearchSectionHeader("Video", anchor: .displayDefaultsVideo)
        }
    }

    private var webSection: some View {
        Section {
            audioRows(for: .html)
            frameRateRow(for: .html)
            interactionRow(for: .html)
        } header: {
            SettingsSearchSectionHeader("Web", anchor: .displayDefaultsWeb)
        }
    }

    private var sceneSection: some View {
        Section {
            audioRows(for: .scene)
            frameRateRow(for: .scene)
            scalingRow(for: .scene, modes: VideoFitMode.sceneModes)
            sceneInteractionRows
        } header: {
            SettingsSearchSectionHeader("Scene", anchor: .displayDefaultsScene)
        }
    }

    @ViewBuilder
    private func audioRows(for kind: DisplayDefaultsKind) -> some View {
        SettingRow(
            icon: "speaker.slash",
            iconColor: .blue,
            title: kind == .html ? "Mute audio" : "Mute"
        ) {
            Toggle("", isOn: playbackBinding(\.muted, for: kind))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(Text(kind == .html ? "Mute audio by default" : "Mute by default"))
        }

        SettingRow(
            icon: "speaker.wave.2",
            iconColor: .blue,
            title: "Volume"
        ) {
            CoalescedSlider(
                value: playback(for: kind).videoVolume,
                in: 0 ... 1,
                owner: kind,
                sizing: .fixed(DesignTokens.Settings.sliderWidth),
                accessibilityLabel: Text("Default volume"),
                accessibilityValue: { Text("\(Int(($0 * 100).rounded())) percent") },
                write: { playbackBinding(\.videoVolume, for: kind).wrappedValue = $0 },
                readout: { live in
                    Text(verbatim: "\(Int((live * 100).rounded()))%")
                        .font(DesignTokens.Typography.metric)
                        .foregroundStyle(.secondary)
                        .frame(width: DesignTokens.Inspector.sliderValueWidth, alignment: .trailing)
                }
            )
        }
    }

    private func frameRateRow(for kind: DisplayDefaultsKind) -> some View {
        SettingRow(
            icon: "gauge.with.dots.needle.bottom.50percent",
            iconColor: .teal,
            title: "Frame Rate",
            info: kind == .video
                ? "Never faster than the video's own frame rate"
                : "Max follows the display's refresh rate"
        ) {
            FrameRateControl(
                value: playbackBinding(\.frameRateLimit, for: kind),
                displayFramesPerSecond: displayFrameRate,
                layout: .presets,
                accessibilityLabel: Text("Default frame rate")
            )
            .id(kind)
        }
    }

    private func scalingRow(for kind: DisplayDefaultsKind, modes: [VideoFitMode]) -> some View {
        SettingRow(
            icon: "aspectratio",
            iconColor: .purple,
            title: "Scaling"
        ) {
            Picker("", selection: playbackBinding(\.fitMode, for: kind)) {
                ForEach(modes) { mode in
                    Text(mode.titleKey).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(Text("Default scaling"))
        }
    }

    private var colorSpaceRow: some View {
        SettingRow(
            icon: "circle.lefthalf.filled",
            iconColor: .pink,
            title: "Color Space"
        ) {
            Picker("", selection: playbackBinding(\.videoColorSpace, for: .video)) {
                ForEach(VideoColorSpace.allCases) { colorSpace in
                    Text(LocalizedStringKey(colorSpace.titleKey)).tag(colorSpace)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(Text("Default color space"))
        }
    }

    @ViewBuilder
    private var sceneInteractionRows: some View {
        SettingRow(
            icon: "cursorarrow.rays",
            iconColor: .cyan,
            title: "Follow Cursor",
            info: "Responds to pointer movement without capturing clicks."
        ) {
            Toggle("", isOn: playbackBinding(\.sceneMouseInteractionEnabled, for: .scene))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(Text("Follow cursor by default"))
        }

        interactionRow(for: .scene)
    }

    private func interactionRow(for kind: DisplayDefaultsKind) -> some View {
        SettingRow(
            icon: "cursorarrow.click.2",
            iconColor: .orange,
            title: "Interaction",
            info: "Receives pointer movement and clicks."
        ) {
            Toggle("", isOn: playbackBinding(\.interactiveInputEnabled, for: kind))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(Text("Interaction by default"))
        }
    }

    private func playbackBinding<Value>(
        _ keyPath: WritableKeyPath<DisplayPlaybackDefaults, Value>,
        for kind: DisplayDefaultsKind
    ) -> Binding<Value> {
        Binding(
            get: { playback(for: kind)[keyPath: keyPath] },
            set: { newValue in
                var next = playback(for: kind)
                next[keyPath: keyPath] = newValue
                setPlayback(next, for: kind)
            }
        )
    }

    private func playback(for kind: DisplayDefaultsKind) -> DisplayPlaybackDefaults {
        switch kind {
        case .video:
            displayDefaults.video
        case .html:
            displayDefaults.html
        case .scene:
            displayDefaults.scene
        }
    }

    private func setPlayback(_ playback: DisplayPlaybackDefaults, for kind: DisplayDefaultsKind) {
        switch kind {
        case .video:
            displayDefaults.video = playback
        case .html:
            displayDefaults.html = playback
        case .scene:
            displayDefaults.scene = playback
        }
        SettingsManager.shared.saveDisplayDefaults(displayDefaults)
    }
}
