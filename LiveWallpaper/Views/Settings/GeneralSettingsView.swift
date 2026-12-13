import AppKit
import CoreLocation
import LiveWallpaperCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum GeneralSettingsPage: Equatable {
    case general
    case performancePower
    case integrations
    case backupRestore
    case advanced
    case about
}

struct GeneralSettingsView: View {
    enum SystemStatusScope {
        case loginItem
        case weatherLocation
    }

    @Environment(ScreenManager.self) var screenManager
    /// The Edit Desk's undo history; nil in the old settings window.
    @Environment(EditDeskUndoStack.self) var undo: EditDeskUndoStack?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @AppStorage(AppLanguagePreference.storageKey, store: .appScoped()) var appLanguageRawValue = AppLanguagePreference.system.rawValue
    #if !MAS_BUILD
    @State var checksUpdatesAtLaunch: Bool = SparkleUpdaterController.shared.automaticallyChecksForUpdates
    @State var updateChannel: UpdateChannel = SparkleUpdaterController.shared.updateChannel
    @State var sendsHardwareProfile: Bool = SparkleUpdaterController.shared.sendsSystemProfile
    #endif
    @State var globalPauseOnBattery: Bool
    @State var startOnLogin: Bool
    @State var loginItemStatus: SMAppService.Status = .notRegistered
    @State var loginItemStatusRefreshPending = false
    @State private var loginItemStatusRefreshGeneration = 0
    @State var preservePlaybackOnLock: Bool
    @State var pauseOnFullScreen: Bool
    @State var pauseOnWindowOcclusion: Bool
    @State var windowOcclusionPauseFraction: Double
    @State var pauseOnAppWindow: Bool
    @State var pauseInLowPowerMode: Bool
    @State var applicationRules: [ApplicationPerformanceRule]
    @State var showAppExceptions = false
    @State var showInDock: Bool
    @State var wallpaperVisibleInScreenCapture: Bool
    @State var videoCacheMaxBytesPerScreen: Int

    @State var audioResponseEnabled: Bool
    @State var adaptiveFrameRateEnabled: Bool
    #if !LITE_BUILD
    @AppStorage(WPEOffMainRenderFlag.defaultsKey, store: .appScoped()) var offMainRenderEnabled = true
    /// Unset and 1.0 both mean upscaling off.
    @AppStorage(WPEMetalFXSpatialUpscaler.renderScaleDefaultsKey, store: .appScoped()) var metalFXRenderScale = 1.0
    @AppStorage(WPEDisplayHDROutput.defaultsKey, store: .appScoped()) var displayHDROutputEnabled = false
    @AppStorage(WPEParityProductSettings.msaaSampleCountDefaultsKey, store: .appScoped()) var parityMSAASampleCount = WPEParityProductSettings.defaultMSAASampleCount
    #endif
    @State var weatherLocation: WeatherLocationPreference
    @State var locationAuthorizationStatus: CLAuthorizationStatus = .notDetermined
    @State var weatherStatusRefreshPending = false
    @State private var weatherStatusRefreshGeneration = 0

    @State var pendingBugReport: BugReport?
    @State var pendingDestructive: PendingDestructive?

    @State private var loginItemAlert: LoginItemFailure?

    @State var pendingImportBundle: ConfigurationBundle?
    @State var importFeedback: String?
    @State var importErrorMessage: String?
    @State var exportErrorMessage: String?
    @State private var exportSkippedNotice: String?
    @State private var diagnosticsExportErrorMessage: String?

    @State var isPresentingExporter = false
    @State var isPresentingImporter = false
    @State var isPresentingDiagnosticsExporter = false
    @State var exportDocument: ConfigurationDocument?
    @State var diagnosticsDocument: DiagnosticDocument?

    private let page: GeneralSettingsPage

