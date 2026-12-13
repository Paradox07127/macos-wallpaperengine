@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Settings navigation")
struct NavigationTests {
    @Test("Localized frame-rate search reaches display defaults")
    func localizedFrameRateSearchReachesDisplayDefaults() {
        let items = SettingsNavigation.filteredResults(
            matching: "帧率",
            capabilities: .pro,
            includeWorkshopOnline: false
        )

        #expect(items.map(\.destination).contains(.displayDefaults))
    }

    @Test("Everyday Chinese words reach the section that holds their setting")
    func everydayChineseWordsReachTheirSection() {
        let cases: [(term: String, destination: SettingsNavigation, anchor: SettingsSearchAnchor?)] = [
            ("全屏", .performancePower, .performancePause),
            ("内存", .performancePower, .performancePause),
            ("备份", .backupRestore, nil),
        ]
        for searchCase in cases {
            let results = SettingsNavigation.filteredResults(matching: searchCase.term, capabilities: .pro)
            #expect(
                results.contains { $0.destination == searchCase.destination && $0.anchor == searchCase.anchor },
                "\"\(searchCase.term)\" lands on \(results.map { "\($0.destination.rawValue) [\($0.anchor?.rawValue ?? "page")]" })"
            )
        }
    }

    @Test("Lite search does not expose unavailable display default sections")
    func liteSearchDoesNotExposeUnavailableDisplayDefaultSections() {
        let sceneResults = SettingsNavigation.filteredResults(
            matching: "scene",
            capabilities: .lite,
            includeWorkshopOnline: false
        )

        #expect(!sceneResults.contains { $0.anchor == .displayDefaultsScene })
        #expect(!sceneResults.map(\.destination).contains(.displayDefaults))
    }

    @Test("Lite and App Store search never surfaces Pro-only vocabulary", arguments: ProOnlySearchCase.all)
    func liteAndAppStoreSearchHideProOnlyVocabulary(_ searchCase: ProOnlySearchCase) {
        let capabilities = searchCase.edition.capabilities
        let term = searchCase.term
        let holdsTerm = { (text: String) in text.localizedCaseInsensitiveContains(term) }

        AppLanguageOverride.with(.english) {
            let results = SettingsNavigation.filteredResults(matching: term, capabilities: capabilities)
                .filter { $0.destination != searchCase.liteDestination }
            for result in results {
                let names = result.item.searchTargets(capabilities: capabilities).flatMap { [$0.label] + $0.rows }
                let leakedNames = names.filter { $0.localizedInEveryLanguage.contains(where: holdsTerm) }
                #expect(!holdsTerm(result.title), "\(searchCase) lists the page \"\(result.title)\"")
                #expect(result.matchHint.map(holdsTerm) != true, "\(searchCase) hints \"\(result.matchHint ?? "")\" on \(result.title)")
                #expect(leakedNames.isEmpty, "\(searchCase) finds \(leakedNames) on \(result.title)")
            }
            #expect(
                results.isEmpty,
                "\(searchCase) lands on \(results.map { "\($0.title) [\($0.anchor?.rawValue ?? "page")] \($0.matchHint ?? "-")" })"
            )
        }
    }

    #if !LITE_BUILD
    @Test("A search that finds a folded diagnostics row opens the fold and leaves the privacy fold shut")
    func searchOpensFoldedDiagnostics() throws {
        let item = try #require(SettingsNavigation.allItems.first { $0.destination == .workshopSetup })
        let focus = try #require(item.searchFocus(matching: "Code signature", capabilities: .pro.withWorkshopOnline()))
        let marks = SettingsSearchMarks(rows: focus.rows)
        var diagnostics = WorkshopSettingsFold(anchor: .workshopDiagnostics)
        var legal = WorkshopSettingsFold(anchor: .workshopLegal)

        diagnostics.reveal(marks)
        legal.reveal(marks)

        #expect(focus.anchor == .workshopDiagnostics)
        #expect(diagnostics.isExpanded)
        #expect(!legal.isExpanded)
    }

    @Test("Every diagnostics row search can find is a probe row that marks itself under the same key")
    func diagnosticsSearchRowsAreProbeKeys() throws {
        let item = try #require(SettingsNavigation.allItems.first { $0.destination == .workshopSetup })
        let diagnostics = try #require(
            item.searchTargets(capabilities: .pro.withWorkshopOnline()).first { $0.anchor == .workshopDiagnostics }
        )
        #expect(diagnostics.rows == DoctorProbeKind.allCases.map(\.settingsSearchKey))
        for kind in DoctorProbeKind.allCases {
            #expect(kind.settingsSearchKey.localized(in: .appLanguage) == kind.displayName)
        }
    }

    @Test("A failed check opens the diagnostics fold until the user closes it, and again after the next run")
    func failureOpensDiagnosticsUntilClosed() {
        var fold = WorkshopSettingsFold(anchor: .workshopDiagnostics)
        fold.openForFailure(true)
        #expect(fold.isExpanded)

        fold.setByUser(false)
        fold.openForFailure(true)
        #expect(!fold.isExpanded)

        fold.recheck()
        fold.openForFailure(true)
        #expect(fold.isExpanded)
    }
    #endif
}

enum SearchEdition: String, Sendable {
    case lite
    case appStore

    var capabilities: ProductCapabilities {
        switch self {
        case .lite:
            .lite
        case .appStore:
            ProductCapabilities(
                sku: ProductCapabilities.lite.sku,
                enabledFeatures: ProductCapabilities.lite.enabledFeatures.subtracting([.appleAerials])
            )
        }
    }
}

struct ProOnlySearchCase: Sendable, CustomTestStringConvertible {
    let edition: SearchEdition
    let term: String

    var testDescription: String {
        "\(edition.rawValue) search for \"\(term)\""
    }

    /// The one page where the term names real Lite UI; the App Store edition drops that page under
    /// `MAS_BUILD`, which this Pro-hosted test cannot compile.
    var liteDestination: SettingsNavigation? {
        term == "system wallpaper" ? .systemWallpaper : nil
    }

    static let proOnlyTerms = [
        "Workshop", "Steam", "SteamCMD", "Wallpaper Engine",
        "scene", "scenes", "engine assets", "shader",
        "Steam Guard", "API key", "system wallpaper",
    ]

    static let all: [Self] = proOnlyTerms.map { Self(edition: .lite, term: $0) }
        + (proOnlyTerms + ["Aerials"]).map { Self(edition: .appStore, term: $0) }
}
