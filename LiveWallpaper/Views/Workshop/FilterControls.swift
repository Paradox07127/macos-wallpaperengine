#if !LITE_BUILD
import LiveWallpaperCore
import SwiftUI

enum WorkshopFilterLayout {
    /// Wide enough for category names at the shared section-title size.
    static let labelWidth: CGFloat = 120
}

struct WorkshopLikedToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        GlassIconButton(isOn ? "heart.fill" : "heart", tint: isOn ? DesignTokens.Colors.like : nil) {
            isOn.toggle()
        }
        .help(Text("Show only wallpapers you liked"))
        .accessibilityLabel(Text("Liked"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Top-aligned so the label stays put when chips wrap onto several lines.
struct WorkshopFilterRow<Content: View>: View {
    private let title: LocalizedStringKey
    private let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
            Text(title)
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: WorkshopFilterLayout.labelWidth, alignment: .leading)
                // Centred on the first line of chips.
                .frame(minHeight: DesignTokens.LibraryFilterBar.controlHeight)
            content
        }
    }
}

enum WorkshopFilterMath {
    /// A category narrows results only when a non-empty proper subset is
    /// selected (selecting all — or none — means "no filter").
    static func isNarrowing<T>(_ selected: Set<T>, total: Int) -> Bool {
        !selected.isEmpty && selected.count < total
    }

    static func activeFilterCount(
        types: Set<WorkshopContentTypeFilter>,
        ageRatings: Set<WorkshopAgeRatingFilter>,
        resolutions: Set<WorkshopResolutionFilter>,
        genres: Set<String>,
        miscellaneous: Set<String>
    ) -> Int {
        [
            !miscellaneous.isEmpty,
            isNarrowing(types, total: WorkshopContentTypeFilter.selectableCases.count),
            // Turning on Questionable or Mature only adds items; dropping Everyone hides them.
            !ageRatings.contains(.everyone),
            isNarrowing(resolutions, total: WorkshopResolutionFilter.selectableCases.count),
            isNarrowing(genres, total: WorkshopGenre.allTags.count),
        ].filter(\.self).count
    }
}
#endif
