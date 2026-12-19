#if !LITE_BUILD
import LiveWallpaperCore
import SwiftUI

struct WPEProjectCustomSettingsCard: View {
    private typealias ValueLogic = PropertyValueLogic

    var screen: Screen
    var schema: WallpaperEngineProjectPropertySchema
    var projectKey: String?
    @Binding var config: HTMLConfig

    @Environment(ScreenManager.self) private var screenManager
    @AppStorage("Inspector.WPEProjectCustomSettingsExpanded", store: .appScoped()) private var isExpanded = true
    @AppStorage(webInteractionAcknowledgedKey, store: .appScoped()) private var webInteractionAcknowledged = false
    @State private var pendingEnable = false
    @State private var toggledSections: Set<String> = []
    @State private var translator = WPEPropertyLabelTranslator()

    var body: some View {
        GroupBox {
            CollapsibleSection(
                title: "Project Custom Settings",
                systemImage: "slider.horizontal.3",
                isExpanded: $isExpanded,
                trailingAccessory: { resetAccessory(for: schema) }
            ) {
                VStack(spacing: 8) {
                    gateNotices(for: schema)
                    propertyList(for: schema)
                }
            }
        }
        .groupBoxStyle(ContainerGroupBoxStyle())
        .wpePropertyLabelTranslation(translator)
        .onAppear { translator.enqueue(schema: schema) }
        .onChange(of: schema) { _, next in translator.enqueue(schema: next) }
        .webInteractionConfirmation(isPresented: $pendingEnable) {
            webInteractionAcknowledged = true
            enableInteraction()
        }
    }

    @ViewBuilder
    private func resetAccessory(for schema: WallpaperEngineProjectPropertySchema) -> some View {
        if hasOverrides(for: schema) {
            Button(action: { resetOverrides(for: schema) }) {
                Image(systemName: "arrow.counterclockwise")
                    .font(DesignTokens.Typography.captionEmphasized)
                    .foregroundStyle(DesignTokens.Colors.Status.danger)
            }
            .buttonStyle(.borderless)
            .help(Text("Reset project custom settings"))
            .accessibilityLabel(Text("Reset project custom settings"))
        }
    }

