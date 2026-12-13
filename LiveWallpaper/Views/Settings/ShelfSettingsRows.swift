import LiveWallpaperCore
import SwiftUI

struct ShelfSettingsRows: View {
    @AppStorage(EditDeskPreferences.shelfStyle, store: .appScoped())
    private var shelfStyleRaw = EditDeskPreferences.shelfStyleDefault.rawValue
    @AppStorage(EditDeskPreferences.homeDefaultState, store: .appScoped())
    private var homeDefaultRaw = EditDeskPreferences.homeDefaultStateDefault.rawValue
    @AppStorage(EditDeskPreferences.libraryOrder, store: .appScoped())
    private var libraryOrderRaw = EditDeskPreferences.libraryOrderDefault.rawValue

    var body: some View {
        rows
    }

    @ViewBuilder
    private var rows: some View {
        SettingRow(icon: "shippingbox", iconColor: .brown, title: "Shelf style") {
            shelfStylePicker
        }

        SettingRow(icon: "arrow.up.arrow.down", iconColor: .orange, title: "Wallpaper order") {
            libraryOrderPicker
        }

        HoverAutoplayPreviewRow()

        SettingRow(icon: "rectangle.bottomthird.inset.filled", iconColor: .teal, title: "Home opens as") {
            homeDefaultPicker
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

    private var libraryOrderPicker: some View {
        Picker("", selection: choice($libraryOrderRaw, or: EditDeskPreferences.libraryOrderDefault)) {
            ForEach(SavedLibraryModel.Sort.allCases, id: \.self) { order in
                Text(LibraryChipsRow.sortTitle(order)).tag(order)
            }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel(Text("Wallpaper order"))
    }

    private var homeDefaultPicker: some View {
        Picker("", selection: choice($homeDefaultRaw, or: EditDeskPreferences.homeDefaultStateDefault)) {
            ForEach(HomeDefaultState.allCases, id: \.self) { option in
                Text(Self.homeDefaultTitle(option)).tag(option)
            }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel(Text("Home opens as"))
    }

    private static func homeDefaultTitle(_ state: HomeDefaultState) -> LocalizedStringKey {
        switch state {
        case .hidden: "Hidden shelf"
        case .halfOpen: "Half-open shelf"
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
