import AppKit
import LiveWallpaperCore
import SwiftUI

struct DetailInspectorPanel: View {
    let screen: Screen
    @Binding var draft: DraftState
    let screenManager: ScreenManager
    let featureCatalog: FeatureCatalog
    let inspectorPanelWidth: CGFloat
    @Binding var isColorExpanded: Bool
    let showsResetDisplaySettings: Bool
    let onResetDisplaySettings: () -> Void
    var twoColumnSceneSettings = false
    #if !LITE_BUILD
    @State private var sceneQuery = ""
    @State private var sceneSectionTags: [SceneSettingsSectionTag] = []
    @State private var hoveredSectionTag: String?
    @State private var wpeProjectCustomSettingsSchema: WallpaperEngineProjectPropertySchema?
    @State private var wpeSceneCustomSettingsSchema: WallpaperEngineProjectPropertySchema?
    /// A nil schema means "loading" until the read finishes, and "this scene has
    /// none" after — the notice must only speak for the second.
    @State private var wpeSceneCustomSettingsResolved = false
    @State private var wpeSceneSettingsFailure: String?
    @State private var schemaReload = 0

    init(
        screen: Screen,
        draft: Binding<DraftState>,
        screenManager: ScreenManager,
        featureCatalog: FeatureCatalog,
        inspectorPanelWidth: CGFloat,
        isColorExpanded: Binding<Bool>,
        showsResetDisplaySettings: Bool,
        onResetDisplaySettings: @escaping () -> Void,
        twoColumnSceneSettings: Bool = false
    ) {
        self.screen = screen
        _draft = draft
        self.screenManager = screenManager
        self.featureCatalog = featureCatalog
        self.inspectorPanelWidth = inspectorPanelWidth
        _isColorExpanded = isColorExpanded
        self.showsResetDisplaySettings = showsResetDisplaySettings
        self.onResetDisplaySettings = onResetDisplaySettings
        self.twoColumnSceneSettings = twoColumnSceneSettings
        // A memoized answer renders on the panel's first frame instead of behind the loading placeholder.
        let current = draft.wrappedValue
        if current.selectedWallpaperType == .scene,
           let descriptor = current.sceneDescriptor,
           let cached = WPESceneProjectSchemaLoader.cachedOutcome(descriptor: descriptor, wpeOrigin: current.wpeOrigin) {
            _wpeSceneCustomSettingsSchema = State(initialValue: cached.schema)
            _wpeSceneCustomSettingsResolved = State(initialValue: true)
        }
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            #if !LITE_BUILD
            if sceneSettingsSchema != nil, !twoColumnSceneSettings {
                sceneSearchHeader
            }
            #endif
            HStack(alignment: .top, spacing: 0) {
                #if !LITE_BUILD
                if !sceneSectionTags.isEmpty {
                    sceneSectionTabs
                        .overlay(alignment: .trailing) { Divider() }
                }
                #endif
                settingsScroll
            }
        }
        .frame(width: inspectorPanelWidth)
        .fixedSize(horizontal: true, vertical: false)
        .clipped()
        .accessibilityLabel(Text("Wallpaper Properties"))
        #if !LITE_BUILD
        .onPreferenceChange(SceneSettingsSectionTagsKey.self) { sceneSectionTags = $0 }
        .preference(key: OptionsPanelSearchKey.self,
                    value: sceneSettingsSchema != nil && twoColumnSceneSettings ? OptionsPanelSearch(text: $sceneQuery) : nil)
        .onChange(of: inspectedScene) { sceneQuery = "" }
        .task(id: wpeProjectCustomSettingsLoadKey) {
            await loadWPEProjectCustomSettingsSchema()
        }
        .task(id: wpeSceneCustomSettingsLoadKey) {
            await loadWPESceneCustomSettingsSchema()
        }
        #endif
    }

    private var settingsScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: DesignTokens.Spacing.md) {
                    if draft.selectedWallpaperType == .video {
                        displayGroup
                    }

                    if draft.selectedWallpaperType == .html, draft.htmlSource != nil {
                        SecurityInspector(
                            screen: screen,
                            source: draft.htmlSource,
                            htmlConfig: $draft.htmlConfig
                        )

                        HTMLOptionsInspector(
                            screen: screen,
                            config: $draft.htmlConfig
                        )

                        #if !LITE_BUILD
                        if let wpeProjectCustomSettingsSchema,
                           wpeProjectCustomSettingsSchema.hasMeaningfulSettings {
                            WPEProjectCustomSettingsCard(
                                screen: screen,
                                schema: wpeProjectCustomSettingsSchema,
                                projectKey: wpeProjectCustomSettingsProjectKey,
                                config: $draft.htmlConfig
                            )
                        }
                        #endif
                    }

                    if draft.selectedWallpaperType == .video,
                       featureCatalog.isEnabled(.videoEffects) {
                        colorGroup
                    }

                    #if !LITE_BUILD
                    if draft.selectedWallpaperType == .scene, draft.sceneDescriptor != nil {
                        if sceneSectionTags.isEmpty
                            || sceneSectionTags.contains(where: { $0.isSelected && $0.rowID == SceneSettingsCardContent.generalSectionID }) {
                            displayGroup
                        }
                        if let schema = sceneSettingsSchema {
                            WPESceneCustomSettingsCard(
                                screen: screen,
                                schema: schema,
                                descriptor: sceneDescriptorBinding,
                                query: sceneQuery,
                                twoColumns: twoColumnSceneSettings
                            )
                        } else if let failure = wpeSceneSettingsFailure {
                            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                                Label("Unable to Read Settings", systemImage: "exclamationmark.triangle")
                                Text(verbatim: failure).textSelection(.enabled)
                                Button("Reload Settings") { schemaReload += 1 }
                                    .buttonStyle(.bordered)
                            }
                            .font(DesignTokens.Typography.body)
                        } else if wpeSceneCustomSettingsResolved {
                            sceneWithoutOptionsNotice
                        } else {
                            ProgressView().accessibilityLabel(Text("Loading settings…"))
                        }
                    }
                    #endif

                    if showsResetDisplaySettings {
                        resetDisplayButton
                    }
                }
                .padding(.horizontal, DesignTokens.Inspector.horizontalPadding(for: inspectorPanelWidth))
                .padding(.vertical, DesignTokens.Spacing.md)
                .id(Self.settingsTopID)
            }
            #if !LITE_BUILD
            .onChange(of: sceneSectionTags.first(where: \.isSelected)?.rowID) {
                proxy.scrollTo(Self.settingsTopID, anchor: .top)
            }
            #endif
        }
    }

    private static let settingsTopID = "settingsTop"

    #if !LITE_BUILD
    private var sceneSettingsSchema: WallpaperEngineProjectPropertySchema? {
        guard draft.selectedWallpaperType == .scene, draft.sceneDescriptor != nil,
              let schema = wpeSceneCustomSettingsSchema,
              schema.properties.contains(where: WPESceneCustomSettingsCard.isSceneSettingCandidate) else { return nil }
        return schema
    }

    private var inspectedScene: [String]? {
        guard draft.selectedWallpaperType == .scene, let descriptor = draft.sceneDescriptor else { return nil }
        return [descriptor.workshopID, descriptor.cacheRelativePath, descriptor.entryFile]
    }

    private var sceneSearchHeader: some View {
        LibrarySearchField(text: $sceneQuery, prompt: "Search for a setting", minWidth: 0, idealWidth: inspectorPanelWidth, maxWidth: .infinity)
            .padding(.horizontal, DesignTokens.Inspector.horizontalPadding(for: inspectorPanelWidth))
            .padding(.top, DesignTokens.Spacing.md)
    }

    private var sceneSectionTabs: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                ForEach(sceneSectionTags) { tag in
                    Button(action: tag.select) {
                        Text(verbatim: tag.title)
                            .font(DesignTokens.EditDesk.Typography.body)
                            .foregroundStyle(DesignTokens.EditDesk.Colors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, DesignTokens.EditDesk.Spacing.s8)
                            .frame(maxWidth: .infinity, minHeight: OverlayWorkspaceLayout.rowHeight, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: DesignTokens.Corner.sm, style: .continuous)
                                    .fill(tag.isSelected || hoveredSectionTag == tag.id
                                        ? DesignTokens.EditDesk.Colors.fillSelectedChip : Color.clear)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        if inside {
                            hoveredSectionTag = tag.id
                        } else if hoveredSectionTag == tag.id {
                            hoveredSectionTag = nil
                        }
                    }
                    .help(Text(verbatim: tag.title))
                    .accessibilityAddTraits(tag.isSelected ? [.isSelected] : [])
                }
            }
            .padding(DesignTokens.Spacing.md)
        }
        .frame(width: min(max(inspectorPanelWidth * 0.22, 160), 240))
    }

    private var sceneDescriptorBinding: Binding<SceneDescriptor> {
        Binding(
            get: {
                draft.sceneDescriptor ?? SceneDescriptor(
                    workshopID: "",
                    cacheRelativePath: "",
                    entryFile: "scene.json",
                    capabilityTier: .unsupported
                )
            },
            set: { draft.sceneDescriptor = $0 }
        )
    }

    private var wpeSceneCustomSettingsLoadKey: String {
        guard draft.selectedWallpaperType == .scene,
              let descriptor = draft.sceneDescriptor else {
            return "hidden"
        }
        let originFingerprint = draft.wpeOrigin?.sourceFolderBookmark.base64EncodedString() ?? "-"
        return "\(screen.id):scene:\(descriptor.cacheRelativePath):\(descriptor.entryFile):\(originFingerprint):\(schemaReload)"
    }

    private var sceneWithoutOptionsNotice: some View {
        Text("No scene options")
            .font(DesignTokens.Typography.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor
    private func loadWPESceneCustomSettingsSchema() async {
        guard draft.selectedWallpaperType == .scene,
              let descriptor = draft.sceneDescriptor else {
            wpeSceneCustomSettingsSchema = nil
            wpeSceneCustomSettingsResolved = false
            return
        }
        // A memo paints at once; `load()` still re-stats project.json and replaces it when the file changed.
        if let cached = WPESceneProjectSchemaLoader.cachedOutcome(descriptor: descriptor, wpeOrigin: draft.wpeOrigin) {
            wpeSceneCustomSettingsSchema = cached.schema
            wpeSceneSettingsFailure = nil
            wpeSceneCustomSettingsResolved = true
        } else {
            wpeSceneCustomSettingsSchema = nil
            wpeSceneSettingsFailure = nil
            wpeSceneCustomSettingsResolved = false
        }
        let outcome = await WPESceneProjectSchemaLoader.load(
            descriptor: descriptor,
            wpeOrigin: draft.wpeOrigin
        )
        guard !Task.isCancelled else { return }
        if outcome.answersSettings {
            Logger.info("WPESceneCustomSettings: \(outcome.log)", category: .screenManager)
        } else {
            Logger.warning("WPESceneCustomSettings: \(outcome.log)", category: .screenManager)
        }
        wpeSceneCustomSettingsSchema = outcome.schema
        wpeSceneCustomSettingsResolved = outcome.answersSettings
        wpeSceneSettingsFailure = outcome.settingsReadFailure?.reason
    }

    /// Drives schema reloads from the panel rather than the card: the panel is always mounted while HTML properties are visible, so the async read can't deadlock behind an initially empty card body.
    private var wpeProjectCustomSettingsLoadKey: String {
        guard let projectKey = wpeProjectCustomSettingsProjectKey else {
            return "hidden"
        }
        return "\(screen.id):\(projectKey)"
    }

    private var wpeProjectCustomSettingsProjectKey: String? {
        guard draft.selectedWallpaperType == .html,
              case .folder = draft.htmlSource else {
            return nil
        }
        if let originalType = draft.wpeOrigin?.originalType,
           originalType != .web {
            return nil
        }
        return WallpaperEngineProjectIdentity.key(source: draft.htmlSource, origin: draft.wpeOrigin)
    }

    @MainActor
    private func loadWPEProjectCustomSettingsSchema() async {
        guard draft.selectedWallpaperType == .html else {
            wpeProjectCustomSettingsSchema = nil
            return
        }

        let outcome = await WPEProjectCustomSettingsSchemaLoader.load(
            source: draft.htmlSource,
            wpeOrigin: draft.wpeOrigin
        )
        guard !Task.isCancelled else { return }
        if outcome.schema != nil || outcome.isExpectedAbsence {
            Logger.info("WPECustomSettings: \(outcome.log)", category: .screenManager)
        } else {
            Logger.warning("WPECustomSettings: \(outcome.log)", category: .screenManager)
        }
        wpeProjectCustomSettingsSchema = outcome.schema
    }
    #endif

    private var displayGroup: some View {
        GroupBox {
            SettingRow(
                icon: "rectangle.on.rectangle",
                title: "Span All Displays",
                info: "Uses one continuous image instead of a copy on each display."
            ) {
                // Disabled, never hidden: hiding this would strand a persisted `.spanAllDisplays`
                // with no way to see or clear it.
                Toggle("", isOn: spanDisplaysBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(screenManager.screens.count <= 1 && !spanDisplaysBinding.wrappedValue)
                    .accessibilityLabel(Text("Span All Displays"))
            }
        }
        .groupBoxStyle(ContainerGroupBoxStyle())
    }

    private var spanDisplaysBinding: Binding<Bool> {
        Binding(
            get: {
                #if !LITE_BUILD
                if draft.selectedWallpaperType == .scene {
                    return screenManager.getConfiguration(for: screen)?.sceneSpanGroupID != nil
                }
                #endif
                return draft.selectedVideoDisplayMode == .spanAllDisplays
            },
            set: { newValue in
                #if !LITE_BUILD
                if draft.selectedWallpaperType == .scene, let descriptor = draft.sceneDescriptor {
                    if newValue {
                        screenManager.setSceneSpanWallpaper(descriptor: descriptor, origin: draft.wpeOrigin, fitMode: draft.selectedFitMode)
                    } else {
                        screenManager.leaveSceneSpan(for: screen)
                    }
                    return
                }
                #endif
                let target: VideoDisplayMode = newValue ? .spanAllDisplays : .perDisplay
                guard draft.selectedVideoDisplayMode != target else { return }
                draft.selectedVideoDisplayMode = target
                screenManager.updateVideoDisplayMode(target, for: screen)
            }
        )
    }

    private var colorGroup: some View {
        GroupBox {
            CollapsibleSection(
                title: "Color & Filters",
                systemImage: "slider.horizontal.3",
                isExpanded: $isColorExpanded
            ) {
                ColorAdjustmentsView(
                    effectConfig: $draft.effectConfig,
                    videoColorSpace: $draft.videoColorSpace,
                    screen: screen,
                    screenManager: screenManager
                )
            }
        }
        .groupBoxStyle(ContainerGroupBoxStyle())
    }

    private var resetDisplayButton: some View {
        HStack {
            Spacer()
            Button(action: onResetDisplaySettings) {
                Label {
                    Text("Reset Current Display")
                } icon: {
                    Image(systemName: "arrow.counterclockwise.circle")
                        .foregroundStyle(DesignTokens.Colors.Status.danger)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(Text("Resets playback, effects, web options, and scheduling. Keeps the wallpaper, playlist, and bookmarks."))
            Spacer()
        }
        .padding(.top, 2)
    }
}
