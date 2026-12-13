import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@Suite("AppRuntimeOptions")
struct AppRuntimeOptionsTests {
    @Test("A crash-recovery launch starts no automation")
    func crashRecoveryLaunchStartsNoAutomation() {
        let options = AppRuntimeOptions(arguments: ["LiveWallpaper"], environment: [:], isXCTestLoaded: false)

        let normal = AppStartupPlan(runtimeOptions: options)
        #expect(normal.screenManagerOptions.startAutomation == true)
        #expect(normal.screenManagerOptions.startsInCrashRecovery == false)
        let recovery = AppStartupPlan(runtimeOptions: options, skipsWallpaperRestore: true)
        #expect(recovery.screenManagerOptions.restoreSavedWallpapers == false)
        #expect(recovery.screenManagerOptions.startAutomation == false)
        #expect(recovery.screenManagerOptions.startsInCrashRecovery == true)
    }

    @Test("UI testing argument disables live wallpaper startup")
    func uiTestingArgumentDisablesLiveWallpaperStartup() {
        let options = AppRuntimeOptions(
            arguments: ["LiveWallpaper", "--ui-testing"],
            environment: [:],
            isXCTestLoaded: false
        )

        #expect(options.shouldRestoreSavedWallpapers == false)
        #expect(options.shouldStartAutomation == false)
        #expect(options.shouldShowOnboarding == false)
    }

    @Test("XCTest host environment disables live wallpaper startup")
    func xctestEnvironmentDisablesLiveWallpaperStartup() {
        let options = AppRuntimeOptions(
            arguments: ["LiveWallpaper"],
            environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"],
            isXCTestLoaded: false
        )

        #expect(options.shouldRestoreSavedWallpapers == false)
        #expect(options.shouldStartAutomation == false)
        #expect(options.shouldShowOnboarding == false)
    }
}
