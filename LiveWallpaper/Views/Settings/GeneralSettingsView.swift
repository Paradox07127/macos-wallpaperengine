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
    @AppStorage(AppLanguagePreference.storageKey, store: .appScoped()) var appLanguageRawValue = AppLanguagePreference.system.rawValue
    #if !MAS_BUILD
    @State var checksUpdatesAtLaunch: Bool = SparkleUpdaterController.shared.automaticallyChecksForUpdates
    @State var updateChannel: UpdateChannel = SparkleUpdaterController.shared.updateChannel
    @State var sendsHardwareProfile: Bool = SparkleUpdaterController.shared.sendsSystemProfile
    #endif
    @State var globalPauseOnBattery: Bool
    @State var startOnLogin: Bool
    @State var loginItemStatus: SMAppService.Status
    @State var loginItemStatusRefreshPending = false
    @State private var loginItemStatusRefreshGeneration = 0
    @State var preservePlaybackOnLock: Bool
    @State var pauseOnFullScreen: Bool
    @State var pauseOnWindowOcclusion: Bool
    @State var pauseOnAppWindow: Bool
    @State var pauseInLowPowerMode: Bool
    @State var applicationRules: [ApplicationPerformanceRule]
    @State var showAppExceptions = false
    @State var showInDock: Bool
    @State var wallpaperVisibleInScreenCapture: Bool
    /// MB for the Slider; step snaps to multiples of 32; converted to bytes on persist.
    @State var videoCacheBudgetMB: Double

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
    @State var locationAuthorizationStatus: CLAuthorizationStatus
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
        _pauseOnAppWindow = State(initialValue: settings.pauseOnAppWindow)
        _pauseInLowPowerMode = State(initialValue: settings.pauseInLowPowerMode)
        _applicationRules = State(initialValue: settings.applicationPerformanceRules)
        _showInDock = State(initialValue: settings.showInDock)
        _wallpaperVisibleInScreenCapture = State(initialValue: settings.wallpaperVisibleInScreenCapture)
        _videoCacheBudgetMB = State(initialValue: Double(settings.videoCacheMaxBytesPerScreen) / Double(1024 * 1024))
        _audioResponseEnabled = State(initialValue: settings.audioResponseEnabled)
        _adaptiveFrameRateEnabled = State(initialValue: settings.adaptiveFrameRateEnabled)
        _weatherLocation = State(initialValue: settings.weatherLocation)
        _loginItemStatus = State(initialValue: Self.initialLoginItemStatus(for: page))
        _locationAuthorizationStatus = State(initialValue: Self.initialLocationAuthorizationStatus(for: page))
    }

    var body: some View {
        contentForPage
            .frame(minWidth: 500, minHeight: 400)
            .contentColumnBackground()
            .onAppear { refreshSystemStatusIndicators() }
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
                Button("Import", role: .destructive) { applyPendingImport() }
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
            .errorAlert("Export Failed", message: $exportErrorMessage)
            .errorAlert("Configuration Exported", message: $exportSkippedNotice)
            .errorAlert("Diagnostics Export Failed", message: $diagnosticsExportErrorMessage)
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
                guard page == .general else { return }
                if let reason = note.userInfo?["reason"] as? LoginItemFailure {
                    loginItemAlert = reason
                    loginItemStatusRefreshPending = false
                    loginItemStatus = SMAppService.mainApp.status
                    if startOnLogin {
                        startOnLogin = false
                    }
                }
            }
            .fileExporter(
                isPresented: $isPresentingExporter,
                document: exportDocument,
                contentType: ConfigurationBundle.contentType,
                defaultFilename: ConfigurationPorter.suggestedExportFileName()
            ) { result in
                let skippedCount = exportDocument?.unreadableSections.count ?? 0
                exportDocument = nil
                switch result {
                case .success:
                    Logger.info("Configuration export completed", category: .settings)
                    if skippedCount > 0 {
                        exportSkippedNotice = String(
                            localized: "\(skippedCount) sections weren't exported because their saved files are damaged.",
                            bundle: .appLanguage, locale: AppLanguagePreference.current.locale,
                            comment: "Export alert message: how many backup sections were left out because their saved files can't be read. xcstrings provides a pluralized variant."
                        )
                    }
                case let .failure(error):
                    exportErrorMessage = error.localizedDescription
                }
            }
            .fileImporter(
                isPresented: $isPresentingImporter,
                allowedContentTypes: [ConfigurationBundle.contentType],
                allowsMultipleSelection: false
            ) { result in
                handleImportResult(result)
            }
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
            .infoOverlay(item: $pendingBugReport) { report, close in
                AppLanguageScope(defaults: .appScoped()) {
                    ReportBugSheet(report: report, onDismiss: close)
                }
            }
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
            settingsForm {
                generalSection
            }
        case .performancePower:
            settingsForm {
                performanceSection
            }
        case .integrations:
            settingsForm {
                audioResponseSection
                weatherSection
            }
        case .backupRestore:
            settingsForm {
                backupSection
            }
        case .advanced:
            settingsForm {
                advancedSection
            }
            .confirmDestructive($pendingDestructive)
        case .about:
            aboutTab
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

    private static func initialLoginItemStatus(for page: GeneralSettingsPage) -> SMAppService.Status {
        guard page == .general else { return .notRegistered }
        return SMAppService.mainApp.status
    }

    private static func initialLocationAuthorizationStatus(for page: GeneralSettingsPage) -> CLAuthorizationStatus {
        guard page == .integrations else { return .notDetermined }
        return CLLocationManager().authorizationStatus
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
        pauseOnAppWindow = settings.pauseOnAppWindow
        pauseInLowPowerMode = settings.pauseInLowPowerMode
        applicationRules = settings.applicationPerformanceRules
        showInDock = settings.showInDock
        wallpaperVisibleInScreenCapture = settings.wallpaperVisibleInScreenCapture
        videoCacheBudgetMB = Double(settings.videoCacheMaxBytesPerScreen) / Double(1024 * 1024)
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
                pauseOnAppWindow: pauseOnAppWindow,
                pauseInLowPowerMode: pauseInLowPowerMode,
                applicationPerformanceRules: applicationRules,
                showInDock: showInDock,
                wallpaperVisibleInScreenCapture: wallpaperVisibleInScreenCapture,
                videoCacheMaxBytesPerScreen: Int(videoCacheBudgetMB) * 1024 * 1024,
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
