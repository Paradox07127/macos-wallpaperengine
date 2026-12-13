import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@MainActor
@Suite("Card badge group toggles")
struct CardBadgeGroupToggleTests {
    private static func storage(_ key: String, in defaults: UserDefaults) -> Binding<Bool> {
        AppStorage(wrappedValue: true, key, store: defaults).projectedValue
    }

    @Test("A group switch reads on while any of its badges still shows, and one click off hides them all")
    func partlyShownGroupReadsOnAndTurnsOffInOneClick() throws {
        let suiteName = "CardBadgeGroupToggleTests.\(#function)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: CardBadgeSettings.showsRating)
        defaults.set(false, forKey: CardBadgeSettings.showsResolution)
        let info = CardBadgeGroupToggle.binding([
            Self.storage(CardBadgeSettings.showsRating, in: defaults),
            Self.storage(CardBadgeSettings.showsResolution, in: defaults),
        ])
        #expect(info.wrappedValue)

        info.wrappedValue = false
        #expect(!defaults.bool(forKey: CardBadgeSettings.showsRating))
        #expect(!defaults.bool(forKey: CardBadgeSettings.showsResolution))
        #expect(!info.wrappedValue)
    }

    @Test("Turning a group switch on enables every badge in it, and off disables them all")
    func groupSwitchReadsAndWritesEveryMemberKey() throws {
        let suiteName = "CardBadgeGroupToggleTests.\(#function)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(false, forKey: CardBadgeSettings.showsInLibrary)
        defaults.set(false, forKey: CardBadgeSettings.showsUpdate)
        defaults.set(false, forKey: CardBadgeSettings.showsInUse)
        let status = CardBadgeGroupToggle.binding([
            Self.storage(CardBadgeSettings.showsInLibrary, in: defaults),
            Self.storage(CardBadgeSettings.showsUpdate, in: defaults),
            Self.storage(CardBadgeSettings.showsInUse, in: defaults),
        ])
        #expect(!status.wrappedValue)

        status.wrappedValue = true
        #expect(defaults.bool(forKey: CardBadgeSettings.showsInLibrary))
        #expect(defaults.bool(forKey: CardBadgeSettings.showsUpdate))
        #expect(defaults.bool(forKey: CardBadgeSettings.showsInUse))
        #expect(status.wrappedValue)

        status.wrappedValue = false
        #expect(!defaults.bool(forKey: CardBadgeSettings.showsInLibrary))
        #expect(!defaults.bool(forKey: CardBadgeSettings.showsInUse))
    }
}
