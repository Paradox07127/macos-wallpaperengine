#if !LITE_BUILD
@testable import LiveWallpaper
import Testing

@Suite("Workshop tag taxonomy groups")
struct WorkshopTagTaxonomyTests {
    @Test("Each Steam tag lands in its facet, case-insensitively", arguments: [
        ("Scene", WorkshopTagTaxonomy.Group.type),
        ("Application", .type),
        ("web", .type),
        ("Everyone", .ageRating),
        ("Questionable", .ageRating),
        ("MATURE", .ageRating),
        ("Anime", .genre),
        ("1920 x 1080", .resolution),
        ("Preset", .category),
        ("Approved", .miscellaneous),
        ("Audio responsive", .miscellaneous),
        ("3D", .miscellaneous),
        ("Customizable", .miscellaneous),
        ("Puppet Warp", .miscellaneous),
        ("HDR", .miscellaneous),
        ("Media Integration", .miscellaneous),
        ("User Shortcut", .miscellaneous),
        ("Video Texture", .miscellaneous),
        ("asset pack", .miscellaneous),
        ("Script Type", .other),
        ("", .other),
    ])
    func group(tag: String, expected: WorkshopTagTaxonomy.Group) {
        #expect(WorkshopTagTaxonomy.group(for: tag) == expected)
    }
}
#endif
