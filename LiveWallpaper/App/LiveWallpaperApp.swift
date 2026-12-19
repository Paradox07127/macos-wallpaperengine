import SwiftUI
import AppKit
import LiveWallpaperCore

struct AppRuntimeOptions: Equatable {
    let isTesting: Bool

    var shouldRestoreSavedWallpapers: Bool { !isTesting }
    var shouldStartAutomation: Bool { !isTesting }
    var shouldShowOnboarding: Bool { !isTesting }

    init(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isXCTestLoaded: Bool = AppRuntimeOptions.isXCTestLoaded()
    ) {
        isTesting = arguments.contains("--ui-testing")
            || environment["LIVEWALLPAPER_TESTING"] == "1"
            || environment["XCTestConfigurationFilePath"] != nil
            || environment.keys.contains { $0.localizedCaseInsensitiveContains("XCTest") }
            || isXCTestLoaded
    }

    fileprivate static func isXCTestLoaded() -> Bool {
        NSClassFromString("XCTestCase") != nil
            || NSClassFromString("XCTest.XCTestCase") != nil
    }
}

struct AppStartupPlan: Equatable {
    /// CFBundleVersion of the last launch that opened a window on its own; absent until the first launch.
    static let startupWindowBuildKey = "loomscreen.startupWindowBuild.v1"

    let screenManagerOptions: ScreenManagerStartupOptions
    let showSettingsOnLaunch: Bool
    let startupWindowBuildToRecord: String?
    let skipsWallpaperRestore: Bool

    init(
        runtimeOptions: AppRuntimeOptions,
        skipsWallpaperRestore: Bool = false,
        startupWindowBuild: String? = nil,
        currentBuild: String? = nil
    ) {
        self.skipsWallpaperRestore = skipsWallpaperRestore
        let restoresSavedWallpapers = runtimeOptions.shouldRestoreSavedWallpapers && !skipsWallpaperRestore
        #if LITE_BUILD
        #if MAS_BUILD
        let capabilities = ProductCapabilities(
            sku: .lite,
            enabledFeatures: ProductCapabilities.lite.enabledFeatures.subtracting([.appleAerials, .lockScreenSnapshots])
        )
        #else
        let capabilities = ProductCapabilities.lite
        #endif
        screenManagerOptions = ScreenManagerStartupOptions(
            restoreSavedWallpapers: restoresSavedWallpapers,
            startAutomation: runtimeOptions.shouldStartAutomation && !skipsWallpaperRestore,
            startsInCrashRecovery: skipsWallpaperRestore,
            playsOpening: restoresSavedWallpapers,
            memoryPressureWatcher: SystemMemoryPressureWatcher.shared,
            seedsUserAbsenceAtLaunch: !runtimeOptions.isTesting,
            featureCatalog: FeatureCatalog(capabilities: capabilities),
            originReconciler: PreservingOriginReconciler()
        )
        #else
        let proCapabilities = ProductCapabilities.pro.withWorkshopOnline()
        screenManagerOptions = ScreenManagerStartupOptions(
            restoreSavedWallpapers: restoresSavedWallpapers,
            startAutomation: runtimeOptions.shouldStartAutomation && !skipsWallpaperRestore,
            startsInCrashRecovery: skipsWallpaperRestore,
            playsOpening: restoresSavedWallpapers,
            memoryPressureWatcher: SystemMemoryPressureWatcher.shared,
            seedsUserAbsenceAtLaunch: !runtimeOptions.isTesting,
            featureCatalog: FeatureCatalog(capabilities: proCapabilities)
        )
        #endif
        let opensStartupWindow = runtimeOptions.shouldShowOnboarding && startupWindowBuild != currentBuild
        showSettingsOnLaunch = opensStartupWindow
        startupWindowBuildToRecord = opensStartupWindow ? currentBuild : nil
    }
}

enum SettingsWindowMetrics {
    static let sidebarColumnWidth = DesignTokens.Sidebar.width
    static let sidebarColumnMaxWidth = DesignTokens.Sidebar.maxWidth
    static let editDeskDefaultContentSize = CGSize(width: 1280, height: 820)
    static let editDeskMinimumContentSize = CGSize(width: 1040, height: 700)
}

