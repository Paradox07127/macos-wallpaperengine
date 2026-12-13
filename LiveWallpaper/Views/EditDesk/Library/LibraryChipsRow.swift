import LiveWallpaperCore
import SwiftUI

struct LibraryChipsRow: View {
    let sources: [SavedLibraryModel.Filter.Source]
    @Binding var filter: SavedLibraryModel.Filter
    @Binding var isFilterPanelExpanded: Bool
    @Binding var searchText: String
    let searchPrompt: LocalizedStringKey
    let searchShortPrompt: LocalizedStringKey
    /// The search follows the shelf/library state without invalidating the whole toolbar each frame.
    let stage: EditDeskStageModel
    @Binding var sort: SavedLibraryModel.Sort
    let onImport: () -> Void
    var showsAerialsControls = false
    var isPicking: Binding<Bool>?

    static let filterPanelHeight = DesignTokens.Spacing.sm + DesignTokens.LibraryFilterBar.controlHeight

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            LibraryToolbarRow {
                FiltersToggle(isExpanded: $isFilterPanelExpanded, activeCount: filter.activeCount)
                    .pageGuideTarget(.libraryFilters)
            } search: {
                AdaptiveLibrarySearch(text: $searchText, prompt: searchPrompt, shortPrompt: searchShortPrompt, stage: stage)
            } sort: {
                LibrarySortMenu(sort: $sort)
                    .id(stage.snappedIndex)
            } actions: {
                #if !MAS_BUILD
                if showsAerialsControls {
                    AerialsSourceControls()
                }
                #endif
                if let isPicking {
                    Button(isPicking.wrappedValue ? "Done" : "Select") { isPicking.wrappedValue.toggle() }
                        .font(DesignTokens.EditDesk.Typography.body)
                        .adaptiveGlassButton(isPicking.wrappedValue ? .prominent : .regular, shape: .capsule, size: .large)
                        .atlasRole("LibrarySelectToggle")
                }
                importButton
            }
            if isFilterPanelExpanded {
                filterPanel
                    .foldTransition()
            }
        }
    }

    private var filterPanel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                ForEach(sources, id: \.self) { source in
                    FilterChip(title: Text(Self.sourceTitle(source)), isSelected: filter.sources.contains(source)) {
                        filter.sources.formSymmetricDifference([source])
                    }
                    .atlasRole("LibraryFilterChip", label: "\(source)")
                }
                groupDivider
                FilterChip(title: Text("Bookmarks"), isSelected: filter.bookmarksOnly) { filter.bookmarksOnly.toggle() }
                    .atlasRole("LibraryFilterChip", label: "bookmarks")
                FilterChip(title: Text("Recent"), isSelected: filter.recentOnly) { filter.recentOnly.toggle() }
                    .atlasRole("LibraryFilterChip", label: "recent")
                #if !LITE_BUILD
                groupDivider
                FilterChip(title: Text("Needs Update"), isSelected: filter.needsUpdate) { filter.needsUpdate.toggle() }
                    .atlasRole("LibraryFilterChip", label: "needsUpdate")
                FilterChip(title: Text("Can't Run"), isSelected: filter.cantRun) { filter.cantRun.toggle() }
                    .atlasRole("LibraryFilterChip", label: "cantRun")
                groupDivider
                ForEach(InstalledStorageKind.allCases) { kind in
                    FilterChip(title: Text(verbatim: kind.title), isSelected: filter.storage.contains(kind)) {
                        filter.storage.formSymmetricDifference([kind])
                    }
                    .atlasRole("LibraryFilterChip", label: kind.rawValue)
                }
                #endif
                groupDivider
                FilterResetButton("Reset") { filter = SavedLibraryModel.Filter() }
            }
        }
    }

    private var groupDivider: some View {
        Divider().frame(height: DesignTokens.Spacing.lg)
    }

    private var importButton: some View {
        GlassIconButton("plus", size: .large, action: onImport)
            .help(Text("Add to Library"))
            .accessibilityLabel(Text("Add to Library"))
    }

    static func sortTitle(_ sort: SavedLibraryModel.Sort) -> LocalizedStringKey {
        switch sort {
        case .recentlyUsed: "Recently Used"
        case .dateAdded: "Date Added"
        case .name: "Name"
        case .type: "Type"
        case .size: "Size"
        }
    }

    private static func sourceTitle(_ source: SavedLibraryModel.Filter.Source) -> LocalizedStringKey {
        switch source {
        case .steam: "Steam"
        case .local: "Local"
        #if !MAS_BUILD
        case .aerials: "Aerials"
        #endif
        }
    }
}

struct LibrarySortMenu: View {
    @Binding var sort: SavedLibraryModel.Sort

    var body: some View {
        LibrarySortControl(label: Text(LibraryChipsRow.sortTitle(sort))) {
            Picker("Sort", selection: $sort) {
                ForEach(SavedLibraryModel.Sort.allCases, id: \.self) { order in
                    Text(LibraryChipsRow.sortTitle(order)).tag(order)
                }
            }
            .labelsHidden()
            .pickerStyle(.inline)
        }
    }
}

/// A row control that fades in only as the row crosses from the shelf to the library. It stays laid out
struct LibraryOnlyControl<Content: View>: View {
    let stage: EditDeskStageModel
    @ViewBuilder let content: Content