    init(page: GeneralSettingsPage = .general) {
        self.page = page
        let settings = SettingsManager.shared.loadGlobalSettings()
        _globalPauseOnBattery = State(initialValue: settings.globalPauseOnBattery)
        _startOnLogin = State(initialValue: settings.startOnLogin)
        _preservePlaybackOnLock = State(initialValue: settings.preservePlaybackOnLock)
        _pauseOnFullScreen = State(initialValue: settings.pauseOnFullScreen)
        _pauseOnWindowOcclusion = State(initialValue: settings.pauseOnWindowOcclusion)
        _windowOcclusionPauseFraction = State(initialValue: settings.windowOcclusionPauseFraction)
        _pauseOnAppWindow = State(initialValue: settings.pauseOnAppWindow)
        _pauseInLowPowerMode = State(initialValue: settings.pauseInLowPowerMode)
        _applicationRules = State(initialValue: settings.applicationPerformanceRules)
        _showInDock = State(initialValue: settings.showInDock)
        _wallpaperVisibleInScreenCapture = State(initialValue: settings.wallpaperVisibleInScreenCapture)
        _videoCacheMaxBytesPerScreen = State(initialValue: settings.videoCacheMaxBytesPerScreen)
        _audioResponseEnabled = State(initialValue: settings.audioResponseEnabled)
        _adaptiveFrameRateEnabled = State(initialValue: settings.adaptiveFrameRateEnabled)
        _weatherLocation = State(initialValue: settings.weatherLocation)
        if page == .general {
            _loginItemStatus = State(initialValue: SMAppService.mainApp.status)
        }
        if page == .integrations {
            _locationAuthorizationStatus = State(initialValue: CLLocationManager().authorizationStatus)
        }
    }

    var body: some View {
        contentForPage
            .frame(minWidth: 500, minHeight: 400)
            .contentColumnBackground()
            .onAppear { refreshSystemStatusIndicators() }
    }

    private var generalPage: some View {
        settingsForm { generalSection }
            .alert(
                "Login Item",
                isPresented: Binding(
                    get: { loginItemAlert != nil },
                    set: {
                        if !$0 {
                            loginItemAlert = nil
                        }
                    }
                )
            ) {
                if case .requiresApproval = loginItemAlert {
                    Button("Open System Settings") {
                        SMAppService.openSystemSettingsLoginItems()
                        loginItemAlert = nil
                    }
                    Button("OK", role: .cancel) { loginItemAlert = nil }
                } else {
                    Button("OK", role: .cancel) { loginItemAlert = nil }
                }
            } message: {
                Text(verbatim: loginItemAlert?.userFacingMessage ?? "")
            }
            .onReceive(NotificationCenter.default.publisher(for: .loginItemRegistrationDidFail)) { note in
                if let reason = note.userInfo?["reason"] as? LoginItemFailure {
                    loginItemAlert = reason
                    loginItemStatusRefreshPending = false
                    loginItemStatus = SMAppService.mainApp.status
                    if startOnLogin {
                        startOnLogin = false
                    }
                }
            }
    }

    private var backupPage: some View {
        withConfigurationExport(settingsForm { backupSection })
            .alert(
                "Import Configuration?",
                isPresented: Binding(
                    get: { pendingImportBundle != nil },
                    set: {
                        if !$0 {
                            pendingImportBundle = nil
                        }
                    }
                )
            ) {
                Button("Cancel", role: .cancel) {
                    pendingImportBundle = nil
                }
                Button("Import") { applyPendingImport() }
                Button("Export Current Configuration First") {
                    pendingImportBundle = nil
                    beginExportFromAlert()
                }
            } message: {
                Text(importConfirmationMessage)
            }
            .alert(
                "Configuration Imported",
                isPresented: Binding(
                    get: { importFeedback != nil },
                    set: {
                        if !$0 {
                            importFeedback = nil
                        }
                    }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: importFeedback ?? "")
            }
            .errorAlert("Import Failed", message: $importErrorMessage)
            .fileImporter(
                isPresented: $isPresentingImporter,
                allowedContentTypes: [ConfigurationBundle.contentType],
                allowsMultipleSelection: false
            ) { result in
                handleImportResult(result)
            }
    }