@MainActor
struct SettingsWindowHost {
    let manager: ScreenManager
    #if !MAS_BUILD
    let wallpaperExportService: WallpaperExportService
    #endif
    #if !LITE_BUILD
    let workshopDoctorService: SteamCMDDoctorService
    let workshopServices: WorkshopServices
    let workshopSetupController: WorkshopSetupController
    #endif

    func makeWindowController(
        initialNavigation: Navigation?,
        initialAddWallpaperRequest: EditDeskRouter.AddWallpaperRequest?,
        initialOnboardingRequested: Bool = false,
        // false = neither restores nor autosaves the frame the user left this window at.
        savesFrame: Bool = true,
        delegate: any NSWindowDelegate
    ) -> NSWindowController {
        let contentRect = NSRect(origin: .zero, size: SettingsWindowMetrics.editDeskDefaultContentSize)
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let window = EditDeskWindow(contentRect: contentRect, styleMask: styleMask, backing: .buffered, defer: false)
        window.contentMinSize = SettingsWindowMetrics.editDeskMinimumContentSize
        window.title = L10n.Window.settingsTitle
        window.setAccessibilityTitle(L10n.Window.settingsTitle)
        window.setAccessibilityIdentifier("LiveWallpaperSettingsWindow")
        window.sharingType = .readOnly
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = .clear
        // Non-opaque unconditionally: the Edit Desk decides per preference whether to paint a flat
        // canvas or let `.behindWindow` blur through, and flipping this on a live window is fiddly.
        window.isOpaque = false
        window.isMovableByWindowBackground = false
        let toolbar = NSToolbar(identifier: "LoomscreenEditDeskToolbar")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        // ARC owns the window through the controller; windowWillClose drops both so closing destroys the whole hierarchy instead of AppKit double-releasing it.
        window.isReleasedWhenClosed = false
        window.delegate = delegate
        // The saved frame has to land BEFORE the hosting view goes in.
        // center() is only the first-run fallback — a successful restore replaces it.
        let frameName = "LiveWallpaperEditDeskWindow"
        if savesFrame {
            window.setFrameAutosaveName(frameName)
        }
        if !savesFrame || !window.setFrameUsingName(frameName) {
            window.center()
        }
        window.contentView = hostingView(EditDeskRoot(
            initialNavigation: initialNavigation,
            initialAddWallpaperRequest: initialAddWallpaperRequest,
            initialOnboardingRequested: initialOnboardingRequested,
            menuUndo: window.menuUndo
        ))

        return NSWindowController(window: window)
    }

    private func hostingView(_ root: some View) -> NSView {
        let baseContentView = root
            .environment(manager)
            .environment(\.featureCatalog, manager.featureCatalog)
            #if !MAS_BUILD
            .environment(wallpaperExportService)
            #endif

        #if !LITE_BUILD
        let contentView = baseContentView
            .environment(workshopDoctorService)
            .environment(workshopServices)
            .environment(workshopSetupController)
            .appLanguageScoped(defaults: .appScoped())
        #else
        let contentView = baseContentView
            .appLanguageScoped(defaults: .appScoped())
        #endif
        return NSHostingView(rootView: contentView)
    }
}

