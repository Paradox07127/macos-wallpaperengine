import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Settings search lands on the row it found")
struct SettingsSearchFocusTests {
    private static let capabilities = ProductCapabilities.pro.withWorkshopOnline()

    private static func focus(_ page: SettingsNavigation, _ query: String) throws -> SettingsSearchFocus? {
        let item = try #require(SettingsNavigation.allItems.first { $0.destination == page })
        return item.searchFocus(matching: query, capabilities: capabilities)
    }

    @Test("The reviewed search lands on the Language row itself, in English and in Chinese")
    func languageLandsOnItsRow() throws {
        for query in ["Language", "语言"] {
            let focus = try Self.focus(.general, query)
            #expect(focus?.anchor == .generalLanguage, Comment(rawValue: query))
            #expect(focus?.rows == ["Language"], Comment(rawValue: query))
            #expect(focus?.scrollRow == "Language", Comment(rawValue: query))
        }
    }

    @Test(
        "A row moved into a neighboring section is found there and scrolled to",
        arguments: [
            (SettingsNavigation.performancePower, "Video preload (RAM)", SettingsSearchAnchor.performancePause),
            (.overlays, "Temperature", .overlaysAppearance),
            (.systemWallpaper, "Loop length", .systemWallpaperLiveScenes),
        ]
    )
    func movedRowLandsInItsNewSection(page: SettingsNavigation, row: String, section: SettingsSearchAnchor) throws {
        let focus = try Self.focus(page, row)
        #expect(focus?.anchor == section)
        #expect(focus?.rows == [row])
        #expect(focus?.scrollRow == row)
    }

    @Test("A name several sections share marks each of them and scrolls to the section, not to one of the rows")
    func sharedNameScrollsToTheSection() throws {
        let focus = try Self.focus(.displayDefaults, "Volume")
        #expect(focus?.anchor == .displayDefaultsVideo)
        #expect(focus?.rows == ["Volume"])
        #expect(focus?.scrollRow == nil)
    }
}
