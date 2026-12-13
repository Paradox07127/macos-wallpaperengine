import SwiftUI

public struct SettingRowTitleBadge {
    let systemImage: String
    let tint: Color
    let accessibilityLabel: Text
    public init(systemImage: String, tint: Color, accessibilityLabel: Text) {
        self.systemImage = systemImage
        self.tint = tint
        self.accessibilityLabel = accessibilityLabel
    }
}

public enum SettingRowIconTint {
    /// `status == .secondary` means a neutral state (idle, pending), which keeps the row's own color.
    public static func resolve(isOn: Bool, status: Color, brand: Color) -> Color {
        guard isOn else { return .secondary }
        return status == .secondary ? brand : status
    }
}

public enum SettingRowIconStyle: String, CaseIterable, Sendable {
    case color
    case monochrome
    case hidden
}

public extension EnvironmentValues {
    @Entry var settingRowIconStyle: SettingRowIconStyle = .color
}

/// Subtitles carry current state; static explanations go in `info`.
public struct SettingRow<Content: View>: View {
    let icon: String
    let iconColor: Color
    let title: Text
    /// The catalog key a settings search finds this row by; nil for verbatim titles.
    let titleKey: LocalizedStringKey?
    let titleBadge: SettingRowTitleBadge?
    let subtitle: Text?
    let info: String.LocalizationValue?
    let content: Content
    /// Set for subtitles carrying a runtime value rather than prose: a value stays on
    /// one line so a long path can't make its row taller.
    let subtitleIsValue: Bool
    /// Full text of a truncated value subtitle, for hover.
    let subtitleHelp: String?
    @Environment(\.settingRowIconStyle) private var iconStyle

    public init(
        icon: String,
        iconColor: Color = .accentColor,
        title: LocalizedStringKey,
        titleBadge: SettingRowTitleBadge? = nil,
        subtitle: LocalizedStringKey? = nil,
        info: String.LocalizationValue? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = Text(title)
        titleKey = title
        self.titleBadge = titleBadge
        self.subtitle = subtitle.map { Text($0) }
        self.info = info
        self.content = content()
        self.subtitleIsValue = false
        self.subtitleHelp = nil
    }

    /// The value is rendered verbatim — never looked up in the localization catalog —
    /// and middle-truncated to one line.
    public init(
        icon: String,
        iconColor: Color = .accentColor,
        title: LocalizedStringKey,
        valueSubtitle: String?,
        titleBadge: SettingRowTitleBadge? = nil,
        info: String.LocalizationValue? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = Text(title)
        titleKey = title
        self.titleBadge = titleBadge
        self.subtitle = valueSubtitle.map { Text(verbatim: $0) }
        self.info = info
        self.content = content()
        self.subtitleIsValue = true
        self.subtitleHelp = valueSubtitle
    }

    /// For already-resolved strings that must NOT be re-looked-up in the catalog; the
    /// distinct `verbatim*` labels avoid overload ambiguity with the `LocalizedStringKey` init.
    public init(
        icon: String,
        iconColor: Color = .accentColor,
        verbatimTitle: String,
        verbatimSubtitle: String? = nil,
        titleBadge: SettingRowTitleBadge? = nil,
        info: String.LocalizationValue? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = Text(verbatim: verbatimTitle)
        titleKey = nil
        self.titleBadge = titleBadge
        self.subtitle = verbatimSubtitle.map { Text(verbatim: $0) }
        self.info = info
        self.content = content()
        self.subtitleIsValue = false
        self.subtitleHelp = nil
    }

    public init(
        icon: String,
        iconColor: Color = .accentColor,
        verbatimTitle: String,
        subtitle: LocalizedStringKey,
        titleBadge: SettingRowTitleBadge? = nil,
        info: String.LocalizationValue? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = Text(verbatim: verbatimTitle)
        titleKey = nil
        self.titleBadge = titleBadge
        self.subtitle = Text(subtitle)
        self.info = info
        self.content = content()
        self.subtitleIsValue = false
        self.subtitleHelp = nil
    }

    public var body: some View {
        HStack(alignment: .center, spacing: DesignTokens.Spacing.sm) {
            switch iconStyle {
            case .color:
                ZStack {
                    RoundedRectangle(cornerRadius: DesignTokens.Corner.sm, style: .continuous)
                        .fill(iconColor.opacity(0.15))
                        .frame(width: 24, height: 24)
                    Image(systemName: icon)
                        .font(DesignTokens.Typography.subheadline.weight(.medium))
                        .foregroundStyle(iconColor)
                }
                .accessibilityHidden(true)
            case .monochrome:
                Image(systemName: icon)
                    .font(DesignTokens.Typography.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            case .hidden:
                EmptyView()
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    title
                        .font(DesignTokens.Typography.body.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    if let titleBadge {
                        Image(systemName: titleBadge.systemImage)
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(titleBadge.tint)
                            .accessibilityLabel(titleBadge.accessibilityLabel)
                    }
                    if let info {
                        InfoTooltipButton(text: info)
                    }
                }
                if let subtitle = subtitle {
                    if subtitleIsValue {
                        subtitle
                            .font(DesignTokens.Typography.subheadline)
                            .foregroundStyle(.secondary)
                            .marqueeOnHover()
                            .help(Text(verbatim: subtitleHelp ?? ""))
                    } else {
                        subtitle
                            .font(DesignTokens.Typography.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            content
        }
        .controlSize(.small)
        .padding(.vertical, DesignTokens.Spacing.xs)
        .settingsSearchRow(titleKey)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .atlasRole("SettingRow")
    }
}

public struct InfoTooltipButton: View {
    let text: String.LocalizationValue
    @State private var isPresentingPopover = false
    @AppStorage(AppLanguagePreference.storageKey) private var rawPreference = AppLanguagePreference.system.rawValue

    public init(text: String.LocalizationValue) {
        self.text = text
    }

    public var body: some View {
        Button {
            isPresentingPopover.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(.tertiary)
                .frame(
                    width: DesignTokens.iconButtonDiameter(.small),
                    height: DesignTokens.iconButtonDiameter(.small)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .atlasRole("InfoTooltipButton")
        // Gives back the hit area's growth over the 12pt glyph so row height and spacing stay put.
        .padding(-DesignTokens.Spacing.xs)
        .help(localizedText)
        .accessibilityLabel(Text("More information"))
        .accessibilityHint(Text(verbatim: localizedText))
        .popover(isPresented: $isPresentingPopover, arrowEdge: .top) {
            AppLanguageScope(defaults: .standard) {
                Text(verbatim: localizedText)
                    .font(DesignTokens.Typography.callout)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 280, alignment: .leading)
                    .padding(DesignTokens.Spacing.md)
            }
        }
    }

    private var localizedText: String {
        let preference = AppLanguagePreference(rawValue: rawPreference) ?? .system
        return String(
            localized: text,
            bundle: preference.localizationBundle(in: .main),
            locale: preference.locale
        )
    }
}
