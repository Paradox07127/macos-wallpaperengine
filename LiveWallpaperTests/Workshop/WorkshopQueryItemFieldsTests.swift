#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

/// The two browse paths rate in different units: keyed `vote_data.score` is
/// 0–1, the keyless page's `star_rating` is already 1–5.
@Suite("WorkshopRating")
struct WorkshopRatingTests {
    @Test("A vote sum that overflows saturates instead of trapping")
    func totalVotesSaturates() {
        #expect(WorkshopRating.score(0.5, votesUp: Int.max, votesDown: 1).totalVotes == Int.max)
    }
}

/// `URLComponents.queryItems` leaves `+` bare, and Steam reads a bare `+` in
/// a query string as a space; every Workshop URL has to encode it as `%2B`.
@Suite("Workshop URL encoding")
struct WorkshopURLEncodingTests {
    private static let key = "0123456789abcdef0123456789abcdef"

    @Test("A plus in the search text or a tag reaches Steam as %2B on every URL")
    func plusIsPercentEncodedEverywhere() throws {
        let request = WorkshopQueryRequest(sort: .search, searchText: "C++", requiredTags: ["A+B"])

        let keyed = try WorkshopQueryService.buildQueryFilesURL(for: request, apiKey: Self.key).absoluteString
        #expect(keyed.contains("search_text=C%2B%2B"))
        #expect(keyed.contains("requiredtags%5B0%5D=A%2BB"))
        #expect(!keyed.contains("+"))

        let userFiles = try WorkshopQueryService.buildUserFilesURL(
            for: WorkshopQueryRequest(sort: .lastUpdated, requiredTags: ["A+B"], creatorSteamID: "76561198000000001"),
            steamID: "76561198000000001",
            apiKey: Self.key
        ).absoluteString
        #expect(userFiles.contains("requiredtags%5B0%5D=A%2BB"))
        #expect(!userFiles.contains("+"))

        let browse = WorkshopPublicBrowseURL.url(for: request, appID: 431_960).absoluteString
        #expect(browse.contains("searchtext=C%2B%2B"))
        #expect(browse.contains("requiredtags%5B%5D=A%2BB"))
        #expect(!browse.contains("+"))

        let creator = WorkshopPublicBrowseURL.url(
            for: WorkshopQueryRequest(sort: .lastUpdated, requiredTags: ["A+B"], creatorSteamID: "76561198000000001"),
            appID: 431_960
        ).absoluteString
        #expect(creator.contains("requiredtags%5B%5D=A%2BB"))
        #expect(!creator.contains("+"))
    }
}

@Suite("WorkshopQueryItem fields")
struct WorkshopQueryItemFieldsTests {
    /// Expected values computed from the fixture's SSR payload `results[0]`.
    @Test("Keyless items map star_rating/total_votes to stars plus the same fields")
    func keylessItemFields() throws {
        let page = try WorkshopPublicBrowsePayload.page(
            fromHTML: WorkshopBrowseFixture.base(),
            matching: WorkshopPublicSearchSSRTests.fixtureRequest,
            appID: WorkshopQueryService.wallpaperEngineAppID
        )
        let first = try #require(page.items.first)
        #expect(first.id == 3_794_937_077)
        #expect(first.rating == .stars(5, totalVotes: 175))
        #expect(first.commentCount == 23)
        #expect(first.timeCreated == Date(timeIntervalSince1970: 1_788_435_379))
        #expect(first.requiredItemIDs == [])
        // The page carries star_rating -1 for unrated items: they become zero
        // stars ("no ratings yet"), never a negative count or a missing rating.
        let stars = page.items.compactMap { item -> Int? in
            guard case let .stars(value, _)? = item.rating else { return nil }
            return value
        }
        #expect(stars.count == page.items.count)
        #expect(stars.allSatisfy { $0 >= 0 })
        #expect(stars.contains(0))
    }
}
#endif
