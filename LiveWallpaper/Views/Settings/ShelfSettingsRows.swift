import LiveWallpaperCore
import SwiftUI

struct ShelfSettingsRows: View {
    @AppStorage(EditDeskPreferences.shelfStyle, store: .appScoped())
    private var shelfStyleRaw = EditDeskPreferences.shelfStyleDefault.rawValue
    @AppStorage(EditDeskPreferences.launchPage, store: .appScoped())
    private var launchPageRaw = EditDeskPreferences.launchPageDefault.rawValue
    @Environment(\.featureCatalog) private var featureCatalog

    var body: some View {
        rows
    }

    @ViewBuilder
    private var rows: some View {
        SettingRow(icon: "shippingbox", iconColor: .brown, title: "Shelf style") {
            shelfStylePicker
        }

        HoverAutoplayPreviewRow()

        SettingRow(icon: "rectangle.bottomthird.inset.filled", iconColor: .teal, title: "Open at launch") {
            launchPagePicker
        }
    }

    /// `@AppStorage` keeps these as raw strings so an unknown value falls back instead of
    /// crashing; every picker needs the same two-line bridge back to its enum.
    private func choice<T: RawRepresentable<String>>(_ raw: Binding<String>, or fallback: T) -> Binding<T> {
        Binding(get: { T(rawValue: raw.wrappedValue) ?? fallback }, set: { raw.wrappedValue = $0.rawValue })
    }

    private var shelfStylePicker: some View {
        GlassSegmentedPicker(
            selection: choice($shelfStyleRaw, or: EditDeskPreferences.shelfStyleDefault),
            values: ShelfStyle.allCases,
            shell: .flat,
            title: { Self.shelfStyleTitle($0) }
        )
        .frame(width: Self.shelfStylePickerWidth)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Shelf style"))
    }

    /// 2pt of padding round five equal segments, each wide enough for the widest title: Spanish
    /// "Hacia dentro" in the selected (semibold) weight.
    static let shelfStylePickerWidth: CGFloat = 409

    private static func shelfStyleTitle(_ style: ShelfStyle) -> LocalizedStringKey {
        switch style {
        case .facingIn: "Facing In"
        case .crate: "Crate"
        case .folders: "Folders"
        case .fan: "Fan"
        case .focusRow: "Focus Row"
        }
    }

    private var launchPagePicker: some View {
        let workshopAvailable = featureCatalog.isEnabled(.wpeImport)
        let options = LaunchPage.allCases.filter { $0 != .workshop || workshopAvailable }
        let selection = Binding<LaunchPage>(
            get: {
                let stored = LaunchPage(rawValue: launchPageRaw) ?? EditDeskPreferences.launchPageDefault
                return options.contains(stored) ? stored : .home
            },
            set: { launchPageRaw = $0.rawValue }
        )
        return Picker("", selection: selection) {
            ForEach(options, id: \.self) { page in
                Text(Self.launchPageTitle(page)).tag(page)
            }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel(Text("Open at launch"))
    }

    private static func launchPageTitle(_ page: LaunchPage) -> LocalizedStringKey {
        switch page {
        case .home: "Home"
        case .library: "Library"
        case .workshop: "Workshop"
        }
    }
}

struct MainWindowBackgroundRow: View {
    @AppStorage(EditDeskPreferences.background, store: .appScoped())
    private var backgroundRaw = EditDeskPreferences.backgroundDefault.rawValue

    var body: some View {
        SettingRow(icon: "circle.lefthalf.filled", iconColor: .indigo, title: "Main window background") {
            backgroundPicker
        }
    }

    private var backgroundPicker: some View {
        GlassSegmentedPicker(
            selection: Binding(
                get: { EditDeskBackground(rawValue: backgroundRaw) ?? EditDeskPreferences.backgroundDefault },
                set: { backgroundRaw = $0.rawValue }
            ),
            values: EditDeskBackground.allCases,
            shell: .flat,
            title: { Self.backgroundTitle($0) }
        )
        .frame(width: DesignTokens.Settings.segmentedPickerWidth)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Main window background"))
    }

    private static func backgroundTitle(_ background: EditDeskBackground) -> LocalizedStringKey {
        switch background {
        case .opaque: "Solid"
        case .frosted: "Frosted"
        }
    }
}

struct LiquidGlassRow: View {
    @AppStorage(EditDeskPreferences.liquidGlass, store: .appScoped()) private var enabled = true

    var body: some View {
        SettingRow(icon: "drop.halffull", iconColor: .cyan, title: "Liquid Glass") {
            Toggle("", isOn: $enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(Text("Liquid Glass"))
        }
        .onChange(of: enabled) { _, on in LiquidGlassPreference.shared.isEnabled = on }
    }
}

struct HomeRipplesRow: View {
    @AppStorage(EditDeskPreferences.homeRipples, store: .appScoped())
    private var homeRipples = EditDeskPreferences.homeRipplesDefault

    var body: some View {
        SettingRow(icon: "water.waves", iconColor: .teal, title: "Home background ripples") {
            Toggle("", isOn: $homeRipples)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(Text("Home background ripples"))
        }
    }
}

/// A view of its own so it renders without the Edit Desk flag that gates `ShelfSettingsRows`.
struct HoverAutoplayPreviewRow: View {
    @AppStorage(EditDeskPreferences.hoverAutoplayPreview, store: .appScoped())
    private var hoverAutoplayPreview = EditDeskPreferences.hoverAutoplayPreviewDefault

    var body: some View {
        SettingRow(
            icon: "play.circle",
            iconColor: .mint,
            title: "Autoplay preview on hover",
            info: "A card's GIF preview plays when the pointer rests on it, but not while Reduce Motion is on."
        ) {
            Toggle("", isOn: $hoverAutoplayPreview)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(Text("Autoplay preview on hover"))
        }
    }
}
