#if !LITE_BUILD
import AppKit
import LiveWallpaperCore
import SwiftUI

struct BrowseFilterRibbon: View {
    let viewModel: BrowseViewModel
    @Binding var showsLikes: Bool

    @State private var isFilterPanelExpanded = false
    @State private var filterRowsHeight: CGFloat = 240
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Cap on the chip area; beyond it the rows scroll internally rather than growing the ribbon unbounded — at narrow widths Genre wraps onto many rows that would otherwise overrun the layout.
    private static let maxRowsHeight: CGFloat = 240

    var body: some View {
        VStack(spacing: 0) {
            // The grid under the ribbon opens with its own `LibraryGrid.verticalPadding`, which makes up the rest of the gap.
            topRow
                .padding(.horizontal, DesignTokens.LibraryFilterBar.horizontalPadding)
                .padding(.top, DesignTokens.EditDesk.Spacing.filterRowInset)
                .padding(.bottom, DesignTokens.EditDesk.Spacing.filterRowToCards - DesignTokens.LibraryGrid.verticalPadding)

            if isFilterPanelExpanded {
                filterPanel
                    .disabled(controlsDisabled)
            }
        }
        .animation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.disclosure), value: isFilterPanelExpanded)
    }

    // MARK: - Top row

    private var topRow: some View {
        LibraryToolbarRow {
            WorkshopFiltersToggle(
                isExpanded: $isFilterPanelExpanded,
                activeFilterCount: viewModel.activeFilterCount,
                isDisabled: controlsDisabled
            )
            // Likes are local: this stays live while the Steam-backed controls are disabled.
            WorkshopLikedToggle(isOn: $showsLikes)
        } search: {
            searchField
        } sort: {
            sortMenu
        } actions: {
            EmptyView()
        }
    }

    private var sortMenu: some View {
        LibrarySortControl(label: Text(verbatim: sortLabel)) {
            ForEach(sortOptions) { option in
                if option == .mostPopular {
                    // Clicking the submenu's own title re-picks Most Popular with the last window.
                    Menu {
                        ForEach(WorkshopTimeFrame.allCases) { timeFrame in
                            Toggle(timeFrame.title, isOn: Binding(
                                get: { viewModel.preferredSort == .mostPopular && viewModel.preferredTimeFrame == timeFrame },
                                set: { _ in viewModel.updateTimeFrame(timeFrame) }
                            ))
                        }
                    } label: {
                        Text(verbatim: option.title)
                    } primaryAction: {
                        viewModel.updateSort(.mostPopular)
                    }
                } else {
                    Toggle(option.title, isOn: Binding(
                        get: { viewModel.preferredSort == option },
                        set: { _ in viewModel.updateSort(option) }
                    ))
                }
            }
        }
        .disabled(controlsDisabled)
        .help(Text("Sort criteria"))
        .accessibilityLabel(Text("Sort Order"))
    }

    // MARK: - Expanding filter panel

    private var filterPanel: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                    WorkshopFilterRow("Type") {
                        HStack(spacing: DesignTokens.Spacing.sm) {
                            ForEach(WorkshopContentTypeFilter.selectableCases) { type in
                                WorkshopFilterChip(
                                    title: Text(type.displayName),
                                    isSelected: viewModel.selectedTypes.contains(type),
                                    onIsolate: { viewModel.isolateType(type) }
                                ) {
                                    viewModel.toggleType(type)
                                }
                            }
                        }
                    }

                    WorkshopFilterRow("Maturity") {
                        HStack(spacing: DesignTokens.Spacing.sm) {
                            ForEach(WorkshopAgeRatingFilter.allCases) { rating in
                                WorkshopFilterChip(
                                    title: Text(verbatim: rating.displayName),
                                    isSelected: viewModel.selectedAgeRatings.contains(rating),
                                    onIsolate: { viewModel.isolateAgeRating(rating) }
                                ) {
                                    viewModel.toggleAgeRating(rating)
                                }
                            }
                        }
                    }

                    WorkshopFilterRow("Resolution") {
                        chipFlow {
                            ForEach(WorkshopResolutionFilter.selectableCases) { resolution in
                                WorkshopFilterChip(
                                    title: Text(verbatim: resolution.displayName),
                                    isSelected: viewModel.selectedResolutions.contains(resolution),
                                    onIsolate: { viewModel.isolateResolution(resolution) }
                                ) {
                                    viewModel.toggleResolution(resolution)
                                }
                            }
                        }
                    }

                    WorkshopFilterRow("Genre") {
                        chipFlow {
                            ForEach(WorkshopGenre.allTags, id: \.self) { tag in
                                WorkshopFilterChip(
                                    title: Text(verbatim: WorkshopTagLocalization.displayName(tag)),
                                    isSelected: viewModel.selectedGenres.contains(tag),
                                    onIsolate: { viewModel.isolateGenre(tag) }
                                ) {
                                    viewModel.toggleGenre(tag)
                                }
                            }
                        }
                    }

                    WorkshopFilterRow("Miscellaneous") {
                        chipFlow {
                            ForEach(WorkshopMiscellaneousFilter.allTags, id: \.self) { tag in
                                WorkshopFilterChip(
                                    title: Text(verbatim: WorkshopTagLocalization.displayName(tag)),
                                    isSelected: viewModel.selectedMiscellaneous.contains(tag),
                                    isOptIn: true
                                ) {
                                    viewModel.toggleMiscellaneous(tag)
                                }
                            }
                        }
                    }
                }
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: FilterRowsHeightKey.self, value: geo.size.height)
                    }
                )
            }
            .frame(height: min(filterRowsHeight, Self.maxRowsHeight))
            .onPreferenceChange(FilterRowsHeightKey.self) { filterRowsHeight = $0 }

            if viewModel.activeFilterCount > 0 {
                Button("Clear filters") { viewModel.resetFilters() }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .padding(.leading, WorkshopFilterLayout.labelWidth + DesignTokens.Spacing.sm)
            }
        }
        .padding(.horizontal, DesignTokens.LibraryFilterBar.horizontalPadding)
        .padding(.bottom, DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
    }

    private func chipFlow(@ViewBuilder content: () -> some View) -> some View {
        WorkshopChipFlow(spacing: DesignTokens.Spacing.sm, lineSpacing: DesignTokens.Spacing.sm) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Search / refresh / status

    private var searchField: some View {
        LibrarySearchField(
            text: Binding(
                get: { viewModel.searchInput },
                set: { viewModel.searchInput = $0 }
            ),
            prompt: "Search the Workshop",
            isDisabled: controlsDisabled,
            onSubmit: { Task { await viewModel.submitSearch() } },
            onClear: { Task { await viewModel.clearSearch() } }
        )
    }

    // MARK: - Helpers

    private var controlsDisabled: Bool {
        viewModel.isRateLimited
    }

    // MARK: - Sort / time frame options

    private static let browseSortOptions: [WorkshopSortMode] = [
        .mostPopular, .topRated, .newest, .lastUpdated, .mostSubscribed,
    ]

    /// Relevance only ranks against a search text. Trimmed like the request layer:
    /// whitespace-only input would show "Relevance" over a Top Rated query.
    private var sortOptions: [WorkshopSortMode] {
        viewModel.searchInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.browseSortOptions
            : Self.browseSortOptions + [.search]
    }

    private var sortLabel: String {
        let sort = viewModel.preferredSort
        return sort == .mostPopular ? "\(sort.title) · \(viewModel.preferredTimeFrame.title)" : sort.title
    }
}

