#if !LITE_BUILD
import LiveWallpaperCore
import Observation
import SwiftUI

struct WPESceneCustomSettingsCard: View {
    var screen: Screen
    var schema: WallpaperEngineProjectPropertySchema
    @Binding var descriptor: SceneDescriptor
    var attemptID: UUID?
    var query = ""
    var twoColumns = false

    @Environment(ScreenManager.self) private var screenManager
    /// nil = no undo stack in the environment; edits are not recorded.
    @Environment(EditDeskUndoStack.self) private var undo: EditDeskUndoStack?
    @AppStorage("Inspector.WPESceneCustomSettingsExpanded", store: .appScoped()) private var isExpanded = true
    @State private var editor = Editor()
    @State private var owner: SceneSettingsOwner?
    @State private var translator = WPEPropertyLabelTranslator()

    var body: some View {
        VStack(spacing: 0) {
            if let owner {
                SceneSettingsCardContent(owner: owner, translator: translator, isExpanded: $isExpanded,
                                         query: query, twoColumns: twoColumns)
            }
        }
        .onAppear {
            if let owner {
                owner.synchronize(descriptor: descriptor, force: true)
                owner.reloadPresetLibrary()
            } else {
                makeOwner()
            }
            translator.enqueue(schema: schema)
        }
        .onChange(of: schema) { _, next in
            translator.enqueue(schema: next)
            Task { @MainActor in
                await owner?.commitPendingEditorState()
                makeOwner()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .scenePresetLibraryDidChange)) { _ in
            owner?.reloadPresetLibrary()
        }
        .onChange(of: sceneIdentity) { _, _ in
            owner?.cancelPendingCommit()
            let nextEditor = Editor()
            nextEditor.expandedSections = editor.expandedSections
            editor = nextEditor
            makeOwner()
        }
        .onChange(of: descriptor) { _, next in
            owner?.synchronize(descriptor: next)
        }
        .onDisappear { owner?.flushPendingCommit() }
    }

    private var sceneIdentity: SceneIdentity {
        SceneIdentity(
            screenID: screen.id, workshopID: descriptor.workshopID,
            cacheRelativePath: descriptor.cacheRelativePath, entryFile: descriptor.entryFile
        )
    }

    private func makeOwner() {
        let binding = $descriptor
        let screen = screen
        var record: SceneSettingsOwner.UndoableChange?
        if let undo {
            record = { action, before, _, flush in undo.recordSceneChange(action, from: before, on: screen, flush: flush) }
        }
        owner = SceneSettingsOwner(
            screen: screen, screenManager: screenManager, descriptor: descriptor,
            schema: schema, attemptID: attemptID, editor: editor,
            onDescriptorChange: { binding.wrappedValue = $0 },
            onUndoableChange: record
        )
    }

    static let excludedSceneSettingKeys: Set<String> = ["schemecolor"]

    static func isSceneSettingCandidate(
        _ property: WallpaperEngineProjectPropertySchema.Property
    ) -> Bool {
        !excludedSceneSettingKeys.contains(property.key)
            && WPEProjectSettingsPresentation.isSceneInteractive(property.type)
            && !property.isPromotionalLink
    }

    /// `screenID` is part of the identity because two displays can play the same scene:
    /// without it a commit would write one display's edits onto the other.
    struct SceneIdentity: Hashable {
        let screenID: CGDirectDisplayID
        let workshopID: String
        let cacheRelativePath: String
        let entryFile: String
    }

