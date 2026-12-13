@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Settings page links")
struct SettingsPageLinkTests {
    private static let expected: [(SettingsCrossLink, SettingsNavigation, SettingsSearchAnchor)] = [
        (.weatherLocation, .integrations, .integrationsWeather),
        (.storageOverview, .storage, .storageDashboard),
        (.systemWallpaperStorage, .systemWallpaper, .systemWallpaperStorage),
        (.sceneResources, .workshopSetup, .workshopAssets),
    ]

    @Test("Following a link lands on its page and asks that page for the linked section")
    func followingLandsOnTargetSection() {
        #expect(Self.expected.map(\.0) == SettingsCrossLink.allCases)
        for (link, page, anchor) in Self.expected {
            let router = EditDeskRouter(initialNavigation: nil, initialAddWallpaperRequest: nil, isWorkshopAvailable: { true })
            router.openSettings(.overlays)
            router.settingsSearchText = "temperature"

            link.open(in: router)

            #expect(router.page == .settings)
            #expect(router.settingsSelection == page)
            #expect(router.pendingSettingsSearchAnchor == anchor)
            #expect(router.settingsSearchText.isEmpty)
        }
    }

    @Test("Each linked section is one its page scrolls to")
    func linkedSectionBelongsToItsPage() {
        for link in SettingsCrossLink.allCases {
            let item = SettingsNavigation.allItems.first { $0.destination == link.destination }
            let anchors = item?.searchTargets(capabilities: .pro.withWorkshopOnline()).map(\.anchor) ?? []
            #expect(anchors.contains(link.anchor), "\(link) points at a section \(link.destination) never scrolls to")
        }
    }

    @Test("Displays that share a name are numbered in list order; a unique name is left alone")
    func sharedDisplayNamesAreNumbered() {
        let names = DisplayPageLinks.distinctNames(["Studio Display", "Built-in Retina Display", "Studio Display"])
        #expect(names[1] == "Built-in Retina Display")
        #expect(names[0].hasPrefix("Studio Display") && names[0].contains("1") && !names[0].contains("2"))
        #expect(names[2].hasPrefix("Studio Display") && names[2].contains("2") && !names[2].contains("1"))
    }

    @Test("A link to a page the edition lacks is unavailable")
    func linkFollowsPageAvailability() {
        let lite = FeatureCatalog(capabilities: .lite)
        let pro = FeatureCatalog(capabilities: .pro.withWorkshopOnline())
        #expect(!SettingsCrossLink.storageOverview.isAvailable(in: lite))
        #expect(!SettingsCrossLink.sceneResources.isAvailable(in: lite))
        #expect(SettingsCrossLink.storageOverview.isAvailable(in: pro))
        #expect(SettingsCrossLink.sceneResources.isAvailable(in: pro))
        #expect(SettingsCrossLink.weatherLocation.isAvailable(in: lite))
    }
}