    private func withConfigurationExport(_ content: some View) -> some View {
        content
            .errorAlert("Export Failed", message: $exportErrorMessage)
            .errorAlert("Configuration Exported", message: $exportSkippedNotice)
            .fileExporter(
                isPresented: $isPresentingExporter,
                document: exportDocument,
                contentType: ConfigurationBundle.contentType,
                defaultFilename: isPresentingExporter ? ConfigurationPorter.suggestedExportFileName() : nil
            ) { result in
                let skippedCount = exportDocument?.unreadableSections.count ?? 0
                exportDocument = nil
                switch result {
                case .success:
                    Logger.info("Configuration export completed", category: .settings)
                    if skippedCount > 0 {
                        exportSkippedNotice = String(
                            localized: "\(skippedCount) sections weren't exported because their saved files are unreadable.",
                            bundle: .appLanguage, locale: AppLanguagePreference.current.locale,
                            comment: "Export alert message: how many backup sections were left out because their saved files can't be read. xcstrings provides a pluralized variant."
                        )
                    }
                case let .failure(error):
                    exportErrorMessage = error.localizedDescription
                }
            }
    }

    private var advancedPage: some View {
        withConfigurationExport(settingsForm { advancedSection })
            .confirmDestructive($pendingDestructive)
            .errorAlert("Diagnostics Export Failed", message: $diagnosticsExportErrorMessage)
            .fileExporter(
                isPresented: $isPresentingDiagnosticsExporter,
                document: diagnosticsDocument,
                contentType: .plainText,
                defaultFilename: "\(BundleIdentity.productDisplayName) Diagnostics.txt"
            ) { result in
                diagnosticsDocument = nil
                switch result {
                case .success:
                    Logger.info("Diagnostics export completed", category: .settings)
                case let .failure(error):
                    diagnosticsExportErrorMessage = error.localizedDescription
                }
            }
    }

    private var performancePage: some View {
        settingsForm { performanceSection }
            .infoOverlay(isPresented: $showAppExceptions) { close in
                AppLanguageScope(defaults: .appScoped()) {
                    AppExceptionsSheet(rules: $applicationRules, onChange: updateGlobalSettings, onDismiss: close)
                }
            }
    }

    // MARK: - Settings Pages

    @ViewBuilder
    private var contentForPage: some View {
        switch page {
        case .general:
            generalPage
        case .performancePower:
            performancePage
        case .integrations:
            settingsForm {
                audioResponseSection
                weatherSection
            }
        case .backupRestore:
            backupPage
        case .advanced:
            advancedPage
        case .about:
            aboutTab
                .infoOverlay(item: $pendingBugReport) { report, close in
                    AppLanguageScope(defaults: .appScoped()) {
                        ReportBugSheet(report: report, onDismiss: close)
                    }
                }
        }
    }

    private func settingsForm(@ViewBuilder content: () -> some View) -> some View {
        Form {
            content()
        }
        .settingsFormChrome()
    }

    // MARK: - System Status Refresh

    private func refreshSystemStatusIndicators() {
        for scope in systemStatusScopes {
            refreshSystemStatus(for: scope)
        }
    }

    private var systemStatusScopes: [SystemStatusScope] {
        switch page {
        case .general:
            [.loginItem]
        case .integrations:
            [.weatherLocation]
        case .performancePower, .backupRestore, .advanced, .about:
            []
        }
    }