    @MainActor
    @Observable
    final class Editor {
        /// The user's increment only. The preset layer lives on `descriptor`
        /// and is merged back in by `layeredValues`.
        var overrides: [String: WallpaperEngineProjectPropertyValue] = [:]
        /// Preset layer + increment, produced by the same
        /// `SceneDescriptor.layeredPropertyValues()` the renderer reads.
        private(set) var layeredValues: [String: WallpaperEngineProjectPropertyValue] = [:]
        var expandedSections: Set<String> = []
        var selectedSectionID: String?
        var presentation: WPEProjectSettingsPresentation?
        var rows: [WPEProjectSettingsPresentation.SettingsRow] = []
        @ObservationIgnored var identity: SceneIdentity?
        @ObservationIgnored private var schema: WallpaperEngineProjectPropertySchema?
        @ObservationIgnored private var descriptor: SceneDescriptor?
        @ObservationIgnored private var excludedKeys: Set<String> = []
        @ObservationIgnored private var seenSectionIDs: Set<String> = []

        func load(
            identity: SceneIdentity,
            schema: WallpaperEngineProjectPropertySchema,
            descriptor: SceneDescriptor,
            excludedKeys: Set<String>
        ) {
            self.identity = identity
            self.schema = schema
            self.descriptor = descriptor
            self.excludedKeys = excludedKeys
            overrides = descriptor.propertyOverrides
            refreshPresentation()
        }

        /// The value a row falls back to once its override is dropped — `nil`
        /// when no preset supplies the key, i.e. the schema default wins.
        func presetValue(forKey key: String) -> WallpaperEngineProjectPropertyValue? {
            descriptor?.presetSnapshot[key]
        }

        var hasVisibleIncrement: Bool {
            guard let presentation else { return false }
            return overrides.keys.contains { presentation.visibleKeys.contains($0) }
        }

        @discardableResult
        func setValue(
            _ value: WallpaperEngineProjectPropertyValue?,
            forKey key: String
        ) -> Bool {
            var next = overrides
            if let value {
                next[key] = value
            } else {
                next.removeValue(forKey: key)
            }
            guard next != overrides else { return false }
            overrides = next
            refreshPresentation()
            return true
        }

        func toggleSection(_ sectionID: String) {
            if expandedSections.contains(sectionID) {
                expandedSections.remove(sectionID)
            } else {
                expandedSections.insert(sectionID)
            }
            refreshRows()
        }

        private func refreshPresentation() {
            guard let schema else { return }
            layeredValues = schema.declaredEditableValues(
                descriptor?.withPropertyOverrides(overrides).layeredPropertyValues() ?? overrides
            )
            let next = WPEProjectSettingsPresentation(
                schema: schema,
                overrides: layeredValues,
                excludedKeys: excludedKeys
            )
            presentation = next
            let newlyOpen = next.sections.filter { seenSectionIDs.insert($0.id).inserted && $0.opensByDefault }.map(\.id)
            expandedSections = WPEProjectSettingsPresentation.prunedSectionIDs(
                expandedSections.union(newlyOpen),
                for: next.sections
            )
            refreshRows()
        }

        private func refreshRows() {
            guard let presentation else {
                rows = []
                return
            }
            rows = presentation.rows(expandedSectionIDs: expandedSections)
        }
    }

}

struct SceneSettingsCardContent: View {
    let owner: SceneSettingsOwner
    let translator: WPEPropertyLabelTranslator
    @Binding var isExpanded: Bool
    var query = ""
    var twoColumns = false

