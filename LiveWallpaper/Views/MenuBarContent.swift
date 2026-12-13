import AppKit
import LiveWallpaperCore
import os
import SwiftUI

extension WallpaperType {
    var localizedTitle: String {
        switch self {
        case .video: String(localized: "Video", bundle: .appLanguage)
        case .html: String(localized: "Web", bundle: .appLanguage)
        case .scene: String(localized: "Scene", bundle: .appLanguage)
        }
    }
}

struct MenuBarContent: View {
    private static let signposter = OSSignposter(
        subsystem: Bundle.main.bundleIdentifier ?? "com.loomscreen.pro",
        category: "MenuBar"
    )

    let openSettings: () -> Void
    let openSettingsForScreen: (CGDirectDisplayID) -> Void
    /// The panorama with nothing selected — `openSettings` lands on General instead.
    let openHome: () -> Void
    /// `nil` targets whichever display the settings window lands on; a display ID
    /// aims the prompt at that display's row.
    let openSettingsAndAddWallpaper: (CGDirectDisplayID?) -> Void
    let quit: () -> Void

    @Environment(ScreenManager.self) private var screenManager
    @Environment(\.featureCatalog) private var featureCatalog
    @Environment(\.dismiss) private var dismiss

    @State private var ownsSystemMonitorLease = false
    #if !MAS_BUILD
    @State private var updater = SparkleUpdaterController.shared
    #endif
    @State private var trustStore = TrustedHostStore.shared

    private var monitor: SystemMonitor { .shared }

    private var isWallpaperEnabled: Bool {
        screenManager.wallpapersGloballyEnabled
    }

    private var isWallpaperSwitchDisabled: Bool {
        screenManager.wallpaperOverviewStatus == .notConfigured
    }

    var body: some View {
        let id = Self.signposter.makeSignpostID()
        let interval = Self.signposter.beginInterval("MenuBarBody", id: id)
        defer { Self.signposter.endInterval("MenuBarBody", interval) }
        return content
    }

    private var content: some View {
        AdaptiveGlassContainer(spacing: MenuBarMetrics.componentSpacing) {
            VStack(alignment: .leading, spacing: MenuBarMetrics.componentSpacing) {
                header
                sectionDivider
                displays
                sectionDivider
                footer
            }
            .padding(MenuBarMetrics.outerPadding)
            .frame(width: MenuBarMetrics.popoverWidth)
        }
        .modifier(MenuBarOuterShell())
        .onAppear(perform: acquireSystemMonitorLeaseIfNeeded)
        .onDisappear(perform: releaseSystemMonitorLeaseIfNeeded)
    }

    private func acquireSystemMonitorLeaseIfNeeded() {
        guard !ownsSystemMonitorLease else { return }
        ownsSystemMonitorLease = true
        monitor.startMonitoring()
    }

