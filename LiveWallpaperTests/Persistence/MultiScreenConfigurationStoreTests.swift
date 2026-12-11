import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Per-screen configuration store", .serialized)
@MainActor
struct MultiScreenConfigurationStoreTests {
    @Test("Removing a screen's configuration leaves siblings intact")
    func removingOneScreenConfigurationLeavesOthersIntact() {
        TestScratch.withCleanGlobalSettings {
            let store = WallpaperConfigurationStore()
            let primaryID: CGDirectDisplayID = 7007
            let secondaryID: CGDirectDisplayID = 8008
            store.save(ScreenConfiguration(screenID: primaryID, wallpaper: .html(source: .inline("<p>x</p>"), config: .default)))
            store.save(ScreenConfiguration(screenID: secondaryID, wallpaper: .html(source: .inline("<p>x</p>"), config: .default)))

            store.remove(for: primaryID)

            #expect(store.get(for: primaryID) == nil)
            #expect(store.get(for: secondaryID)?.screenID == secondaryID)
        }
    }
}
