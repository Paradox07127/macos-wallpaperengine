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

    @Test("A group switch is off unless every badge in it is on, and turning it on enables them all")
    func groupSwitchReadsAndWritesEveryMemberKey() throws {
        let suiteName = "CardBadgeGroupToggleTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: CardBadgeSettings.showsInLibrary)
        defaults.set(true, forKey: CardBadgeSettings.showsUpdate)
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