    private func releaseSystemMonitorLeaseIfNeeded() {
        guard ownsSystemMonitorLease else { return }
        ownsSystemMonitorLease = false
        monitor.stopMonitoring()
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(verbatim: BundleIdentity.productDisplayName)
                    .font(DesignTokens.Typography.pageTitle)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                #if !MAS_BUILD
                updateButton
                #endif

                Toggle("", isOn: Binding(
                    get: { isWallpaperEnabled },
                    set: { enabled in
                        guard enabled != isWallpaperEnabled else { return }
                        screenManager.setWallpapersEnabled(enabled)
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .disabled(isWallpaperSwitchDisabled)
                .accessibilityElement(children: .ignore)
                .help(Text("Enable wallpapers. The app keeps running when disabled."))
                .accessibilityLabel(Text("Enable wallpapers"))
                .accessibilityValue(isWallpaperEnabled ? Text("On") : Text("Off"))
                .accessibilityAddTraits(.isButton)
            }

            usageStrip
        }
        .frame(maxWidth: .infinity)
    }

    #if !MAS_BUILD
    @ViewBuilder
    private var updateButton: some View {
        if updater.availableVersion != nil {
            Button {
                updater.checkForUpdates()
                dismiss()
            } label: {
                Label("Update", systemImage: "arrow.down.circle.fill")
                    .font(DesignTokens.Typography.captionEmphasized)
            }
            .adaptiveGlassButton(.regular, size: .small)
            .fixedSize()
            .tint(DesignTokens.Colors.Status.info)
            .help(Text("New version available"))
            .accessibilityLabel(Text("Update available"))
        }
    }
    #endif

    private var displays: some View {
        VStack(spacing: MenuBarMetrics.componentSpacing) {
            if screenManager.screens.isEmpty {
                Text("No displays detected")
                    .font(DesignTokens.Typography.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .center)
            } else {
                let screens = screenManager.screens
                ForEach(screens, id: \.id) { screen in
                    let summary = screenManager.wallpaperSummary(for: screen)
                    let attempt = screenManager.wallpaperLoads.attempt(for: screen)
                    let visualState = attempt.map { $0.phase == .failed ? DisplayVisualState.error : .loading }
                        ?? displayVisualState(for: summary.activity)
                    let spanned = isSpanned(screen)

                    MenuBarDisplayRow(
                        title: screen.name,
                        subtitle: displaySubtitleAttributed(for: screen, summary: summary),
                        subtitleAccessibilityText: displaySubtitleText(for: screen, summary: summary),
                        iconName: spanned ? "display.2" : WallpaperType.displaySymbolName(for: summary.wallpaperType),
                        isSpanned: spanned,
                        visualState: visualState,
                        intendsToPlay: screen.playbackController?.userIntendsToPlay == true,
                        supportsPlayback: summary.supportsPlaybackControl,
                        stepActions: Self.stepActions(
                            for: screen, in: screenManager, playlistsEnabled: featureCatalog.isEnabled(.playlists)
                        ),
                        screenID: screen.id,
                        audio: audioVolumeBinding(for: screen),
                        overlaysEnabled: OverlayEditorSession.overlaysVisible(
                            screenManager.monitorOverlay(for: screen),
                            effect: screenManager.weatherOverlay(for: screen).particleEffect
                        ),
                        addAction: summary.wallpaperType == nil
                            ? { invokeAddWallpaper(screen.id) }
                            : nil,
                        openAction: { invokeOpenScreenSettings(screen.id) },
                        overlaysAction: { Self.toggleOverlays(on: screen, in: screenManager) },
                        playbackAction: { screenManager.togglePlayback(for: screen) }
                    )
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var usageStrip: some View {
        let cpuPercent = monitor.systemCpuUsage
        let gpuPercent = monitor.gpuUsage
        let ramPercent = monitor.systemMemoryUsage * 100
        let thermalState = monitor.thermalState

        let items: [(label: String, icon: String, value: String, tint: Color)] = [
            ("CPU", "cpu", FormatUtils.formatPercent(cpuPercent.rounded()), usageColor(for: cpuPercent)),
            ("GPU", "square.3.layers.3d", gpuPercent.map { FormatUtils.formatPercent($0.rounded()) } ?? "-",
             gpuPercent.map { usageColor(for: $0) } ?? DesignTokens.Colors.textTertiary),
            (String(localized: "Memory", bundle: .appLanguage), "memorychip", FormatUtils.formatPercent(ramPercent.rounded()), usageColor(for: ramPercent)),
            ("THERM", "thermometer", thermalShortLabel(for: thermalState), thermalColor(for: thermalState)),
        ]

        return performanceStrip(items)
    }

    fileprivate func performanceStrip(_ items: [(label: String, icon: String, value: String, tint: Color)]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    performanceItem(tint: item.tint, systemImage: item.icon, label: item.label, value: item.value, showsLabel: index != 3)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            Grid(horizontalSpacing: DesignTokens.Spacing.md, verticalSpacing: DesignTokens.Spacing.xs) {
                ForEach(0 ..< 2) { row in
                    GridRow {
                        ForEach(0 ..< 2) { column in
                            let index = row * 2 + column
                            let item = items[index]
                            performanceItem(tint: item.tint, systemImage: item.icon, label: item.label, value: item.value, showsLabel: index != 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Thermal pressure has no percentage; its word stays readable at compact widths.
    private func thermalShortLabel(for state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return String(localized: "Normal", bundle: .appLanguage)
        case .fair: return String(localized: "Warm", bundle: .appLanguage)
        case .serious: return String(localized: "Hot", bundle: .appLanguage)
        case .critical: return String(localized: "Crit", bundle: .appLanguage)
        @unknown default: return "—"
        }
    }

    private func thermalColor(for state: ProcessInfo.ThermalState) -> Color {
        switch state {
        case .nominal: return DesignTokens.Colors.Status.active
        case .fair: return DesignTokens.Colors.Status.caution
        case .serious: return DesignTokens.Colors.Status.warning
        case .critical: return DesignTokens.Colors.Status.danger
        @unknown default: return DesignTokens.Colors.textTertiary
        }
    }

    /// Activity Monitor–style thresholds (50 / 80).
    private func usageColor(for percent: Double) -> Color {
        if percent >= 80 {
            return DesignTokens.Colors.Status.danger
        }
        if percent >= 50 {
            return DesignTokens.Colors.Status.warning
        }
        return DesignTokens.Colors.Status.active
    }

    private func performanceItem(tint: Color, systemImage: String, label: String, value: String, showsLabel: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(DesignTokens.Typography.callout)
                .foregroundStyle(tint)
                .accessibilityHidden(true)

            if showsLabel {
                Text(verbatim: label)
                    .font(DesignTokens.Typography.captionEmphasized)
                    .foregroundStyle(.secondary)
            }

            Text(verbatim: value)
                .font(DesignTokens.Typography.metricEmphasized)
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .help(Text("\(label) \(value)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(label) \(value)"))
    }

    private var footer: some View {
        HStack(spacing: MenuBarMetrics.controlSpacing) {
            Button(action: invokeManageWindow) {
                HStack(spacing: 7) {
                    Image(systemName: "slider.horizontal.3")
                        .font(DesignTokens.Typography.bodyEmphasized)
                    Text("Manage")
                        .font(DesignTokens.Typography.bodyEmphasized)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .adaptiveGlassButton(.prominent)
            .controlSize(.large)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(Text("Manage wallpapers"))

            GlassIconButton("gearshape", action: invokeOpenSettings)
                .help(Text("Open General Settings"))
                .accessibilityLabel(Text("Open General Settings"))

            GlassIconButton("arrow.clockwise") { screenManager.reloadAllScreens() }
                .disabled(isWallpaperSwitchDisabled)
                .help(Text("Reload all wallpapers"))
                .accessibilityLabel(Text("Reload all wallpapers"))

            GlassIconButton("power", tint: DesignTokens.Colors.Status.danger, action: quit)
                .help(Text("Quit \(BundleIdentity.productDisplayName)"))
                .accessibilityLabel(Text("Quit \(BundleIdentity.productDisplayName)"))
        }
        .frame(maxWidth: .infinity)
    }

    private func displaySubtitleAttributed(
        for screen: Screen,
        summary: WallpaperSessionSummary
    ) -> AttributedString {
        let source = displaySource(for: screen, summary: summary)

        guard let typeText = summary.wallpaperType?.localizedTitle else {
            return AttributedString(source.isEmpty
                ? String(localized: "Not configured", bundle: .appLanguage)
                : source)
        }

        var attributed = AttributedString(typeText)
        attributed.font = DesignTokens.EditDesk.Typography.floatName
        attributed.foregroundColor = Color.primary

        if !source.isEmpty {
            var separator = AttributedString(" · ")
            separator.foregroundColor = Color.secondary.opacity(0.65)
            attributed.append(separator)

            var sourceText = AttributedString(source)
            sourceText.font = DesignTokens.EditDesk.Typography.footnote
            sourceText.foregroundColor = DesignTokens.Colors.textPrimary
            attributed.append(sourceText)
        }

        return attributed
    }

    private func displaySubtitleText(
        for screen: Screen,
        summary: WallpaperSessionSummary
    ) -> String {
        let source = displaySource(for: screen, summary: summary)

        guard let typeText = summary.wallpaperType?.localizedTitle else {
            return source.isEmpty
                ? String(localized: "Not configured", bundle: .appLanguage)
                : source
        }

        guard !source.isEmpty else { return typeText }
        return "\(typeText), \(source)"
    }

    private func displaySource(for screen: Screen, summary: WallpaperSessionSummary) -> String {
        if let attempt = screenManager.wallpaperLoads.attempt(for: screen), attempt.phase != .failed {
            return String(localized: "Loading…", bundle: .appLanguage)
        }
        if let failure = screenManager.wallpaperLoads.attempt(for: screen)?.failure {
            return String(localized: "Last wallpaper application failed", bundle: .appLanguage) + " · " + failure.title
        }
        if summary.activity == .restoring {
            return String(localized: "Restoring", bundle: .appLanguage)
        }
        // Show the suspension reason before wallpaper identity.
        if summary.activity == .policySuspended,
           let reason = SuspendReasonText.localized(
               for: screenManager.suspendReasonsByScreen[screen.id] ?? []
           ) {
            return reason
        }

        // Failure details also take precedence over wallpaper identity.
        if summary.activity == .error, let message = summary.subtitle, !message.isEmpty {
            return message
        }

        if summary.wallpaperType == .video,
           let name = screenManager.currentVideoDisplayName(for: screen),
           !name.isEmpty {
            return name
        }

        if summary.wallpaperType == .scene,
           let title = screenManager.getConfiguration(for: screen)?.wpeOrigin?.title,
           !title.isEmpty {
            return title
        }

        if let name = screenManager.wallpaperDisplayName(for: screen), !name.isEmpty {
            return name
        }

        if let message = summary.subtitle, !message.isEmpty {
            return message
        }

        return ""
    }

    private func displayVisualState(for activity: WallpaperSessionActivity) -> DisplayVisualState {
        switch activity {
        case .active:
            .active
        case .paused:
            .paused
        case .policySuspended:
            .policySuspended
        case .restoring:
            .restoring
        case .off:
            .off
        case .error:
            .error
        case .inactive:
            .inactive
        }
    }

    private func isSpanned(_ screen: Screen) -> Bool {
        guard let config = screenManager.getConfiguration(for: screen) else { return false }
        if config.activeWallpaper.wallpaperType == .scene, let group = config.sceneSpanGroupID {
            return screenManager.screens.filter {
                guard let peer = screenManager.getConfiguration(for: $0) else { return false }
                return peer.sceneSpanGroupID == group && peer.activeWallpaper.wallpaperType == .scene
            }.count > 1
        }
        return config.activeWallpaper.wallpaperType == .video
            && config.videoDisplayMode == .spanAllDisplays && screenManager.screens.count > 1
    }

    static func toggleOverlays(on screen: Screen, in screenManager: ScreenManager) {
        let visible = OverlayEditorSession.overlaysVisible(
            screenManager.monitorOverlay(for: screen), effect: screenManager.weatherOverlay(for: screen).particleEffect
        )
        OverlayEditorSession.setAllOverlaysVisible(
            !visible,
            for: OverlayEditorIdentity(displayID: screen.id, fingerprint: screen.displayFingerprint),
            in: OverlayEditorScreenStore(manager: screenManager)
        )
    }

    static func stepActions(
        for screen: Screen, in screenManager: ScreenManager, playlistsEnabled: Bool
    ) -> (previous: (() -> Void)?, next: () -> Void)? {
        guard let config = screenManager.getConfiguration(for: screen) else { return nil }
        if config.wallpaperMode == .libraryShuffle {
            return (
                screenManager.libraryShuffleDeck(for: screen).played.isEmpty ? nil : { screenManager.regressLibraryShuffle(for: screen) },
                { screenManager.advanceLibraryShuffle(for: screen) }
            )
        }
        guard playlistsEnabled, config.canNavigatePlaylist else { return nil }
        return ({ screenManager.regressPlaylist(for: screen) }, { screenManager.advancePlaylist(for: screen) })
    }

    /// What a display's volume row reads; nil when its wallpaper has no volume to control.
    /// `isLimited` means an untrusted web origin holds the page muted whatever the config says.
    static func audioReadout(
        for config: ScreenConfiguration, trustedOrigins: Set<TrustedHTMLOrigin>
    ) -> (level: Double, isLimited: Bool)? {
        switch config.wallpaperType {
        case .video:
            guard config.hasConfiguredVideoSource else { return nil }
            return (PlaybackControls.audioSliderValue(volume: config.videoVolume, muted: config.muted), false)
        case .scene:
            return (PlaybackControls.audioSliderValue(volume: config.videoVolume, muted: config.muted), false)
        case .html:
            guard let html = config.htmlConfig else { return nil }
            let effective = HTMLEffectivePolicy(config: html, source: config.htmlSource, trustedOrigins: trustedOrigins)
            return (PlaybackControls.audioSliderValue(volume: html.audioVolume, muted: effective.muted), effective.limitedBy != nil)
        }
    }

    private func audioVolumeBinding(for screen: Screen) -> (level: Binding<Double>, isLimited: Bool)? {
        guard let config = screenManager.getConfiguration(for: screen),
              let readout = Self.audioReadout(for: config, trustedOrigins: trustStore.originSet) else { return nil }
        let level = Binding(
            get: {
                let current = screenManager.getConfiguration(for: screen) ?? config
                return Self.audioReadout(for: current, trustedOrigins: trustStore.originSet)?.level ?? 0
            },
            set: { sliderValue in
                if config.wallpaperType == .html {
                    writeHTMLAudio(sliderValue, for: screen)
                } else {
                    writeSessionAudio(sliderValue, for: screen, fallback: config)
                }
            }
        )
        return (level, readout.isLimited)
    }

    private func writeSessionAudio(_ sliderValue: Double, for screen: Screen, fallback: ScreenConfiguration) {
        let current = screenManager.getConfiguration(for: screen) ?? fallback

        if PlaybackControls.audioIsMuted(atSliderValue: sliderValue) {
            if !current.muted {
                screenManager.updateMuted(true, for: screen)
            }
            return
        }

        if current.muted {
            screenManager.updateMuted(false, for: screen)
        }
        screenManager.updateVideoVolume(PlaybackControls.audioVolume(atSliderValue: sliderValue), for: screen)
    }

    private func writeHTMLAudio(_ sliderValue: Double, for screen: Screen) {
        guard var html = screenManager.getConfiguration(for: screen)?.htmlConfig else { return }

        if PlaybackControls.audioIsMuted(atSliderValue: sliderValue) {
            guard !html.muteAudio else { return }
            html.muteAudio = true
        } else {
            html.muteAudio = false
            html.audioVolume = HTMLConfig.clampedAudioVolume(PlaybackControls.audioVolume(atSliderValue: sliderValue))
        }
        screenManager.updateHTMLConfig(html, for: screen)
    }

    private func invokeManageWindow() {
        dismiss()
        openHome()
    }

    private func invokeOpenScreenSettings(_ id: CGDirectDisplayID) {
        dismiss()
        openSettingsForScreen(id)
    }

    private func invokeOpenSettings() {
        dismiss()
        openSettings()
    }

    private func invokeAddWallpaper(_ screenID: CGDirectDisplayID?) {
        dismiss()
        openSettingsAndAddWallpaper(screenID)
    }
}

enum MenuBarWallpaperStatus: Equatable {
    case notConfigured, playing, visible, mixed, paused, policySuspended, restoring, loading, off, error

    static func resolve(
        summaries: [WallpaperSessionSummary], globallyEnabled: Bool,
        hasFailedLoad: Bool = false, hasPendingLoad: Bool = false
    ) -> Self {
        let configured = summaries.filter(\.isConfigured)
        if !globallyEnabled, !configured.isEmpty {
            return .off
        }
        if hasFailedLoad || configured.contains(where: { $0.activity == .error }) {
            return .error
        }
        if hasPendingLoad {
            return .loading
        }
        guard !configured.isEmpty else { return .notConfigured }
        if configured.contains(where: { $0.activity == .active }) {
            if configured.contains(where: { $0.activity != .active }) {
                return .mixed
            }
            return configured.contains(where: \.supportsPlaybackControl) ? .playing : .visible
        }
        if configured.contains(where: { $0.activity == .restoring }) {
            return .restoring
        }
        if configured.allSatisfy({ $0.activity == .off }) {
            return .off
        }
        if configured.allSatisfy({ $0.activity == .policySuspended }) {
            return .policySuspended
        }
        return .paused
    }

    var symbol: String {
        switch self {
        case .notConfigured: "photo.on.rectangle"
        case .playing: "play.rectangle.fill"
        case .visible: "display.2"
        case .mixed: "playpause"
        case .paused: "pause.rectangle.fill"
        case .policySuspended: "pause.circle"
        case .restoring, .loading: "arrow.triangle.2.circlepath"
        case .off: "rectangle.slash"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    var title: String {
        switch self {
        case .notConfigured: String(localized: "Not configured", bundle: .appLanguage)
        case .playing: String(localized: "Playing", bundle: .appLanguage)
        case .visible: String(localized: "active", bundle: .appLanguage)
        case .mixed: String(localized: "Mixed playback", bundle: .appLanguage)
        case .paused: String(localized: "Paused", bundle: .appLanguage)
        case .policySuspended: String(localized: "Paused by system", bundle: .appLanguage)
        case .restoring: String(localized: "Restoring", bundle: .appLanguage)
        case .loading: String(localized: "Loading…", bundle: .appLanguage)
        case .off: String(localized: "Off", bundle: .appLanguage)
        case .error: String(localized: "Error", bundle: .appLanguage)
        }
    }
}

private enum MenuBarMetrics {
    static let popoverWidth: CGFloat = 300
    static let outerPadding: CGFloat = 10
    static let componentSpacing: CGFloat = 8
    static let controlSpacing: CGFloat = 7
    static let rowPaddingHorizontal: CGFloat = 10
    static let rowPaddingVertical: CGFloat = 8
}

private enum DisplayVisualState: Equatable {
    case active
    case paused
    case off
    case error
    case inactive
    /// Held down by system policy rather than by the user.
    case policySuspended
    /// Rebuilding after a deep hibernate.
    case restoring
    case loading

    var tint: Color {
        switch self {
        case .active: DesignTokens.Colors.Status.active
        case .paused, .policySuspended: DesignTokens.Colors.Status.warning
        case .restoring, .loading: DesignTokens.Colors.Status.info
        case .off: .secondary
        case .error: DesignTokens.Colors.Status.danger
        case .inactive: .secondary
        }
    }

    var symbol: String? {
        switch self {
        case .active, .inactive: nil
        case .paused: "pause.fill"
        case .policySuspended: "pause.circle.fill"
        case .restoring, .loading: "arrow.triangle.2.circlepath"
        case .off: "stop.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .active:
            String(localized: "active", bundle: .appLanguage)
        case .paused:
            String(localized: "paused", bundle: .appLanguage)
        case .policySuspended:
            String(localized: "Paused by system", bundle: .appLanguage)
        case .restoring:
            String(localized: "Restoring", bundle: .appLanguage)
        case .loading:
            String(localized: "Loading…", bundle: .appLanguage)
        case .off:
            String(localized: "off", bundle: .appLanguage)
        case .error:
            String(localized: "error", bundle: .appLanguage)
        case .inactive:
            String(localized: "idle", bundle: .appLanguage)
        }
    }
}

private struct MenuBarOuterShell: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .adaptiveGlassSurface(.roundedRectangle(DesignTokens.Corner.sheet))
                .background(MenuBarWindowChromeClearer())
        } else {
            content
        }
    }
}

private struct MenuBarDisplayRow: View {
    let title: String
    let subtitle: AttributedString
    let subtitleAccessibilityText: String
    let iconName: String
    var isSpanned = false
    let visualState: DisplayVisualState
    let intendsToPlay: Bool
    let supportsPlayback: Bool
    let stepActions: (previous: (() -> Void)?, next: () -> Void)?
    /// Keys the volume slider's pending commit to this display (`CoalescedSlider` owner).
    let screenID: AnyHashable
    let audio: (level: Binding<Double>, isLimited: Bool)?
    let overlaysEnabled: Bool
    /// Non-nil only while this display has no wallpaper assigned.
    let addAction: (() -> Void)?
    let openAction: () -> Void
    let overlaysAction: () -> Void
    let playbackAction: () -> Void

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                Button(action: openAction) {
                    HStack(spacing: 8) {
                        DisplayIconTile(systemImage: iconName, state: visualState)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: title)
                                .font(DesignTokens.Typography.bodyEmphasized)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(subtitle)
                                .font(DesignTokens.Typography.caption)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(MenuBarPressFeedbackStyle())
                .help(Text("Open display settings"))
                .accessibilityLabel(Text("\(title), \(subtitleAccessibilityText), \(visualState.accessibilityLabel)"))
                .accessibilityElement(children: .combine)
                .accessibilityHint(isSpanned ? Text("Spans multiple displays") : Text("Open display settings"))

                GlassIconButton(overlaysEnabled ? "eye" : "eye.slash", size: .regular, action: overlaysAction)
                    .help(Text(overlaysEnabled ? "Hide Overlays" : "Show Overlays"))
                    .accessibilityLabel(Text(overlaysEnabled ? "Hide Overlays" : "Show Overlays"))

                // All four at `.regular`, all on plain glass: mixing sizes or tinting the two main ones `.prominent` would make a transport cluster read as three unrelated controls.
                if let addAction {
                    GlassIconButton("plus", size: .regular, action: addAction)
                        .accessibilityLabel(Text("Add wallpaper to this display"))
                } else if supportsPlayback {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        if let stepActions {
                            GlassIconButton("backward.end.fill", size: .regular, action: stepActions.previous ?? {})
                                .disabled(stepActions.previous == nil)
                                .accessibilityLabel(Text("Previous Wallpaper"))
                        }

                        GlassIconButton(intendsToPlay ? "pause.fill" : "play.fill", size: .regular, action: playbackAction)
                            .accessibilityLabel(Text(intendsToPlay ? "Pause" : "Play"))

                        if let stepActions {
                            GlassIconButton("forward.end.fill", size: .regular, action: stepActions.next)
                                .accessibilityLabel(Text("Next Wallpaper"))
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)

            if let audio {
                VolumeControlRow(owner: screenID, audioVolume: audio.level)
                    .disabled(audio.isLimited)
            }
        }
        .padding(.horizontal, MenuBarMetrics.rowPaddingHorizontal)
        .padding(.vertical, MenuBarMetrics.rowPaddingVertical)
        .frame(maxWidth: .infinity)
        // Flat inside the popover's own glass shell: a second glass layer here
        // would stack material on material, which the outer shell already provides.
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Corner.md, style: .continuous)
                .fill(.quaternary.opacity(0.5))
        )
    }
}

private struct DisplayIconTile: View {
    let systemImage: String
    let state: DisplayVisualState

    var body: some View {
        Image(systemName: systemImage)
            .font(DesignTokens.EditDesk.Typography.floatName)
            .foregroundStyle(state.tint)
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.quaternary.opacity(0.6))
            )
            .overlay(alignment: .bottomTrailing) {
                if let symbol = state.symbol {
                    Image(systemName: symbol)
                        .font(DesignTokens.Glyph.statusBadge)
                        .foregroundStyle(state.tint)
                        .frame(width: 12, height: 12)
                        .background(DesignTokens.Colors.surfaceRaised, in: Circle())
                }
            }
            .accessibilityHidden(true)
    }
}

private struct VolumeControlRow: View {
    let owner: AnyHashable
    let audioVolume: Binding<Double>

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: volumeIcon(for: audioVolume.wrappedValue))
                .font(DesignTokens.Typography.metric.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)

            CoalescedSlider(
                value: audioVolume.wrappedValue,
                in: 0 ... 1,
                owner: owner,
                controlSize: .mini,
                sizing: .flexible(minimum: 0, maximum: .infinity),
                accessibilityLabel: Text("Wallpaper volume"),
                accessibilityValue: { Text("\(volumePercent($0)) percent") },
                write: { audioVolume.wrappedValue = $0 },
                readout: { live in
                    Text(verbatim: "\(volumePercent(live))%")
                        .font(DesignTokens.Typography.metric)
                        .foregroundStyle(DesignTokens.Colors.textPrimary)
                        .frame(width: 38, alignment: .trailing)
                        .monospacedDigit()
                }
            )
            .tint(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func volumePercent(_ value: Double) -> Int {
        PlaybackControls.audioPercent(atSliderValue: value)
    }

    private func volumeIcon(for value: Double) -> String {
        switch value {
        case ...PlaybackControls.audioDeadZone:
            "speaker.slash.fill"
        case ..<0.5:
            "speaker.wave.1.fill"
        default:
            "speaker.wave.2.fill"
        }
    }
}

/// For buttons that don't already go through `.adaptiveGlassButton` (which delivers its own native press feedback).
private struct MenuBarPressFeedbackStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(DesignTokens.Motion.feedback, value: configuration.isPressed)
    }
}

private struct MenuBarWindowChromeClearer: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { Self.stripChrome(anchoredAt: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context _: Context) {
        DispatchQueue.main.async { Self.stripChrome(anchoredAt: nsView) }
    }

    private static func stripChrome(anchoredAt anchor: NSView) {
        guard let window = anchor.window else { return }
        window.isOpaque = false
        window.backgroundColor = .clear

        // Chrome is a sibling of content inside the frame view; match by position, not class — everything outside `contentView` is chrome.
        guard let content = window.contentView, let frameView = content.superview else { return }
        frameView.wantsLayer = true
        frameView.layer?.backgroundColor = NSColor.clear.cgColor
        frameView.layer?.borderWidth = 0
        for sibling in frameView.subviews where sibling !== content {
            sibling.isHidden = true
        }
    }
}

#Preview("Menu bar · metrics and display states") {
    let menu = MenuBarContent(openSettings: {}, openSettingsForScreen: { _ in }, openHome: {}, openSettingsAndAddWallpaper: { _ in }, quit: {})
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
        menu.performanceStrip([
            ("CPU", "cpu", "100%", DesignTokens.Colors.Status.danger),
            ("GPU", "square.3.layers.3d", "25%", DesignTokens.Colors.Status.active),
            ("RAM", "memorychip", "58%", DesignTokens.Colors.Status.warning),
            ("THERM", "thermometer", "Normal", DesignTokens.Colors.Status.active),
        ])
        MenuBarDisplayRow(
            title: "BenQ PD3205U", subtitle: AttributedString("Not configured"), subtitleAccessibilityText: "Not configured",
            iconName: "display", visualState: .inactive, intendsToPlay: false, supportsPlayback: false, stepActions: nil,
            screenID: 1, audio: nil, overlaysEnabled: false, addAction: {}, openAction: {}, overlaysAction: {}, playbackAction: {}
        )
        MenuBarDisplayRow(
            title: "MPG321CX OLED", subtitle: AttributedString("Scene · Paused by system"), subtitleAccessibilityText: "Paused by system",
            iconName: "display.2", isSpanned: true, visualState: .policySuspended, intendsToPlay: true, supportsPlayback: true, stepActions: ({}, {}),
            screenID: 2, audio: (.constant(0.5), false), overlaysEnabled: true, addAction: nil, openAction: {}, overlaysAction: {}, playbackAction: {}
        )
        HStack(spacing: DesignTokens.Spacing.md) {
            ForEach(Array([MenuBarWallpaperStatus.mixed, .loading, .restoring, .policySuspended, .error, .off].enumerated()), id: \.offset) { _, state in
                Image(systemName: state.symbol).help(state.title)
            }
        }
    }
    .padding(MenuBarMetrics.outerPadding)
    .frame(width: MenuBarMetrics.popoverWidth)
    .background(DesignTokens.Colors.surfaceRaised)
}