    var body: some View {
        let opacity = HomeHints.ramp(stage.progress, from: StageGeometry.chipRowSwitchProgress, to: StageGeometry.libraryHandoffProgress)
        content
            .opacity(opacity)
            .allowsHitTesting(opacity > ShelfChromeRide.interactiveOpacity)
            .accessibilityHidden(opacity <= ShelfChromeRide.interactiveOpacity)
    }
}

/// Search stays compact on the shelf and in narrow library windows. An active query or edit is
/// always visible, so resizing cannot leave a hidden filter or take the field away while typing.
struct AdaptiveLibrarySearch: View {
    @Binding var text: String
    let prompt: LocalizedStringKey
    let shortPrompt: LocalizedStringKey
    let stage: EditDeskStageModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var requested = false
    @FocusState private var focused: Bool

    private var isExpanded: Bool {
        requested || focused || !text.isEmpty
            || (stage.snappedIndex == 2 && stage.stageSize.width >= StageGeometry.designWindow.width)
    }

    var body: some View {
        Group {
            if isExpanded {
                LibrarySearchField(text: $text, prompt: prompt, shortPrompt: shortPrompt,
                                   showsFocusRing: true, focus: $focused)
                    .task(id: requested) {
                        if requested { focused = true }
                    }
                    .onExitCommand {
                        text = ""
                        requested = false
                        focused = false
                    }
            } else {
                GlassIconButton("magnifyingglass", size: .large) { requested = true }
                    .help(Text(prompt))
                    .accessibilityLabel(Text(prompt))
            }
        }
        .animation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.disclosure), value: isExpanded)
        .onChange(of: focused) { _, hasFocus in
            if !hasFocus, text.isEmpty { requested = false }
        }
        .onChange(of: stage.snappedIndex) { _, index in
            if index != 2 {
                requested = false
                focused = false
            }
        }
        .disabled(stage.snappedIndex == 0)
    }
}

struct FiltersToggle: View {
    @Binding var isExpanded: Bool
    let activeCount: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? DesignTokens.Motion.reducedMotionFade : DesignTokens.Motion.disclosure) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: "line.3.horizontal.decrease")
                Text("Filters")
                if activeCount > 0 {
                    Text(verbatim: "\(activeCount)")
                        .monospacedDigit()
                }
                Image(systemName: "chevron.down")
                    .font(DesignTokens.Typography.badge)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .transaction { if reduceMotion { $0.animation = nil } }
            }
            .font(DesignTokens.EditDesk.Typography.body)
        }
        .adaptiveGlassButton(activeCount > 0 ? .prominent : .regular, shape: .capsule, size: .large)
        .help(Text("Filter options"))
        .accessibilityLabel(Text("Filters"))
        .accessibilityValue(
            Text(isExpanded ? "Expanded" : "Collapsed") + Text(verbatim: ", ")
                + (activeCount > 0 ? Text("\(activeCount) active") : Text("None active"))
        )
        .atlasRole("LibraryFiltersToggle")
    }
}

struct FilterResetButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .font(DesignTokens.EditDesk.Typography.body)
            .adaptiveGlassButton(.regular, shape: .capsule, size: .large)
            .atlasRole("LibraryFilterReset")
    }
}

struct LibraryToolbarRow<Filters: View, Search: View, Sort: View, Actions: View>: View {
    @ViewBuilder let filters: Filters
    @ViewBuilder let search: Search
    @ViewBuilder let sort: Sort
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            search
            filters
            Spacer(minLength: DesignTokens.Spacing.md)
            sort
            actions
        }
        .atlasRole("LibraryToolbarRow")
    }
}

struct LibrarySortControl<Label: View, Content: View>: View {
    let name: Text
    let value: Text
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label

    var body: some View {
        NativeMenuButton {
            content()
        } label: {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                label()
                Image(systemName: "chevron.down")
                    .imageScale(.small)
            }
            .font(DesignTokens.EditDesk.Typography.body)
            // Menu's relative .primary can inherit a light native trigger style.
            .foregroundStyle(DesignTokens.Colors.textPrimary)
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .frame(height: DesignTokens.LibraryFilterBar.controlHeight)
            .adaptiveGlassSurface(.capsule, interactive: true)
        }
        .fixedSize()
        .accessibilityLabel(name)
        .accessibilityValue(value)
    }
}

extension LibrarySortControl where Label == Text {
    init(label: Text, @ViewBuilder content: @escaping () -> Content) {
        self.init(name: Text("Sort"), value: label, content: content) { label }
    }
}

#Preview("Library toolbar · search leading") {
    VStack(spacing: 24) {
        ForEach([CGFloat(920), CGFloat(760)], id: \.self) { width in
            LibraryToolbarRow {
                FilterChip(title: Text("All"), isSelected: true) {}
                FilterChip(title: Text("Video"), isSelected: false) {}
                FilterChip(title: Text("Scene"), isSelected: false) {}
                FilterChip(title: Text("Web"), isSelected: false) {}
            } search: {
                LibrarySearchField(text: .constant(""), prompt: "Search wallpapers")
            } sort: {
                LibrarySortControl(label: Text("Recently Used")) {
                    Button("Recently Used") {}
                    Button("Name") {}
                }
            } actions: {
                GlassIconButton("plus", size: .large) {}
            }
            .frame(width: width)
        }
    }
    .padding(24)
    .background(DesignTokens.Colors.surfaceRaised)
}
