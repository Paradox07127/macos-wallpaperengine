import Foundation
import Testing

@Suite("Workshop connection setup — source contract")
struct WorkshopConnectionSetupSourceTests {
    @Test("While SteamCMD installs, uninstalls or is being located, the Settings setup routes wait")
    func steamSettingsHoldSetupWhileSteamCMDIsBusy() throws {
        let settings = try RepositoryRoot.source("LiveWallpaper/Views/Settings/WorkshopConnectionSetup.swift")
        #expect(
            settings.contains("isBusy: controller.isSteamCMDBusy"),
            "a locate that finishes mid-install reports SteamCMD missing although the install then succeeds"
        )
    }
}