extension WorkshopSortMode {
    var title: String {
        switch self {
        case .mostPopular: String(localized: "Most Popular", bundle: .appLanguage, comment: "Workshop sort (Steam's Workshop_BrowseSort_MostPopular).")
        case .topRated: String(localized: "Top Rated All Time", bundle: .appLanguage, comment: "Workshop sort (Steam's Workshop_BrowseSort_TopRated).")
        case .newest: String(localized: "Most Recent", bundle: .appLanguage, comment: "Workshop sort (Steam's Workshop_BrowseSort_MostRecent).")
        case .lastUpdated: String(localized: "Last Updated", bundle: .appLanguage, comment: "Workshop sort (Steam's Workshop_BrowseSort_LastUpdated).")
        case .mostSubscribed: String(localized: "Total Unique Subscribers", bundle: .appLanguage, comment: "Workshop sort (Steam's Workshop_BrowseSort_TotalUniqueSubscribers).")
        case .search: String(localized: "Search Relevance", bundle: .appLanguage, comment: "Workshop sort offered while a search text is typed (Steam's Workshop_BrowseSort_SearchRelevance).")
        }
    }
}

extension WorkshopSearchTextTarget {
    var title: String {
        switch self {
        case .all: String(localized: "Title & Description", bundle: .appLanguage, comment: "Workshop search target: full text (Steam's Workshop_SearchTarget_All).")
        case .titleOnly: String(localized: "Title Only", bundle: .appLanguage, comment: "Workshop search target (Steam's Workshop_SearchTarget_Title).")
        case .descriptionOnly: String(localized: "Description Only", bundle: .appLanguage, comment: "Workshop search target (Steam's Workshop_SearchTarget_Description).")
        }
    }
}