    func scheduleSystemStatusRefresh(_ scope: SystemStatusScope) {
        let generation = nextStatusRefreshGeneration(for: scope)
        setStatusRefreshPending(true, for: scope)

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 650_000_000)
            refreshSystemStatus(for: scope)
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            refreshSystemStatus(for: scope)
            finishStatusRefresh(generation: generation, for: scope)
        }
    }

    private func nextStatusRefreshGeneration(for scope: SystemStatusScope) -> Int {
        switch scope {
        case .loginItem:
            loginItemStatusRefreshGeneration += 1
            return loginItemStatusRefreshGeneration
        case .weatherLocation:
            weatherStatusRefreshGeneration += 1
            return weatherStatusRefreshGeneration
        }
    }

    private func setStatusRefreshPending(_ pending: Bool, for scope: SystemStatusScope) {
        switch scope {
        case .loginItem:
            loginItemStatusRefreshPending = pending
        case .weatherLocation:
            weatherStatusRefreshPending = pending
        }
    }

    private func refreshSystemStatus(for scope: SystemStatusScope) {
        switch scope {
        case .loginItem:
            loginItemStatus = SMAppService.mainApp.status
        case .weatherLocation:
            refreshLocationAuthorizationStatus()
        }
    }

    private func finishStatusRefresh(generation: Int, for scope: SystemStatusScope) {
        switch scope {
        case .loginItem:
            guard loginItemStatusRefreshGeneration == generation else { return }
            loginItemStatusRefreshPending = false
            loginItemStatus = SMAppService.mainApp.status
        case .weatherLocation:
            guard weatherStatusRefreshGeneration == generation else { return }
            weatherStatusRefreshPending = false
            refreshLocationAuthorizationStatus()
        }
    }

    func refreshLocationAuthorizationStatus() {
        locationAuthorizationStatus = CLLocationManager().authorizationStatus
    }

    // MARK: - Settings Persistence

    /// Import and reset replace persisted settings, invalidating sessions and their undo history.
    func reloadAfterSettingsReplacement() -> GlobalSettings {
        postSettingsNotificationAsync(.dockVisibilityDidChange)
        postSettingsNotificationAsync(.globalShortcutsDidChange)
        postSettingsNotificationAsync(.weatherLocationPreferenceDidChange)
        postSettingsNotificationAsync(.workshopPresetVisibilityDidChange)
        screenManager.handleGlobalSettingsChanged()
        screenManager.resetAllWallpaperSessions()
        undo?.removeAll()
        screenManager.refreshScreens(preserveRuntimeSessions: false)
        return SettingsManager.shared.loadGlobalSettings()
    }

    func adopt(_ settings: GlobalSettings) {
        globalPauseOnBattery = settings.globalPauseOnBattery
        startOnLogin = settings.startOnLogin
        preservePlaybackOnLock = settings.preservePlaybackOnLock
        pauseOnFullScreen = settings.pauseOnFullScreen
        pauseOnWindowOcclusion = settings.pauseOnWindowOcclusion
        windowOcclusionPauseFraction = settings.windowOcclusionPauseFraction
        pauseOnAppWindow = settings.pauseOnAppWindow
        pauseInLowPowerMode = settings.pauseInLowPowerMode
        applicationRules = settings.applicationPerformanceRules
        showInDock = settings.showInDock
        wallpaperVisibleInScreenCapture = settings.wallpaperVisibleInScreenCapture
        videoCacheMaxBytesPerScreen = settings.videoCacheMaxBytesPerScreen
        audioResponseEnabled = settings.audioResponseEnabled
        adaptiveFrameRateEnabled = settings.adaptiveFrameRateEnabled
        weatherLocation = settings.weatherLocation
        #if !MAS_BUILD
        sendsHardwareProfile = SparkleUpdaterController.shared.sendsSystemProfile
        #endif
        #if !LITE_BUILD
        applyAudioResponseEnabled(settings.audioResponseEnabled)
        #endif
    }

    func updateGlobalSettings() {
        GlobalSettingsCommit.apply(
            GlobalSettingsCommit.GeneralPageFields(
                globalPauseOnBattery: globalPauseOnBattery,
                preservePlaybackOnLock: preservePlaybackOnLock,
                startOnLogin: startOnLogin,
                pauseOnFullScreen: pauseOnFullScreen,
                pauseOnWindowOcclusion: pauseOnWindowOcclusion,
                windowOcclusionPauseFraction: windowOcclusionPauseFraction,
                pauseOnAppWindow: pauseOnAppWindow,
                pauseInLowPowerMode: pauseInLowPowerMode,
                applicationPerformanceRules: applicationRules,
                showInDock: showInDock,
                wallpaperVisibleInScreenCapture: wallpaperVisibleInScreenCapture,
                videoCacheMaxBytesPerScreen: videoCacheMaxBytesPerScreen,
                audioResponseEnabled: audioResponseEnabled,
                adaptiveFrameRateEnabled: adaptiveFrameRateEnabled,
                weatherLocation: weatherLocation
            ),
            screenManager: screenManager
        )
    }

    /// Defers the post to the next MainActor turn so it does not fire inside
    /// the SwiftUI reconcile pass that triggered the save.
    func postSettingsNotificationAsync(_ name: Notification.Name) {
        Task { @MainActor in
            NotificationCenter.default.post(name: name, object: nil)
        }
    }
}
