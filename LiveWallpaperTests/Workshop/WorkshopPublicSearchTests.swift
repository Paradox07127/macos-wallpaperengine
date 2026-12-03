#if !LITE_BUILD
import Foundation
import Testing
@testable import LiveWallpaper

@Suite("Workshop keyless public search")
struct WorkshopPublicSearchTests {
    @Test("Navigation is limited to Valve's community host over https")
    func navigationAllowListRejectsEverythingElse() {
        #expect(WorkshopPublicNavigationPolicy.allows(URL(string: "https://steamcommunity.com/workshop/browse/?appid=431960")))
        #expect(WorkshopPublicNavigationPolicy.allows(URL(string: "https://cdn.steamcommunity.com/x.css")))
        #expect(!WorkshopPublicNavigationPolicy.allows(URL(string: "http://steamcommunity.com/workshop/browse/")))
        #expect(!WorkshopPublicNavigationPolicy.allows(URL(string: "https://steamcommunity.com.evil.example/workshop/browse/")))
        #expect(!WorkshopPublicNavigationPolicy.allows(URL(string: "https://example.com/")))
    }

    @Test("Detail links off the community host contribute no ids")
    func offHostDetailLinksAreDropped() {
        let hrefs = [
            "https://steamcommunity.com/sharedfiles/filedetails/?id=2489045207",
            "https://evil.example/sharedfiles/filedetails/?id=9999999999",
            "https://steamcommunity.com.evil.example/sharedfiles/filedetails/?id=8888888888"
        ]

        #expect(WorkshopPublicIDExtractor.publishedFileIDs(fromHrefs: hrefs) == [2_489_045_207])
    }

    // MARK: - HTML harvesting

    private static let browseHTMLFragment = """
    <div class="workshopBrowseItems">
    <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=2489045207&amp;searchtext=" class="item_link">
    <div class="workshopItemPreviewHolder"></div></a>
    <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=2489045207&amp;searchtext=" class="workshopItemTitle">Neon City</a>
    <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3789134978&amp;searchtext=" class="workshopItemTitle">Rainy Alley</a>
    <a href="https://evil.example/sharedfiles/filedetails/?id=9999999999">author link</a>
    <a href="https://steamcommunity.com.evil.example/sharedfiles/filedetails/?id=8888888888">look-alike</a>
    <a href="https://steamcommunity.com/workshop/browse/?appid=431960">Back</a>
    </div>
    """

    @Test("Result ids come straight out of the served HTML, de-duplicated and host-filtered")
    func htmlYieldsOrderedUniqueOnHostIDs() {
        #expect(
            WorkshopPublicIDExtractor.publishedFileIDs(fromHTML: Self.browseHTMLFragment)
                == [2_489_045_207, 3_789_134_978]
        )
    }

    // MARK: - Paging

    /// A full page is not always 30, so counting ids against `itemsPerPage` would end browsing early;
    /// only an empty page ends it.
    @Test("A short-but-non-empty page still offers the next one")
    func shortPageStillHasANextPage() {
        #expect(WorkshopPublicSearchSource.nextCursor(after: 2, idCount: 29) == "3")
        #expect(WorkshopPublicSearchSource.nextCursor(after: 7, idCount: 0) == nil)
    }
}
#endif
