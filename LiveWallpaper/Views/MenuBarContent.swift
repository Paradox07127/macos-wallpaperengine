import AppKit
import LiveWallpaperCore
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
    let openSettings: () -> Void
    let openSettingsForScreen: (CGDirectDisplayID, DetailSection?) -> Void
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
    @AppStorage(WallpaperOptionsPanelMode.defaultsKey, store: .appScoped()) private var optionsPanel = WallpaperOptionsPanelMode.small

    private var monitor: SystemMonitor { .shared }

    private var isWallpaperEnabled: Bool {
        screenManager.wallpapersGloballyEnabled
    }

    private var globalToggleWantsPause: Bool {
        ScreenManager.globalToggleWantsPause(screenManager.screens.compactMap(\.playbackController))
    }

    private var isWallpaperSwitchDisabled: Bool {
        screenManager.wallpaperOverviewStatus == .notConfigured
    }

    var body: some View {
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

                GlassIconButton(globalToggleWantsPause ? "pause.fill" : "play.fill", size: .regular) { screenManager.togglePlayback() }
                    .disabled(!isWallpaperEnabled || !screenManager.screens.contains { $0.playbackController != nil })
                    .help(Text("Play / Pause All Wallpapers"))
                    .accessibilityLabel(Text("Play / Pause All Wallpapers"))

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
                    let control = WallpaperControlBridge(manager: screenManager).controlState(for: screen.id)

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
                        status: status(for: screen, summary: summary, control: control),
                        addAction: summary.wallpaperType == nil
                            ? { invokeAddWallpaper(screen.id) }
                            : nil,
                        openAction: { invokeOpenScreenSettings(screen.id) },
                        playbackAction: { screenManager.togglePlayback(for: screen) },
                        controls: {
                            if summary.wallpaperType == nil {
                                overlaysToggle(screen)
                            } else {
                                DisplaySettingsView(screen: screen, width: nil) {
                                    overlaysToggle(screen)
                                    GlassIconButton("slider.horizontal.3", size: .regular) { invokeOpenProperties(screen.id) }
                                        .help(Text("Wallpaper Properties"))
                                        .accessibilityLabel(Text("Wallpaper Properties"))
                                }
                            }
                        }
                    )
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func overlaysToggle(_ screen: Screen) -> some View {
        let visible = OverlayEditorSession.overlaysVisible(
            screenManager.monitorOverlay(for: screen), effect: screenManager.weatherOverlay(for: screen).particleEffect
        )
        return GlassIconButton(visible ? "eye" : "eye.slash", size: .regular, tint: visible ? .accentColor : nil) {
            Self.toggleOverlays(on: screen, in: screenManager)
        }
        .help(Text(visible ? "Hide Overlays" : "Show Overlays"))
        .accessibilityLabel(Text("Overlays"))
        .accessibilityValue(visible ? Text("On") : Text("Off"))
    }

    private var usageStrip: some View {
        let cpuPercent = monitor.cpuUsage
        let gpuPercent = monitor.gpuUsage
        let ramPercent = monitor.totalMemory > 0 ? Double(monitor.memoryUsage) / Double(monitor.totalMemory) * 100 : 0
        let thermalState = monitor.thermalState

        let items: [(label: String, icon: String, value: String, tint: Color)] = [
            ("CPU", "cpu", FormatUtils.formatPercent(cpuPercent.rounded()), usageColor(for: cpuPercent)),
            ("GPU", "square.3.layers.3d", gpuPercent.map { FormatUtils.formatPercent($0.rounded()) } ?? "-",
             gpuPercent.map { usageColor(for: $0) } ?? DesignTokens.Colors.textTertiary),
            (String(localized: "Memory", bundle: .appLanguage), "memorychip", FormatUtils.formatBytes(monitor.memoryUsage), usageColor(for: ramPercent)),
            ("THERM", "thermometer", thermalShortLabel(for: thermalState), thermalColor(for: thermalState)),
        ]

        return performanceStrip(items)
    }

    fileprivate func performanceStrip(_ items: [(label: String, icon: String, value: String, tint: Color)]) -> some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                performanceItem(tint: item.tint, systemImage: item.icon, label: item.label, value: item.value)
                    .frame(maxWidth: .infinity)
            }
        }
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

    private func performanceItem(tint: Color, systemImage: String, label: String, value: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(DesignTokens.Typography.callout)
                .foregroundStyle(tint)
                .accessibilityHidden(true)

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

    private func status(
        for screen: Screen, summary: WallpaperSessionSummary, control: WallpaperControlState?
    ) -> MenuBarDisplayStatus? {
        if summary.activity == .policySuspended,
           let reason = SuspendReasonText.localized(for: screenManager.suspendReasonsByScreen[screen.id] ?? []) {
            return MenuBarDisplayStatus(text: Text(verbatim: reason), isWarning: true)
        }
        let order = control?.order.map { Text(verbatim: WallpaperControlWidgetView.orderName($0)) }
        let countdown = control?.rotation.map { Text("Next in \(Text(timerInterval: $0.start ... $0.end, countsDown: true))") }
        switch (order, countdown) {
        case let (order?, countdown?): return MenuBarDisplayStatus(text: order + Text(verbatim: " · ") + countdown, isWarning: false)
        case let (order?, nil): return MenuBarDisplayStatus(text: order, isWarning: false)
        case let (nil, countdown?): return MenuBarDisplayStatus(text: countdown, isWarning: false)
        case (nil, nil): return nil
        }
    }

    private func invokeManageWindow() {
        dismiss()
        openHome()
    }

    private func invokeOpenScreenSettings(_ id: CGDirectDisplayID, section: DetailSection? = nil) {
        dismiss()
        openSettingsForScreen(id, section)
    }

    private func invokeOpenProperties(_ id: CGDirectDisplayID) {
        if optionsPanel == .collapsed {
            optionsPanel = .small
        }
        invokeOpenScreenSettings(id, section: .wallpaper)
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
    static let popoverWidth: CGFloat = 320
    static let outerPadding: CGFloat = 10
    static let componentSpacing: CGFloat = 8
    static let controlSpacing: CGFloat = 7
    static let rowPaddingHorizontal: CGFloat = 10
    static let rowPaddingVertical: CGFloat = 8
}

private struct MenuBarDisplayStatus {
    let text: Text
    let isWarning: Bool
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

private struct MenuBarDisplayRow<Controls: View>: View {
    let title: String
    let subtitle: AttributedString
    let subtitleAccessibilityText: String
    let iconName: String
    var isSpanned = false
    let visualState: DisplayVisualState
    let intendsToPlay: Bool
    let supportsPlayback: Bool
    let stepActions: (previous: (() -> Void)?, next: () -> Void)?
    let status: MenuBarDisplayStatus?
    /// Non-nil only while this display has no wallpaper assigned.
    let addAction: (() -> Void)?
    let openAction: () -> Void
    let playbackAction: () -> Void
    @ViewBuilder var controls: Controls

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
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if let status {
                                status.text
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(status.isWarning ? DesignTokens.Colors.Status.warning : .secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(MenuBarPressFeedbackStyle())
                .help(Text("Open display settings"))
                .accessibilityLabel(
                    Text("\(title), \(subtitleAccessibilityText), \(visualState.accessibilityLabel)")
                        + (status.map { Text(verbatim: ", ") + $0.text } ?? Text(verbatim: ""))
                )
                .accessibilityElement(children: .combine)
                .accessibilityHint(isSpanned ? Text("Spans multiple displays") : Text("Open display settings"))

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

            controls
                .frame(maxWidth: .infinity, alignment: .leading)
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
    let menu = MenuBarContent(openSettings: {}, openSettingsForScreen: { _, _ in }, openHome: {}, openSettingsAndAddWallpaper: { _ in }, quit: {})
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
            status: nil, addAction: {}, openAction: {}, playbackAction: {}, controls: { EmptyView() }
        )
        MenuBarDisplayRow(
            title: "MPG321CX OLED", subtitle: AttributedString("Scene · Paused by system"), subtitleAccessibilityText: "Paused by system",
            iconName: "display.2", isSpanned: true, visualState: .policySuspended, intendsToPlay: true, supportsPlayback: true, stepActions: ({}, {}),
            status: MenuBarDisplayStatus(text: Text(verbatim: "Paused on battery"), isWarning: true),
            addAction: nil, openAction: {}, playbackAction: {}, controls: { EmptyView() }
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