@MainActor
@Observable
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) weak static var current: AppDelegate?
    var screenManager: ScreenManager?
    @ObservationIgnored var systemPrefersReducedResourceUsage = false {
        didSet { screenManager?.systemPrefersReducedResourceUsage = systemPrefersReducedResourceUsage }
    }

    @ObservationIgnored private let runtimeOptions = AppRuntimeOptions()
    @ObservationIgnored private var settingsWindowController: NSWindowController?
    #if DEBUG
    var settingsWindowControllerForTesting: NSWindowController? { settingsWindowController }
    #endif
    @ObservationIgnored private var settingsOwnsSystemMonitorLease = false
    @ObservationIgnored private var hasPendingReopen = false
    /// Both observers are written only on the main actor; `deinit` reads them after the last reference is gone.
    @ObservationIgnored nonisolated(unsafe) private var dockVisibilityObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var showOnboardingObserver: NSObjectProtocol?
    @ObservationIgnored private var globalShortcutManager: GlobalShortcutManager?
    @ObservationIgnored private let lifecycle = ApplicationLifecycleController()
    @ObservationIgnored private var startupCrashGuard: StartupCrashGuard?
    #if !MAS_BUILD
    @ObservationIgnored let wallpaperExportService = WallpaperExportService()
    @ObservationIgnored private var systemWallpaperSelection: SystemWallpaperSelectionCoordinator?
    #endif
    #if !LITE_BUILD
    @ObservationIgnored private let workshopDoctorService = SteamCMDDoctorService()
    @ObservationIgnored private let workshopServices = WorkshopServices()
    @ObservationIgnored private lazy var workshopSetupController = WorkshopSetupController(doctor: workshopDoctorService)
    #endif
    override init() {
        super.init()
        Self.current = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Logger.notice("Application starting — \(SystemSnapshot.launchBanner)", category: .startup)

        AppAppearance.stored(in: .appScoped()).apply()
        LiquidGlassPreference.shared.isEnabled = UserDefaults.appScoped().object(forKey: EditDeskPreferences.liquidGlass) as? Bool ?? true
        ClickOutsideEndsEditing.install()
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleQuitEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication)
        )
        if let hint = LogFileSink.shared.tailCommandHint {
            Logger.info("Tail the runtime log → \(hint)", category: .startup)
        }

        if runtimeOptions.shouldRestoreSavedWallpapers {
            let crashGuard = StartupCrashGuard(defaults: .appScoped(), threshold: 3)
            startupCrashGuard = crashGuard
            lifecycle.schedule(after: .seconds(30)) { crashGuard.markStable() }
        }
        let startupPlan = AppStartupPlan(
            runtimeOptions: runtimeOptions,
            skipsWallpaperRestore: startupCrashGuard?.beginLaunch() ?? false,
            startupWindowBuild: UserDefaults.appScoped().string(forKey: AppStartupPlan.startupWindowBuildKey),
            currentBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )

        #if !MAS_BUILD
        if !runtimeOptions.isTesting {
            wallpaperExportService.declareBundledProvider()
            wallpaperExportService.startObservingSharedRoot()
        }
        #endif

        #if !LITE_BUILD
        if !runtimeOptions.isTesting {
            lifecycle.schedule { [weak self] in
                guard let self, self.lifecycle.allowsWork else { return }
                // Reclaim package staging dirs before ScreenManager can restore
                // a scene and create a live provider with the same prefix.
                await WPEPackageSceneAssetProvider.sweepStaleStagingDirectoriesAtLaunch()
                completeApplicationStartup(startupPlan)
            }
            return
        }
        #endif
        completeApplicationStartup(startupPlan)
    }

    private func completeApplicationStartup(_ startupPlan: AppStartupPlan) {
        guard lifecycle.allowsWork, screenManager == nil else { return }
        // Wallpaper windows read this in their initializer, so it has to be set
        // before ScreenManager restores the saved wallpapers.
        WallpaperCapturePolicy.allowsScreenCapture =
            SettingsManager.shared.loadGlobalSettings().wallpaperVisibleInScreenCapture
        let manager = ScreenManager(startupOptions: startupPlan.screenManagerOptions)
        manager.systemPrefersReducedResourceUsage = systemPrefersReducedResourceUsage
        screenManager = manager
        OverlayController.shared.updateWallpaperControl(WallpaperControlBridge(manager: manager))
        #if !MAS_BUILD
        // A crash or force quit leaves the displays this app switched off dark; the system does not bring them back.
        lifecycle.schedule { [weak manager] in
            await manager?.displaySettings.restoreAll()
        }
        if !runtimeOptions.isTesting, #available(macOS 26.0, *) {
            let selection = SystemWallpaperSelectionCoordinator(service: wallpaperExportService)
            systemWallpaperSelection = selection
            manager.onWallpaperSelectionChange = { [weak selection] configuration, title in
                selection?.follow(configuration, title: title)
            }
            manager.notifyWallpaperSessionChanged()
        }
        #endif


        if manager.featureCatalog.isEnabled(.html) {
            HTMLWallpaperView.precompileTrackerRules()
        }

        if startupPlan.screenManagerOptions.restoreSavedWallpapers {
            lifecycle.schedule(after: .seconds(1)) { [weak manager] in
                manager?.pruneInvalidConfigurationsIfNeeded()
            }
        }

        #if !LITE_BUILD
        if !runtimeOptions.isTesting, manager.featureCatalog.isEnabled(.wpeImport) {
            WorkshopFolderImportCoordinator.shared.removeVanishedImport = WorkshopSavedRecords.removingImport { [weak manager] entry in
                manager?.removeWPEImport(
                    workshopID: entry.origin.workshopID, matchingImportedAt: entry.importedAt, recordingDeleteTombstone: false
                ) ?? false
            }
            WorkshopDownloadCoordinator.shared.afterSteamCMDRun = { [workshopDoctorService] in
                await WorkshopFolderImportCoordinator.shared.pruneSteamDeletedImports(using: workshopDoctorService)
            }
            lifecycle.schedule(after: .seconds(2)) {
                let keepIDs = WPESceneReachability.referencedWorkshopIDs()
                await WPEVideoTextureDiskCache.shared.collectOrphans(referencedWorkshopIDs: keepIDs)
            }
            lifecycle.schedule(after: .seconds(2)) { [weak manager] in
                manager?.supersedeLocalCopiesWithSteam()
            }
            lifecycle.schedule(after: .seconds(2)) { [workshopDoctorService] in
                await WorkshopFolderImportCoordinator.shared.ingestBoundLibraryDownloads(using: workshopDoctorService)
            }
            manager.observeWPEHistoryForSupersede()
        }
        #endif

        applyDockVisibility()
        observeDockVisibilityChanges()
        observeShowOnboardingRequests()

        #if DEBUG
        QAControlPlane.startIfEnabled(screenManager: manager)
        #endif

        if !runtimeOptions.isTesting,
           manager.featureCatalog.isEnabled(.globalShortcuts) {
            globalShortcutManager = GlobalShortcutManager(
                screenManager: manager,
                onOpenMainWindow: { [weak self] in
                    self?.showSettings()
                }
            )
            globalShortcutManager?.start()
        }

        if !runtimeOptions.isTesting {
            manager.reconcileMonitorOverlays()
        }

        Logger.notice("Application startup complete", category: .startup)

        if let build = startupPlan.startupWindowBuildToRecord {
            UserDefaults.appScoped().set(build, forKey: AppStartupPlan.startupWindowBuildKey)
        }
        if startupPlan.showSettingsOnLaunch {
            Logger.info("Scheduling settings window on launch", category: .startup)
            lifecycle.schedule(after: .milliseconds(150)) { [weak self] in
                self?.showSettings()
            }
        }
        consumePendingReopen(showSettingsOnLaunch: startupPlan.showSettingsOnLaunch)
        for command in pendingURLCommands {
            manager.perform(command)
        }
        pendingURLCommands = []
        if startupPlan.skipsWallpaperRestore {
            lifecycle.schedule { [weak self] in
                self?.presentWallpapersNotRestoredAlert()
            }
        }

        #if !LITE_BUILD
        if !runtimeOptions.isTesting {
            let audioResponseEnabled = SettingsManager.shared.loadGlobalSettings().audioResponseEnabled
            SystemAudioCaptureManager.shared.setEnabled(audioResponseEnabled)
        }

        #endif

        #if !LITE_BUILD
        if !runtimeOptions.isTesting,
           workshopDoctorService.hasBoundBinary,
           workshopDoctorService.workdirBookmarkData != nil {
            lifecycle.schedule(after: .seconds(3)) { [workshopDoctorService] in
                await workshopDoctorService.prepareAtLaunch()
                guard workshopDoctorService.workdirBookmarkData != nil,
                      UserDefaults.appScoped().bool(forKey: WorkshopEngineAssetsSection.checksUpdateAtLaunchKey),
                      WPEEngineAssetsInstaller.shared.hasManagedInstall else { return }
                WPEEngineAssetsInstaller.shared.checkForUpdate(using: workshopDoctorService)
            }
        }
        #endif

        #if !MAS_BUILD
        if !runtimeOptions.isTesting {
            SparkleUpdaterController.shared.start()
        }
        #endif
    }

    private func presentWallpapersNotRestoredAlert() {
        let alert = NSAlert()
        alert.messageText = String(
            localized: "Wallpapers were not restored",
            bundle: .appLanguage,
            comment: "Title of the alert shown at launch when saved wallpapers were not restored because the app kept quitting during startup."
        )
        alert.informativeText = String(
            localized: "Loomscreen quit unexpectedly several times in a row while starting, so it did not restore your wallpapers. Choose a wallpaper again from the library.",
            bundle: .appLanguage,
            comment: "Message of the alert shown at launch when saved wallpapers were not restored because the app kept quitting during startup."
        )
        alert.addButton(withTitle: String(
            localized: "OK",
            bundle: .appLanguage,
            comment: "Dismiss button on the alert shown at launch when saved wallpapers were not restored."
        ))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    deinit {
        if let observer = dockVisibilityObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = showOnboardingObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Dock Visibility

    private func applyDockVisibility() {
        guard lifecycle.allowsWork else { return }
        let showInDock = SettingsManager.shared.loadGlobalSettings().showInDock
        let policy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        NSApp.setActivationPolicy(policy)
    }

    private func observeDockVisibilityChanges() {
        guard lifecycle.allowsWork else { return }
        dockVisibilityObserver = NotificationCenter.default.addObserver(
            forName: .dockVisibilityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyDockVisibility()
            }
        }
    }

    private func observeShowOnboardingRequests() {
        guard lifecycle.allowsWork else { return }
        showOnboardingObserver = NotificationCenter.default.addObserver(
            forName: .showOnboarding,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.showSettings(restartsOnboarding: true)
            }
        }
    }

    private func removeLifecycleObservers() {
        if let observer = dockVisibilityObserver {
            NotificationCenter.default.removeObserver(observer)
            dockVisibilityObserver = nil
        }
        if let observer = showOnboardingObserver {
            NotificationCenter.default.removeObserver(observer)
            showOnboardingObserver = nil
        }
    }

    private func closeApplicationWindowsForTermination() {
        DesktopSettingsPanel.shared.close()
        releaseSettingsSystemMonitorLeaseIfNeeded()
        settingsWindowController?.window?.delegate = nil
        settingsWindowController?.close()
        settingsWindowController = nil
    }

    nonisolated func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    /// Not gated on the visible-windows flag: whether the status item's window counts toward it is undocumented, so gating could swallow every reopen; re-fronting is harmless.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        if screenManager == nil {
            // showSettings() is a silent no-op until startup assigns screenManager, and AppKit won't resend this reopen.
            hasPendingReopen = true
        } else {
            showSettings()
        }
        return false
    }

    private var pendingURLCommands: [WallpaperURLCommand] = []

    func application(_: NSApplication, open urls: [URL]) {
        for command in urls.compactMap(WallpaperURLCommand.init(url:)) {
            receive(command)
        }
    }

    @discardableResult
    func receive(_ command: WallpaperURLCommand) -> WallpaperURLCommand.Outcome? {
        guard let screenManager else {
            pendingURLCommands.append(command)
            return nil
        }
        return screenManager.perform(command)
    }

    func consumePendingReopen(showSettingsOnLaunch: Bool) {
        guard hasPendingReopen else { return }
        hasPendingReopen = false
        guard !showSettingsOnLaunch else { return }
        showSettings()
    }

    /// AppKit cancels `terminate:` while a window has a sheet up, and the keep-or-revert display alert is one.
    func quit() {
        guard let displaySettings = screenManager?.displaySettings, displaySettings.pendingConfirmation != nil else {
            NSApp.terminate(nil)
            return
        }
        Task {
            await displaySettings.revertPendingChange()
            // SwiftUI takes the alert down on a later update; 20 × 50 ms bounds the wait when another sheet stays up.
            var waits = 0
            while waits < 20, NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
                waits += 1
                try? await Task.sleep(for: .milliseconds(50))
            }
            // A run-loop timer: terminate waits for a reply sent from a MainActor task, which cannot run inside this one.
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
        }
    }

    /// Replaces AppKit's handler, which refuses the Dock's, a logout's or a script's quit while a sheet is up.
    @objc private func handleQuitEvent(_: NSAppleEventDescriptor, withReplyEvent _: NSAppleEventDescriptor) {
        quit()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch lifecycle.beginTermination() {
        case .wait:
            return .terminateLater
        case .terminateNow:
            return .terminateNow
        case .begin:
            break
        }

        startupCrashGuard?.markStable()
        globalShortcutManager?.stop()
        #if !MAS_BUILD
        systemWallpaperSelection?.stop()
        #endif
        globalShortcutManager = nil
        removeLifecycleObservers()
        closeApplicationWindowsForTermination()
        SystemMonitor.shared.shutdown()
        screenManager?.tearDownForTermination()
        let desktopPictureRestorer = DesktopPictureRestorer()
        for nsScreen in NSScreen.screens {
            desktopPictureRestorer.restoreOriginal(for: nsScreen)
        }
        #if !MAS_BUILD
        let displaySettings = screenManager?.displaySettings
        #endif
        #if DEBUG
        QAControlPlane.shutdown()
        #endif
        #if !LITE_BUILD
        WorkshopFolderImportCoordinator.shared.shutdown()
        SystemAudioCaptureManager.shared.shutdown()
        #endif

        Task { @MainActor [weak self] in
            let reply = { [weak self] in
                guard let self, self.lifecycle.markReplied() else { return }
                sender.reply(toApplicationShouldTerminate: true)
            }
            let watchdog = Task {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch is CancellationError {
                    return
                } catch {
                    return
                }
                Logger.error("Application termination exceeded its save/cleanup budget; pending work is not confirmed complete", category: .settings)
                reply()
            }

            #if !LITE_BUILD
            // A SteamCMD child outlives this process otherwise: it sits in its own process group inside an XPC service launchd reaps with SIGKILL.
            async let steamCMDTerminated: Void = SteamConnectorClient.terminateActiveSteamCMDForHostExit()
            #endif
            #if !MAS_BUILD
            // Displays switched off with app-only scope stay dark after this process exits.
            async let displaysRestored: Void? = displaySettings?.restoreAll()
            #endif
            await AppTerminationCoordinator.shutdownForApplication()
            #if !LITE_BUILD
            await steamCMDTerminated
            #endif
            #if !MAS_BUILD
            _ = await displaysRestored
            #endif
            watchdog.cancel()
            reply()
        }
        return .terminateLater
    }

    // MARK: - Settings Window

    func showSettings(
        initialScreenID: CGDirectDisplayID? = nil,
        initialSection: DetailSection? = nil,
        initialAddWallpaperRequest: EditDeskRouter.AddWallpaperRequest? = nil,
        opensGeneralSettings: Bool = false,
        restartsOnboarding: Bool = false
    ) {
        guard lifecycle.allowsWork, let manager = screenManager else { return }
        Logger.info("Settings window requested", category: .ui)

        if let controller = settingsWindowController {
            presentSettingsWindow(controller)
            Logger.info("Settings window reused", category: .ui)
            postSettingsWindowRequest(
                initialScreenID: initialScreenID,
                initialSection: initialSection,
                initialAddWallpaperRequest: initialAddWallpaperRequest,
                opensGeneralSettings: opensGeneralSettings,
                restartsOnboarding: restartsOnboarding
            )
            return
        }

        let initialNavigation: Navigation? = opensGeneralSettings ? .general : initialScreenID.map { .screen($0, section: initialSection) }
        let controller = makeSettingsWindowController(
            manager: manager,
            initialNavigation: initialNavigation,
            initialAddWallpaperRequest: initialAddWallpaperRequest,
            initialOnboardingRequested: restartsOnboarding
        )
        settingsWindowController = controller
        presentSettingsWindow(controller)
        Logger.info("Settings window shown", category: .ui)
    }

    private func makeSettingsWindowController(
        manager: ScreenManager,
        initialNavigation: Navigation?,
        initialAddWallpaperRequest: EditDeskRouter.AddWallpaperRequest?,
        initialOnboardingRequested: Bool
    ) -> NSWindowController {
        #if !LITE_BUILD
        let host = SettingsWindowHost(
            manager: manager,
            wallpaperExportService: wallpaperExportService,
            workshopDoctorService: workshopDoctorService,
            workshopServices: workshopServices,
            workshopSetupController: workshopSetupController
        )
        #elseif MAS_BUILD
        let host = SettingsWindowHost(manager: manager)
        #else
        let host = SettingsWindowHost(manager: manager, wallpaperExportService: wallpaperExportService)
        #endif
        return host.makeWindowController(
            initialNavigation: initialNavigation,
            initialAddWallpaperRequest: initialAddWallpaperRequest,
            initialOnboardingRequested: initialOnboardingRequested,
            delegate: self
        )
    }

    private func presentSettingsWindow(_ controller: NSWindowController) {
        guard let window = controller.window else { return }
        LocalImageCacheReclaimer.shared.windowDidOpen(window)
        if AppRuntimeOptions.isXCTestLoaded() {
            // A test host takes no focus and shows nothing, yet the window stays ordered in. AppKit keeps a
            // corner of a titled window on a display however far it is moved, so it is transparent as well.
            window.alphaValue = 0
            window.orderBack(nil)
            window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        } else {
            controller.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
        guard window.isVisible else { return }
        acquireSettingsSystemMonitorLeaseIfNeeded()
    }

    private func acquireSettingsSystemMonitorLeaseIfNeeded() {
        guard !settingsOwnsSystemMonitorLease,
              screenManager?.featureCatalog.isEnabled(.systemMonitor) == true else { return }
        settingsOwnsSystemMonitorLease = true
        SystemMonitor.shared.startMonitoring()
    }

    private func releaseSettingsSystemMonitorLeaseIfNeeded() {
        guard settingsOwnsSystemMonitorLease else { return }
        settingsOwnsSystemMonitorLease = false
        SystemMonitor.shared.stopMonitoring()
    }

    private func postSettingsWindowRequest(
        initialScreenID: CGDirectDisplayID?,
        initialSection: DetailSection?,
        initialAddWallpaperRequest: EditDeskRouter.AddWallpaperRequest?,
        opensGeneralSettings: Bool,
        restartsOnboarding: Bool
    ) {
        lifecycle.schedule { [weak self] in
            guard let self, self.lifecycle.allowsWork else { return }
            if restartsOnboarding {
                NotificationCenter.default.post(name: EditDeskRoot.restartOnboardingNotification, object: nil)
            }
            if opensGeneralSettings {
                NotificationCenter.default.post(name: .openGeneralSettings, object: nil)
            }
            if let id = initialScreenID {
                var userInfo: [String: Any] = ["screenID": id]
                userInfo["section"] = initialSection
                NotificationCenter.default.post(name: .selectScreenInSettings, object: nil, userInfo: userInfo)
            }
            if let request = initialAddWallpaperRequest {
                var userInfo: [String: Any] = ["kind": request.kind]
                if let targetDisplayID = request.targetDisplayID {
                    userInfo["screenID"] = targetDisplayID
                }
                NotificationCenter.default.post(name: .promptAddWallpaper, object: nil, userInfo: userInfo)
            }
        }
    }
}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else { return }
        LocalImageCacheReclaimer.shared.windowWillClose(closingWindow)

        if closingWindow == settingsWindowController?.window {
            releaseSettingsSystemMonitorLeaseIfNeeded()
            closingWindow.delegate = nil
            // Detach the hosting view before dropping the controller so SwiftUI onDisappear fires; a plain dealloc is not guaranteed to.
            closingWindow.contentView = nil
            settingsWindowController = nil
            Logger.info("Settings window destroyed on close", category: .ui)
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window == settingsWindowController?.window else { return }
        releaseSettingsSystemMonitorLeaseIfNeeded()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard lifecycle.allowsWork,
              let window = notification.object as? NSWindow,
              window == settingsWindowController?.window,
              window.isVisible else { return }
        acquireSettingsSystemMonitorLeaseIfNeeded()
    }

    /// nil leaves every other window the undo manager AppKit makes for it. NSWindow's `undo:`, `redo:` and
    /// their menu validation take the manager from here; they ignore an `undoManager` override on the window.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        (window as? EditDeskWindow)?.menuUndo
    }
}