    @ViewBuilder
    private func gateNotices(for schema: WallpaperEngineProjectPropertySchema) -> some View {
        if !config.allowJavaScript {
            WPEProjectNotice(
                icon: "curlybraces",
                text: "JavaScript is off. Project settings cannot be applied."
            )
            Divider()
        } else if needsMouseInput(schema), !config.allowMouseInteraction {
            HStack(spacing: 8) {
                WPEProjectNotice(
                    icon: "cursorarrow.click",
                    text: "Interaction is off; mouse options may not respond."
                )

                Button("Enable") {
                    if webInteractionAcknowledged {
                        enableInteraction()
                    } else {
                        pendingEnable = true
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }
            Divider()
        }

        if config.muteAudio, needsAudio(schema) {
            WPEProjectNotice(
                icon: "speaker.slash",
                text: "Audio is muted."
            )
            Divider()
        }
    }

    private func propertyList(for schema: WallpaperEngineProjectPropertySchema) -> some View {
        let values = schema.effectiveValues(overrides: projectOverrides)
        let rows = Self.rows(schema: schema, overrides: projectOverrides, toggledSections: toggledSections)

        return VStack(spacing: 8) {
            ForEach(rows) { row in
                switch row {
                case let .sectionHeader(section):
                    WPEPropertySectionHeader(
                        title: section.title,
                        isExpanded: section.opensByDefault != toggledSections.contains(section.id),
                        translator: translator
                    ) {
                        toggledSections.formSymmetricDifference([section.id])
                    }
                case let .property(property):
                    propertyView(for: property, values: values)
                        .disabled(!config.allowJavaScript)
                }

                if row.id != rows.last?.id {
                    Divider()
                }
            }
        }
    }

    static func rows(
        schema: WallpaperEngineProjectPropertySchema,
        overrides: [String: WallpaperEngineProjectPropertyValue],
        toggledSections: Set<String>
    ) -> [WPEProjectSettingsPresentation.SettingsRow] {
        let presentation = WPEProjectSettingsPresentation(
            schema: schema, overrides: overrides, isInteractive: { !$0.isLayout && $0 != .unsupported }
        )
        let expanded = presentation.sections.filter { $0.opensByDefault != toggledSections.contains($0.id) }.map(\.id)
        return presentation.rows(expandedSectionIDs: Set(expanded))
    }

    @ViewBuilder
    private func propertyView(
        for property: WallpaperEngineProjectPropertySchema.Property,
        values: [String: WallpaperEngineProjectPropertyValue]
    ) -> some View {
        let title = translator.displayText(for: property.displayText)
        let titleHelp = translator.helpText(for: property.displayText)
        switch property.type {
        case .bool:
            SettingRow(icon: WPEPropertyRowIcon.symbol(for: property.type), verbatimTitle: title) {
                Toggle("", isOn: boolBinding(for: property))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(title)
            }
            .wpeAuthorLabelHelp(titleHelp)
        case .slider:
            SettingRow(icon: WPEPropertyRowIcon.symbol(for: property.type), verbatimTitle: title) {
                CoalescedSlider(
                    value: numberBinding(for: property).wrappedValue,
                    in: ValueLogic.sliderRange(for: property),
                    quantizationStep: ValueLogic.sliderStep(for: property),
                    owner: [AnyHashable(screen.id), AnyHashable(projectKey ?? "")],
                    accessibilityLabel: Text(verbatim: title),
                    accessibilityValue: { Text(verbatim: ValueLogic.formattedNumber($0, for: property)) },
                    write: { numberBinding(for: property).wrappedValue = $0 },
                    readout: { live in
                        Text(verbatim: ValueLogic.formattedNumber(live, for: property))
                            .font(DesignTokens.Typography.metric)
                            .foregroundStyle(.secondary)
                            .frame(width: DesignTokens.Inspector.sliderValueWidth, alignment: .trailing)
                    }
                )
            }
            .wpeAuthorLabelHelp(titleHelp)
        case .combo:
            let currentValue = ValueLogic.value(for: property, in: values)
            SettingRow(icon: WPEPropertyRowIcon.symbol(for: property.type), verbatimTitle: title) {
                WPEProjectComboPicker(
                    property: property, currentValue: currentValue,
                    selection: valueBinding(for: property), title: title,
                    displayLabel: translator.displayText(for:)
                )
            }
            .wpeAuthorLabelHelp(titleHelp)
        case .color:
            SettingRow(icon: WPEPropertyRowIcon.symbol(for: property.type), verbatimTitle: title) {
                ColorPicker("", selection: colorBinding(for: property), supportsOpacity: false)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel(title)
            }
            .wpeAuthorLabelHelp(titleHelp)
        case .textinput:
            SettingRow(icon: WPEPropertyRowIcon.symbol(for: property.type), verbatimTitle: title) {
                TextField("", text: stringBinding(for: property))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 132)
                    .controlSize(.small)
                    .accessibilityLabel(title)
            }
            .wpeAuthorLabelHelp(titleHelp)
        case .file, .directory, .sceneTexture, .userShortcut:
            SettingRow(
                icon: WPEPropertyRowIcon.symbol(for: property.type),
                iconColor: .secondary,
                verbatimTitle: title,
                subtitle: property.type == .userShortcut
                    ? "Disabled for security"
                    : "Not supported on macOS yet"
            ) {
                EmptyView()
            }
            .disabled(true)
            .opacity(DesignTokens.Opacity.disabledContent)
            .wpeAuthorLabelHelp(titleHelp)
        case .text, .title, .image, .divider:
            WPEProjectLayoutRow(property: property, text: title)
                .wpeAuthorLabelHelp(titleHelp)
        case .group, .groupEnd, .unsupported:
            EmptyView()
        }
    }

    private func valueBinding(
        for property: WallpaperEngineProjectPropertySchema.Property
    ) -> Binding<WallpaperEngineProjectPropertyValue> {
        Binding(
            get: {
                projectOverrides[property.key]
                    ?? property.defaultValue
                    ?? ValueLogic.fallbackValue(for: property)
            },
            set: { setProjectValue($0, for: property) }
        )
    }

    private func boolBinding(
        for property: WallpaperEngineProjectPropertySchema.Property
    ) -> Binding<Bool> {
        Binding(
            get: { valueBinding(for: property).wrappedValue.boolValue ?? false },
            set: { setProjectValue(.bool($0), for: property) }
        )
    }

    private func numberBinding(
        for property: WallpaperEngineProjectPropertySchema.Property
    ) -> Binding<Double> {
        Binding(
            get: {
                let raw = valueBinding(for: property).wrappedValue.numberValue
                    ?? property.minimum
                    ?? 0
                return ValueLogic.clamp(raw, to: ValueLogic.sliderRange(for: property))
            },
            set: { setProjectValue(.number(ValueLogic.normalizedSliderValue($0, for: property)), for: property) }
        )
    }

    private func stringBinding(
        for property: WallpaperEngineProjectPropertySchema.Property
    ) -> Binding<String> {
        Binding(
            get: { valueBinding(for: property).wrappedValue.stringValue },
            set: { setProjectValue(.string($0), for: property) }
        )
    }

    private func colorBinding(
        for property: WallpaperEngineProjectPropertySchema.Property
    ) -> Binding<CGColor> {
        Binding(
            get: { ValueLogic.cgColor(from: valueBinding(for: property).wrappedValue.stringValue) },
            set: { setProjectValue(.string(ValueLogic.colorString(from: $0)), for: property) }
        )
    }

    private func setProjectValue(
        _ value: WallpaperEngineProjectPropertyValue,
        for property: WallpaperEngineProjectPropertySchema.Property
    ) {
        var next = config
        var overrides = next.projectWallpaperEngineProperties(forProjectKey: projectKey)
        if ValueLogic.matchesDefault(value: value, for: property) {
            overrides.removeValue(forKey: property.key)
        } else {
            overrides[property.key] = value
        }
        next.setWallpaperEngineProjectProperties(overrides, forProjectKey: projectKey)
        apply(next)
    }

    private func apply(_ next: HTMLConfig) {
        $config.writingThrough(\.self) { screenManager.updateHTMLConfig($0, for: screen) }.wrappedValue = next
    }

    private func enableInteraction() {
        var next = config
        next.allowMouseInteraction = true
        apply(next)
    }

    private func resetOverrides(for schema: WallpaperEngineProjectPropertySchema) {
        let keys = Set(schema.properties.map(\.key))
        var next = config
        let overrides = next.projectWallpaperEngineProperties(forProjectKey: projectKey).filter {
            !keys.contains($0.key)
        }
        next.setWallpaperEngineProjectProperties(overrides, forProjectKey: projectKey)
        apply(next)
    }

    private func hasOverrides(for schema: WallpaperEngineProjectPropertySchema) -> Bool {
        let keys = Set(schema.properties.map(\.key))
        return projectOverrides.keys.contains { keys.contains($0) }
    }

    private var projectOverrides: [String: WallpaperEngineProjectPropertyValue] {
        config.projectWallpaperEngineProperties(forProjectKey: projectKey)
    }

    private func needsMouseInput(_ schema: WallpaperEngineProjectPropertySchema) -> Bool {
        schema.properties.contains { property in
            let text = "\(property.key) \(property.displayText)".lowercased()
            return text.contains("mouse")
                || text.contains("click")
                || text.contains("cursor")
                || text.contains("headpat")
                || text.contains("tracking")
                || text.contains("hitbox")
        }
    }

    private func needsAudio(_ schema: WallpaperEngineProjectPropertySchema) -> Bool {
        schema.properties.contains { property in
            let text = "\(property.key) \(property.displayText)".lowercased()
            return text.contains("audio")
                || text.contains("music")
                || text.contains("bgm")
                || text.contains("sound")
                || text.contains("voice")
                || text.contains("volume")
        }
    }
}

#endif
