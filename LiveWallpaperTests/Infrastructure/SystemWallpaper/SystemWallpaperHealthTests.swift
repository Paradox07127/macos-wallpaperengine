import Foundation
@testable import LiveWallpaper
import Testing

@Suite("System wallpaper health")
struct SystemWallpaperHealthTests {
    @Test("Another app copy's provider is its own state, not a failure")
    func differentCopy() {
        let health = SystemWallpaperHealth.evaluate(status: .publishedNotSelected, providerIssue: .differentCopy, activeDisplayCount: 0)
        #expect(health == .otherCopyProvides)
    }

    @Test("Only displays on the selected-wallpaper tile count as following")
    func followingCountExcludesLegacyChoices() {
        let selected = SystemWallpaperManifest.selectedChoiceID
        var beat = SystemWallpaperHeartbeat(timestamp: Date(), activeChoiceID: selected, activeChoiceIDs: [selected, "legacy"],
                                            activeDisplayIDs: [1, 2, 3], selectedTileDisplayIDs: [1, 3])
        #expect(beat.followingDisplayCount == 2)
        beat.selectedTileDisplayIDs = nil
        #expect(beat.followingDisplayCount == 1, "an unnamed display still shows the tile")
        beat.activeChoiceIDs = ["legacy"]
        beat.activeChoiceID = "legacy"
        #expect(beat.followingDisplayCount == 0)
    }
}