private extension EnvironmentValues {
    var systemPrefersReducedResourceUsageWhereAvailable: Bool {
        if #available(macOS 27.0, *) {
            return systemPrefersReducedResourceUsage
        }
        return false
    }
}

@main
struct LiveWallpaperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @AppStorage(AppLanguagePreference.storageKey, store: .appScoped())
    private var appLanguageRawValue = AppLanguagePreference.system.rawValue
    @Environment(\.systemPrefersReducedResourceUsageWhereAvailable)
    private var systemPrefersReducedResourceUsage

    var body: some Scene {
        MenuBarExtra {
            menuBarBody
        } label: {
            let status = menuBarStatus
            Image(systemName: status.symbol)
                .accessibilityLabel(Text(verbatim: "\(BundleIdentity.productDisplayName), \(status.title)"))
                .help(Text(verbatim: status.title))
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(settingsMenuTitle) {
                    appDelegate.showSettings(opensGeneralSettings: true)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .appTermination) {
                Button(quitMenuTitle) { appDelegate.quit() }
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
        .onChange(of: systemPrefersReducedResourceUsage, initial: true) { _, prefers in
            appDelegate.systemPrefersReducedResourceUsage = prefers
        }
    }

    /// Commands live outside AppLanguageScope, so observe the same preference and resolve the existing catalog key.
    private var settingsMenuTitle: String {
        let language = AppLanguagePreference(rawValue: appLanguageRawValue) ?? .system
        return String(localized: "Settings", bundle: language.localizationBundle())
    }

    private var quitMenuTitle: String {
        let language = AppLanguagePreference(rawValue: appLanguageRawValue) ?? .system
        return String(localized: "Quit \(BundleIdentity.productDisplayName)", bundle: language.localizationBundle())
    }

    @ViewBuilder
    private var menuBarBody: some View {
        if let screenManager = appDelegate.screenManager {
            MenuBarContent(
                openSettings: { [appDelegate] in
                    appDelegate.showSettings(opensGeneralSettings: true)
                },
                openSettingsForScreen: { [appDelegate] id, section in
                    appDelegate.showSettings(initialScreenID: id, initialSection: section)
                },
                openHome: { [appDelegate] in
                    appDelegate.showSettings()
                },
                openSettingsAndAddWallpaper: { [appDelegate] screenID in
                    // The Edit Desk reads the type off the file it is handed; the target rides in
                    // the same request so it cannot land after the picker has already opened.
                    appDelegate.showSettings(
                        initialAddWallpaperRequest: .init(kind: "any", targetDisplayID: screenID)
                    )
                },
                quit: { [appDelegate] in appDelegate.quit() }
            )
            .environment(screenManager)
            .environment(\.featureCatalog, screenManager.featureCatalog)
            #if !MAS_BUILD
            .environment(appDelegate.wallpaperExportService)
            #endif
            .appLanguageScoped(defaults: .appScoped())
        } else {
            Text("Initializing…")
                .appLanguageScoped(defaults: .appScoped())
        }
    }

    private var menuBarStatus: MenuBarWallpaperStatus {
        guard let manager = appDelegate.screenManager else { return .notConfigured }
        let attempts = manager.screens.compactMap { manager.wallpaperLoads.attempt(for: $0) }
        return MenuBarWallpaperStatus.resolve(
            summaries: manager.wallpaperSessionSummaries,
            globallyEnabled: manager.wallpapersGloballyEnabled,
            hasFailedLoad: attempts.contains { $0.phase == .failed },
            hasPendingLoad: attempts.contains { $0.phase != .failed }
        )
    }
}
