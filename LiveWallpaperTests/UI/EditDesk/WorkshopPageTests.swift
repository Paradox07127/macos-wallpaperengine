import AppKit
import Foundation
#if !LITE_BUILD
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
#endif
import Testing


@Suite("Edit Desk workshop page — source contract")
struct WorkshopPageSourceTests {
    private static let page = "LiveWallpaper/Views/EditDesk/Workshop/WorkshopPage.swift"

    @Test("While SteamCMD installs, uninstalls or is being located, the Settings setup routes wait")
    func steamSettingsHoldSetupWhileSteamCMDIsBusy() throws {
        let settings = try RepositoryRoot.source("LiveWallpaper/Views/Settings/WorkshopConnectionSetup.swift")
        #expect(
            settings.contains("isBusy: controller.isSteamCMDBusy"),
            "a locate that finishes mid-install reports SteamCMD missing although the install then succeeds"
        )
    }

}