extension WorkshopTimeFrame {
    var title: String {
        switch self {
        case .today: String(localized: "Today", bundle: .appLanguage, comment: "Workshop Most Popular window (Steam's SharedFiles_Browse_Trend_Option_Today).")
        case .oneWeek: String(localized: "One Week", bundle: .appLanguage, comment: "Workshop Most Popular window (Steam's SharedFiles_Browse_Trend_Option_Week).")
        case .thirtyDays: String(localized: "Thirty Days", bundle: .appLanguage, comment: "Workshop Most Popular window (Steam's SharedFiles_Browse_Trend_Option_Month).")
        case .threeMonths: String(localized: "Three Months", bundle: .appLanguage, comment: "Workshop Most Popular window (Steam's SharedFiles_Browse_Trend_Option_ThreeMonths).")
        case .sixMonths: String(localized: "Six Months", bundle: .appLanguage, comment: "Workshop Most Popular window (Steam's SharedFiles_Browse_Trend_Option_SixMonths).")
        case .oneYear: String(localized: "One Year", bundle: .appLanguage, comment: "Workshop Most Popular window (Steam's SharedFiles_Browse_Trend_Option_OneYear).")
        case .allTime: String(localized: "All Time", bundle: .appLanguage, comment: "Workshop time menu: switches Most Popular to Top Rated (Steam's SharedFiles_Browse_Trend_Option_AllTime).")
        }
    }
}

/// Filter chip in the *deselect-to-hide* model: every option is selected (shown) by default, and tapping a chip deselects it to exclude that tag.
struct WorkshopFilterChip: View {
    let title: Text
    let isSelected: Bool
    /// Option-click: collapse the category to just this option. `nil` disables
    /// the shortcut (and its hint).
    var onIsolate: (() -> Void)?
    /// Opt-in rows (Miscellaneous) start with nothing selected, so an
    /// unselected chip is "off", not "hidden": no strike-through, no dimming.
    var isOptIn = false
    let action: () -> Void

    var body: some View {
        Button {
            if let onIsolate, NSEvent.modifierFlags.contains(.option) {
                onIsolate()
            } else {
                action()
            }
        } label: {
            HStack(spacing: 5) {
                title
                    .lineLimit(1)
                    .strikethrough(!isSelected && !isOptIn, color: .secondary)
            }
            .font(DesignTokens.Typography.caption)
            .foregroundStyle(DesignTokens.Colors.textPrimary)
            .opacity(isSelected || isOptIn ? 1 : 0.5)
            .padding(.horizontal, 10)
            .frame(minHeight: DesignTokens.LibraryFilterBar.controlHeight)
            .filterChipBackground(isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .help(onIsolate != nil
            ? Text("Click to show/hide · Option-click to show only this")
            : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(isOptIn ? (isSelected ? Text("On") : Text("Off")) : (isSelected ? Text("Shown") : Text("Hidden")))
    }
}

private struct FilterRowsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat {
        0
    }

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

#endif
