import CoreGraphics
import LiveWallpaperCore
import SwiftUI

enum SettingsCrossLink: CaseIterable {
    case weatherLocation
    case storageOverview
    case systemWallpaperStorage
    case sceneResources

    var destination: SettingsNavigation {
        switch self {
        case .weatherLocation: .integrations
        case .storageOverview: .storage
        case .systemWallpaperStorage: .systemWallpaper
        case .sceneResources: .workshopSetup
        }
    }

    var anchor: SettingsSearchAnchor {
        switch self {
        case .weatherLocation: .integrationsWeather
        case .storageOverview: .storageDashboard
        case .systemWallpaperStorage: .systemWallpaperStorage
        case .sceneResources: .workshopAssets
        }
    }

    func isAvailable(in catalog: FeatureCatalog) -> Bool {
        SettingsNavigation.availableItems(capabilities: catalog.capabilities).contains { $0.destination == destination }
    }

    @MainActor
    func open(in router: EditDeskRouter) {
        router.openSettings(destination, anchor: anchor)
    }
}

struct SettingsPageLink: View {
    private enum Target {
        case settings(SettingsCrossLink)
        case display(id: CGDirectDisplayID, name: String, section: DetailSection)
    }

    private let target: Target
    @State private var isHovered = false
    @Environment(EditDeskRouter.self) private var router: EditDeskRouter?
    @Environment(\.featureCatalog) private var featureCatalog

    init(_ link: SettingsCrossLink) {
        target = .settings(link)
    }

    init(display id: CGDirectDisplayID, name: String, section: DetailSection) {
        target = .display(id: id, name: name, section: section)
    }

    var body: some View {
        switch target {
        case let .settings(link):
            if link.isAvailable(in: featureCatalog),
               let item = SettingsNavigation.allItems.first(where: { $0.destination == link.destination }) {
                let page = Text(LocalizedStringKey(item.title))
                button(link == .weatherLocation ? Text("Weather Location") : page) {
                    if let router {
                        link.open(in: router)
                    }
                }
                .accessibilityLabel(Text("Open \(page) Settings"))
            }
        case let .display(id, name, section):
            button(Text(verbatim: name), systemImage: "display") { router?.showDetail(id, section: section) }
                .accessibilityLabel(Text("Go to \(name)"))
        }
    }

    private func button(_ title: Text, systemImage: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                title
                Image(systemName: "chevron.right")
                    .imageScale(.small)
            }
            .font(DesignTokens.Typography.subheadline)
            .foregroundStyle(DesignTokens.Colors.accent)
            .underline(isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .fixedSize()
    }
}

struct DisplayPageLinks: View {
    let screens: [Screen]
    let section: DetailSection
    @Environment(EditDeskRouter.self) private var router: EditDeskRouter?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DesignTokens.Spacing.md) {
                ForEach(screens) { screen in
                    SettingsPageLink(display: screen.id, name: screen.name, section: section)
                }
            }
            Menu("Displays") {
                ForEach(screens) { screen in
                    Button { router?.showDetail(screen.id, section: section) } label: {
                        Label { Text(verbatim: screen.name) } icon: { Image(systemName: "display") }
                    }
                }
            }
            .controlSize(.small)
            .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
