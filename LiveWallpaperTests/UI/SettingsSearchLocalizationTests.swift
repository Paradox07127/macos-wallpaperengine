import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

/// Bundles are resolved explicitly rather than by flipping the process-wide app
/// language, which is global state shared with other suites.
@Suite("Settings search indexes every supported language")
struct SettingsSearchLocalizationTests {
    private static let languages = AppLanguagePreference.allCases.compactMap(\.localeIdentifier)

    private func bundle(for language: String) throws -> Bundle {
        let path = try #require(
            Bundle.main.path(forResource: language, ofType: "lproj"),
            "\(language).lproj missing from the app bundle"
        )
        return try #require(Bundle(path: path), "\(language).lproj is not a loadable bundle")
    }

    @Test("Every navigation title is searchable in its own language", arguments: languages)
    func titlesAreSearchableInEachLanguage(language: String) throws {
        let bundle = try bundle(for: language)

        for item in SettingsNavigation.allItems {
            let localizedTitle = item.title.localized(in: bundle)
            #expect(
                !localizedTitle.isEmpty,
                Comment(rawValue: "\(language): `\(item.title)` resolved to an empty string")
            )
            // One index carries every language, so this asserts cross-language search:
            // the zh title must be findable even when the app runs in English.
            let haystack = item.searchableText()
            #expect(
                haystack.localizedCaseInsensitiveContains(localizedTitle),
                Comment(rawValue: "\(language): searching `\(localizedTitle)` cannot find \(item.destination.rawValue)")
            )
        }
    }

    /// Several sections can share a row name (Volume, Frame Rate), so any section carrying
    /// the queried text in this language is a correct landing.
    @Test("Every indexed row name finds its own section", arguments: languages)
    func everyRowNameFindsItsSection(language: String) throws {
        let bundle = try bundle(for: language)
        let capabilities = ProductCapabilities.pro.withWorkshopOnline()

        // Only pages this OS offers: System Wallpaper needs macOS 26, and search never returns it before that.
        for item in SettingsNavigation.availableItems(capabilities: capabilities) {
            let targets = item.searchTargets(capabilities: capabilities)
            var sections: [(anchor: SettingsSearchAnchor?, names: [String])] = targets.map { ($0.anchor, [$0.label] + $0.rows) }
            sections.append((nil, item.rows))
            for section in sections {
                for name in section.names {
                    let query = name.localized(in: bundle)
                    let result = SettingsNavigation.filteredResults(matching: query, capabilities: capabilities)
                        .first { $0.destination == item.destination }
                    guard let result else {
                        Issue.record(Comment(rawValue: "\(language): `\(query)` (\(name)) finds no result on \(item.destination.rawValue)"))
                        continue
                    }
                    let sameName = targets.filter { target in
                        ([target.label] + target.rows).contains {
                            $0.localized(in: bundle).localizedCaseInsensitiveCompare(query) == .orderedSame
                        }
                    }
                    let expected: [SettingsSearchAnchor?] = section.anchor == nil ? [nil] : sameName.map(\.anchor)
                    #expect(
                        expected.contains(result.anchor),
                        Comment(rawValue: "\(language): `\(query)` (\(name)) lands on \(result.anchor?.rawValue ?? "the page"), not \(section.anchor?.rawValue ?? "the page")")
                    )
                }
            }
        }
    }
}
