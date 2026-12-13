import LiveWallpaperCore
import SwiftUI

struct NavPill: View {
    @Binding var selection: EditDeskRouter.Page
    let workshopAvailable: Bool

    static func items(workshopAvailable: Bool) -> [EditDeskRouter.Page] {
        [.home, .library, .schemes] + (workshopAvailable ? [.workshop] : [])
    }

    var body: some View {
        GlassSegmentedPicker(
            selection: $selection,
            values: Self.items(workshopAvailable: workshopAvailable),
            shell: .editDesk
        ) { item, _ in
            let label = Text(Self.title(for: item))
                .font(DesignTokens.EditDesk.Typography.navItem)
                .foregroundStyle(DesignTokens.Colors.textPrimary)
            if item == .schemes {
                label
                    .help(Text("Display setups you saved"))
                    .accessibilityHint(Text("Display setups you saved"))
            } else {
                label
            }
        }
        .fixedSize()
    }

    static func title(for item: EditDeskRouter.Page) -> LocalizedStringKey {
        switch item {
        case .home: "Overview"
        case .library: "Wallpaper Library"
        case .schemes: "Schemes"
        case .workshop: "Workshop"
        case .settings: "Settings"
        }
    }
}