    var body: some View {
        let searchResults = owner.editor.presentation.flatMap {
            SceneSettingsRows.rows(of: $0, matching: query, displayName: translator.displayText(for:))
        }
        let navigableSections = visibleSections(nil)
        let hasNoMatches = searchResults?.isEmpty == true && !navigableSections.isEmpty
        let sections = hasNoMatches ? navigableSections : visibleSections(searchResults)
        let showsGeneral = !hasNoMatches && (sections.isEmpty
            || searchResults == nil && (owner.editor.selectedSectionID ?? Self.generalSectionID) == Self.generalSectionID)
        let selectedID = showsGeneral ? Self.generalSectionID : hasNoMatches ? nil : selectedSection(in: sections)?.section.id
        GroupBox {
            if twoColumns {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    if showsGeneral {
                        HStack(spacing: DesignTokens.Spacing.sm) {
                            Label("Scene Custom Settings", systemImage: "slider.horizontal.3")
                                .font(DesignTokens.Typography.sectionTitle)
                                .foregroundStyle(DesignTokens.Colors.textPrimary)
                            Spacer(minLength: 0)
                            resetAccessory(hasIncrement: owner.editor.hasVisibleIncrement)
                        }
                        .frame(minHeight: DesignTokens.minimumHitSize)
                        Divider()
                        presetWell
                    }
                    if hasNoMatches {
                        IllustratedEmptyState(symbol: "magnifyingglass", title: "No Results", variant: .compact)
                    } else if sections.isEmpty {
                        SceneSettingsRows(owner: owner, translator: translator, searchResults: searchResults, twoColumns: true)
                    } else if !showsGeneral, let selected = selectedSection(in: sections) {
                        SceneSettingsRows(owner: owner, translator: translator, searchResults: selected.rows, twoColumns: true)
                    }
                }
            } else {
                CollapsibleSection(
                    title: "Scene Custom Settings",
                    systemImage: "slider.horizontal.3",
                    isExpanded: $isExpanded,
                    trailingAccessory: {
                        resetAccessory(hasIncrement: owner.editor.hasVisibleIncrement)
                    },
                    content: {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                            presetWell
                            SceneSettingsRows(owner: owner, translator: translator, searchResults: searchResults)
                        }
                    }
                )
            }
        }
        .groupBoxStyle(ContainerGroupBoxStyle())
        .wpePropertyLabelTranslation(translator)
        .preference(key: SceneSettingsSectionTagsKey.self,
                    value: twoColumns ? sectionTags(sections, searching: searchResults != nil, selectedID: selectedID) : [])
        .onChange(of: searchResults != nil) { _, searching in
            if searching { isExpanded = true }
        }
    }

    private struct VisibleSection {
        let section: WPEProjectSettingsPresentation.Section
        var rows: [WPEProjectSettingsPresentation.SettingsRow]
    }

    private func visibleSections(_ searchResults: [WPEProjectSettingsPresentation.SettingsRow]?) -> [VisibleSection] {
        guard let allSections = owner.editor.presentation?.sections, !allSections.isEmpty,
              allSections.map(\.id) != [WPEProjectSettingsPresentation.ungroupedSectionID] else { return [] }
        guard let searchResults else {
            return allSections.map { VisibleSection(section: $0, rows: $0.properties.map(WPEProjectSettingsPresentation.SettingsRow.property)) }
        }
        return searchResults.reduce(into: []) { sections, row in
            switch row {
            case let .sectionHeader(section): sections.append(VisibleSection(section: section, rows: []))
            case .property: sections[sections.count - 1].rows.append(row)
            }
        }
    }

    static let generalSectionID = "__general"

    private func selectedSection(in sections: [VisibleSection]) -> VisibleSection? {
        sections.first { $0.section.id == owner.editor.selectedSectionID } ?? sections.first
    }

    private func sectionTags(_ sections: [VisibleSection], searching: Bool, selectedID: String?) -> [SceneSettingsSectionTag] {
        guard !sections.isEmpty else { return [] }
        let editor = owner.editor
        let general = SceneSettingsSectionTag(
            rowID: Self.generalSectionID,
            title: String(localized: "General", bundle: .appLanguage),
            editorID: ObjectIdentifier(editor),
            isSelected: selectedID == Self.generalSectionID
        ) {
            editor.selectedSectionID = Self.generalSectionID
        }
        let tags = sections.map { visible in
            let id = visible.section.id
            return SceneSettingsSectionTag(
                rowID: WPEProjectSettingsPresentation.SettingsRow.sectionHeader(visible.section).id,
                title: translator.displayText(for: visible.section.title),
                editorID: ObjectIdentifier(editor),
                isSelected: id == selectedID
            ) {
                editor.selectedSectionID = id
            }
        }
        return searching ? tags : [general] + tags
    }

    var presetWell: some View {
        ScenePresetBar(
            presets: owner.availablePresets,
            activePreset: owner.activePreset,
            changedCount: owner.changedSettingCount,
            onSelect: { owner.applyPreset($0) },
            onSave: { name in Task { @MainActor in await owner.saveAsPreset(name: name) } },
            onRename: { owner.renamePreset($0, to: $1) },
            onDelete: { owner.deletePreset($0) }
        )
    }

    // MARK: - Reset

    @ViewBuilder
    private func resetAccessory(hasIncrement: Bool) -> some View {
        if hasIncrement {
            Button(action: owner.resetOverrides) {
                Image(systemName: "arrow.counterclockwise")
                    .font(DesignTokens.EditDesk.Typography.chip.weight(.medium))
                    .foregroundStyle(DesignTokens.Colors.Status.danger)
            }
            .buttonStyle(.borderless)
            .help(Text(resetTitle))
            .accessibilityLabel(Text(resetTitle))
        }
    }

    private var resetTitle: LocalizedStringKey {
        owner.activePreset == nil ? "Reset project custom settings" : "Reset to preset"
    }
}

