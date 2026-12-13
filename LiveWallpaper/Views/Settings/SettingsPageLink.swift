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
                button(Text(LocalizedStringKey(item.title))) {
                    if let router {
                        link.open(in: router)
                    }
                }
                .accessibilityHint(Text("Open settings category"))
            }
        case let .display(id, name, section):
            button(Text(verbatim: name)) { router?.showDetail(id, section: section) }
        }
    }

    private func button(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                title
                Image(systemName: "chevron.right")
                    .imageScale(.small)
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .fixedSize()
    }
}

struct DisplayPageLinks: View {
    let screens: [Screen]
    let section: DetailSection

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DesignTokens.Spacing.md) { links }
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) { links }
        }
    }

    private var links: some View {
        ForEach(screens) { screen in
            SettingsPageLink(display: screen.id, name: screen.name, section: section)
        }
    }
}
