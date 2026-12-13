#if !LITE_BUILD
import Foundation

enum WorkshopTagTaxonomy {
    /// Declaration order is the page's display order.
    enum Group: CaseIterable, Equatable {
        case type
        case ageRating
        case genre
        case resolution
        case category
        case miscellaneous
        /// Not a wallpaper facet: Asset Type / Asset Genre / Script Type tags,
        /// and anything Steam adds later.
        case other
    }

    struct GroupedTags: Equatable {
        let group: Group
        let tags: [String]
    }

    private static let table: [String: Group] = {
        var map: [String: Group] = [:]
        func add(_ tags: [String], _ group: Group) {
            for tag in tags {
                map[tag.lowercased()] = group
            }
        }
        add(WorkshopContentTypeFilter.allCases.map(\.tag) + ["Application"], .type)
        add(WorkshopAgeRatingFilter.allCases.map(\.tag), .ageRating)
        add(WorkshopGenre.allTags, .genre)
        add(WorkshopResolutionFilter.allCases.flatMap(\.tags), .resolution)
        add(["Wallpaper", "Preset", "Asset"], .category)
        add(WorkshopMiscellaneousFilter.allTags + ["Asset Pack"], .miscellaneous)
        return map
    }()

    static func group(for tag: String) -> Group {
        table[tag.lowercased()] ?? .other
    }

    static func grouped(tags: [String]) -> [GroupedTags] {
        Group.allCases.compactMap { group in
            let matching = tags.filter { self.group(for: $0) == group }
            return matching.isEmpty ? nil : GroupedTags(group: group, tags: matching)
        }
    }
}
#endif