struct SceneSettingsSectionTag: Identifiable, Equatable, Sendable {
    let rowID: String
    let title: String
    let editorID: ObjectIdentifier
    let isSelected: Bool
    let select: @MainActor @Sendable () -> Void

    var id: String { rowID }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rowID == rhs.rowID && lhs.title == rhs.title && lhs.editorID == rhs.editorID && lhs.isSelected == rhs.isSelected
    }
}

struct SceneSettingsSectionTagsKey: PreferenceKey {
    static let defaultValue: [SceneSettingsSectionTag] = []
    static func reduce(value: inout [SceneSettingsSectionTag], nextValue: () -> [SceneSettingsSectionTag]) {
        value += nextValue()
    }
}

struct SceneSettingsRows: View {
    private typealias ValueLogic = PropertyValueLogic
    let owner: SceneSettingsOwner
    let translator: WPEPropertyLabelTranslator
    var isConsole = false
    var searchResults: [WPEProjectSettingsPresentation.SettingsRow]?
    var twoColumns = false
    private var editor: WPESceneCustomSettingsCard.Editor {
        owner.editor
    }

    var body: some View {
        if let presentation = editor.presentation {
            settingsList(rows: searchResults ?? editor.rows, values: presentation.values)
        }
    }

    static func rows(
        of presentation: WPEProjectSettingsPresentation,
        matching query: String,
        displayName: (String) -> String
    ) -> [WPEProjectSettingsPresentation.SettingsRow]? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        let showsHeaders = presentation.sections.map(\.id) != [WPEProjectSettingsPresentation.ungroupedSectionID]
        return presentation.sections.flatMap { section -> [WPEProjectSettingsPresentation.SettingsRow] in
            let matches = section.properties.filter { displayName($0.displayText).localizedStandardContains(needle) }
            guard !matches.isEmpty else { return [] }
            return (showsHeaders ? [.sectionHeader(section)] : []) + matches.map { .property($0) }
        }
    }

    // MARK: - Property list

    private func settingsList(
        rows: [WPEProjectSettingsPresentation.SettingsRow],
        values: [String: WallpaperEngineProjectPropertyValue]
    ) -> some View {
        let showsSectionAffiliation = rows.contains { row in
            if case .sectionHeader = row { return true }
            return false
        }

        return LazyVStack(alignment: .leading, spacing: 0) {
            if twoColumns {
                let runs = rows.reduce(into: [Run]()) { runs, row in
                    if case .property = row, case .property? = runs.last?.rows.last {
                        runs[runs.count - 1].rows.append(row)
                    } else if case .sectionHeader = row {
                        runs.append(Run(id: row.id, rows: [row]))
                    } else {
                        runs.append(Run(id: "grid:\(runs.last?.id ?? "")", rows: [row]))
                    }
                }
                ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                    let isLastRun = index == runs.count - 1
                    if case .sectionHeader = run.rows[0] {
                        settingRowView(for: run.rows[0], values: values, showsDivider: !isLastRun,
                                       showsSectionAffiliation: showsSectionAffiliation)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: DesignTokens.Spacing.md, alignment: .top),
                                            GridItem(.flexible(), alignment: .top)],
                                  alignment: .leading, spacing: 0) {
                            ForEach(Array(run.rows.enumerated()), id: \.element.id) { cell, row in
                                settingRowView(for: row, values: values,
                                               showsDivider: !(isLastRun && cell / 2 == (run.rows.count - 1) / 2),
                                               showsSectionAffiliation: showsSectionAffiliation)
                            }
                        }
                    }
                }
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    settingRowView(
                        for: row,
                        values: values,
                        showsDivider: index < rows.count - 1,
                        showsSectionAffiliation: showsSectionAffiliation
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct Run {
        let id: String
        var rows: [WPEProjectSettingsPresentation.SettingsRow]
    }

    @ViewBuilder
    func settingRowView(
        for row: WPEProjectSettingsPresentation.SettingsRow,
        values: [String: WallpaperEngineProjectPropertyValue],
        showsDivider: Bool,
        showsSectionAffiliation: Bool,
        groupTint: Color? = nil
    ) -> some View {
        switch row {
        case .sectionHeader(let section):
            rowContainer(showsDivider: showsDivider, groupTint: groupTint) {
                sectionHeaderRow(section)
            }
        case .property(let property):
            rowContainer(
                showsDivider: showsDivider && property.type != .divider,
                showsSectionAffiliation: showsSectionAffiliation,
                groupTint: groupTint
            ) {
                propertyView(for: property, values: values)
            }
        }
    }

    private func rowContainer<Content: View>(
        showsDivider: Bool,
        showsSectionAffiliation: Bool = false,
        groupTint: Color? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: showsSectionAffiliation ? 6 : 0) {
            if let groupTint {
                Circle()
                    .fill(groupTint)
                    .frame(width: 5, height: 5)
                    .accessibilityHidden(true)
            } else if showsSectionAffiliation {
                Capsule()
                    .fill(DesignTokens.Colors.accent.opacity(0.72))
                    .frame(width: 3)
                    .padding(.vertical, 8)
                    .accessibilityHidden(true)
            }

            content()
        }
        .frame(maxWidth: .infinity, minHeight: isConsole ? 36 : 44, alignment: .leading)
        .frame(height: isConsole ? 36 : nil)
        .lineLimit(isConsole ? 1 : nil)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Divider()
            }
        }
    }

    private func sectionHeaderRow(_ section: WPEProjectSettingsPresentation.Section) -> some View {
        WPEPropertySectionHeader(
            title: section.title,
            isExpanded: editor.expandedSections.contains(section.id),
            isSearching: searchResults != nil,
            isConsole: isConsole,
            translator: translator
        ) {
            editor.toggleSection(section.id)
        }
    }

    @ViewBuilder
    private func propertyView(
        for property: WallpaperEngineProjectPropertySchema.Property,
        values: [String: WallpaperEngineProjectPropertyValue]
    ) -> some View {
        let isChanged = owner.changedKeys.contains(property.key)
        let changedColor = isConsole ? DesignTokens.EditDesk.Colors.warning : DesignTokens.Colors.Status.warning
        let rowIconColor = isChanged ? changedColor : .accentColor
        let title = translator.displayText(for: property.displayText)
        let titleHelp = translator.helpText(for: property.displayText)
        // The tint is the visual cue; the badge is what VoiceOver reads.
        let changedBadge: SettingRowTitleBadge? = isChanged
            ? SettingRowTitleBadge(
                systemImage: isConsole ? "circle.fill" : "pencil.circle.fill",
                tint: changedColor,
                accessibilityLabel: Text("Changed from preset")
            )
            : nil

        switch property.type {
        case .bool:
            SettingRow(
                icon: WPEPropertyRowIcon.symbol(for: property.type),
                iconColor: rowIconColor,
                verbatimTitle: title,
                titleBadge: changedBadge
            ) {
                Toggle("", isOn: boolBinding(for: property))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(title)
            }
            .wpeAuthorLabelHelp(titleHelp)
        case .slider:
            SettingRow(
                icon: WPEPropertyRowIcon.symbol(for: property.type),
                iconColor: rowIconColor,
                verbatimTitle: title,
                titleBadge: changedBadge
            ) {
                if isConsole {
                    CoalescedSlider(
                        value: numberBinding(for: property).wrappedValue,
                        in: ValueLogic.sliderRange(for: property),
                        quantizationStep: ValueLogic.sliderStep(for: property),
                        owner: SliderOwner(scene: owner.sceneIdentity, propertyKey: property.key),
                        accessibilityLabel: Text(verbatim: title),
                        accessibilityValue: { Text(verbatim: ValueLogic.formattedNumber($0, for: property)) },
                        write: { numberBinding(for: property).wrappedValue = $0 },
                        readout: { value in
                            Text(verbatim: ValueLogic.formattedNumber(value, for: property))
                                .font(DesignTokens.Typography.metric)
                                .foregroundStyle(.secondary)
                                .frame(width: DesignTokens.Inspector.sliderValueWidth, alignment: .trailing)
                        }
                    )
                } else {
                    HStack(spacing: DesignTokens.Inspector.sliderValueSpacing) {
                        QuantizedSlider(
                            value: numberBinding(for: property),
                            in: ValueLogic.sliderRange(for: property),
                            step: ValueLogic.sliderStep(for: property),
                            onEditingChanged: { editing in
                                if !editing {
                                    Task { @MainActor in await owner.commitPendingEditorState() }
                                }
                            }
                        )
                        .frame(width: DesignTokens.Inspector.sliderWidth)
                        .controlSize(.small)
                        .accessibilityLabel(Text(verbatim: title))
                        .accessibilityValue(Text(verbatim: ValueLogic.formattedNumber(ValueLogic.value(for: property, in: values).numberValue ?? 0, for: property)))

                        Text(verbatim: ValueLogic.formattedNumber(ValueLogic.value(for: property, in: values).numberValue ?? 0, for: property))
                            .font(DesignTokens.Typography.metric)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .help(Text(verbatim: ValueLogic.formattedNumber(ValueLogic.value(for: property, in: values).numberValue ?? 0, for: property)))
                            .frame(width: DesignTokens.Inspector.sliderValueWidth, alignment: .trailing)
                    }
                }
            }
            .wpeAuthorLabelHelp(titleHelp)
        case .combo:
            let currentValue = ValueLogic.value(for: property, in: values)
            SettingRow(
                icon: WPEPropertyRowIcon.symbol(for: property.type),
                iconColor: rowIconColor,
                verbatimTitle: title,
                titleBadge: changedBadge
            ) {
                WPEProjectComboPicker(
                    property: property, currentValue: currentValue,
                    selection: valueBinding(for: property), title: title,
                    displayLabel: translator.displayText(for:)
                )
            }
            .wpeAuthorLabelHelp(titleHelp)
        case .color:
            SettingRow(
                icon: WPEPropertyRowIcon.symbol(for: property.type),
                iconColor: rowIconColor,
                verbatimTitle: title,
                titleBadge: changedBadge
            ) {
                ColorPicker("", selection: colorBinding(for: property), supportsOpacity: false)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel(title)
            }
            .wpeAuthorLabelHelp(titleHelp)
        case .textinput:
            SettingRow(
                icon: WPEPropertyRowIcon.symbol(for: property.type),
                iconColor: rowIconColor,
                verbatimTitle: title,
                titleBadge: changedBadge
            ) {
                TextField("", text: stringBinding(for: property))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 132)
                    .controlSize(.small)
                    .accessibilityLabel(title)
            }
            .wpeAuthorLabelHelp(titleHelp)
        case .userShortcut:
            UserShortcutBindingRow(
                wallpaperID: owner.descriptor.workshopID,
                propertyKey: property.key,
                title: title,
                iconColor: rowIconColor
            )
        case .sceneTexture:
            SceneTextureBindingRow(
                wallpaperID: owner.descriptor.workshopID,
                propertyKey: property.key,
                title: title,
                iconColor: rowIconColor
            )
        case .text, .title, .image, .divider:
            WPEProjectLayoutRow(property: property, text: title)
                .wpeAuthorLabelHelp(titleHelp)
        // The presentation drops file/directory/unsupported and turns `group` into a section boundary.
        default:
            EmptyView()
        }
    }

    private struct SliderOwner: Hashable {
        let scene: WPESceneCustomSettingsCard.SceneIdentity
        let propertyKey: String
    }

    // MARK: - Bindings

    private func valueBinding(
        for property: WallpaperEngineProjectPropertySchema.Property
    ) -> Binding<WallpaperEngineProjectPropertyValue> {
        Binding(
            get: {
                editor.layeredValues[property.key]
                    ?? property.defaultValue
                    ?? ValueLogic.fallbackValue(for: property)
            },
            set: { owner.setValue($0, for: property, commit: .immediate) }
        )
    }

    private func boolBinding(
        for property: WallpaperEngineProjectPropertySchema.Property
    ) -> Binding<Bool> {
        Binding(
            get: { valueBinding(for: property).wrappedValue.boolValue ?? false },
            set: { owner.setValue(.bool($0), for: property, commit: .immediate) }
        )
    }

    private func numberBinding(
        for property: WallpaperEngineProjectPropertySchema.Property
    ) -> Binding<Double> {
        Binding(
            get: {
                let raw = valueBinding(for: property).wrappedValue.numberValue
                    ?? property.minimum ?? 0
                return ValueLogic.clamp(raw, to: ValueLogic.sliderRange(for: property))
            },
            set: {
                owner.setValue(
                    .number(ValueLogic.normalizedSliderValue($0, for: property)),
                    for: property,
                    commit: .coalesced
                )
            }
        )
    }

    private func stringBinding(
        for property: WallpaperEngineProjectPropertySchema.Property
    ) -> Binding<String> {
        Binding(
            get: { valueBinding(for: property).wrappedValue.stringValue },
            set: { owner.setValue(.string($0), for: property, commit: .coalesced) }
        )
    }

    private func colorBinding(
        for property: WallpaperEngineProjectPropertySchema.Property
    ) -> Binding<CGColor> {
        Binding(
            get: { ValueLogic.cgColor(from: valueBinding(for: property).wrappedValue.stringValue) },
            set: {
                owner.setValue(
                    .string(ValueLogic.colorString(from: $0)),
                    for: property,
                    commit: .coalesced
                )
            }
        )
    }

}

struct WPEPropertySectionHeader: View {
    let title: String
    let isExpanded: Bool
    var isSearching = false
    var isConsole = false
    let translator: WPEPropertyLabelTranslator
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Text(WPEPropertyMarkdown.attributedString(translator.displayText(for: title)))
                    .font(DesignTokens.Typography.bodyEmphasized)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                if !isSearching {
                    Image(systemName: "chevron.right")
                        .font(DesignTokens.EditDesk.Typography.cardTitle)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, isConsole ? 0 : 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!isSearching)
        .accessibilityRemoveTraits(isSearching ? .isButton : [])
        .frame(maxWidth: .infinity, alignment: .leading)
        .wpeAuthorLabelHelp(translator.helpText(for: title))
        .wpeConfirmedLinks()
        .accessibilityAddTraits(.isHeader)
    }
}
#endif
