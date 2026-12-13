import LiveWallpaperCore
import SwiftUI

enum CardBadgeGroupToggle {
    static func binding(_ members: [Binding<Bool>]) -> Binding<Bool> {
        Binding(
            get: { members.contains(where: \.wrappedValue) },
            set: { isOn in members.forEach { $0.wrappedValue = isOn } }
        )
    }
}

struct WorkshopBadgeSection: View {
    @AppStorage(CardBadgeSettings.showsRating, store: .appScoped()) private var showsRating = true
    @AppStorage(CardBadgeSettings.showsResolution, store: .appScoped()) private var showsResolution = true
    @AppStorage(CardBadgeSettings.showsInLibrary, store: .appScoped()) private var showsInLibrary = true
    @AppStorage(CardBadgeSettings.showsUpdate, store: .appScoped()) private var showsUpdate = true
    @AppStorage(CardBadgeSettings.showsInUse, store: .appScoped()) private var showsInUse = true

    var body: some View {
        Section {
            SettingRow(
                icon: "star",
                iconColor: .yellow,
                title: "Info badges",
                valueSubtitle: Self.badgeNames([
                    String(localized: "Rating", bundle: .appLanguage, comment: "Thumbnail badge switch: the Workshop star rating."),
                    String(localized: "Resolution", bundle: .appLanguage, comment: "Workshop tag group."),
                ])
            ) {
                Toggle("", isOn: CardBadgeGroupToggle.binding([$showsRating, $showsResolution]))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel(Text("Info badges"))
            }

            SettingRow(
                icon: "checkmark.circle",
                iconColor: .green,
                title: "Status badges",
                valueSubtitle: Self.badgeNames([
                    String(localized: "Already installed", bundle: .appLanguage, comment: "Thumbnail badge switch: the item is already installed."),
                    String(localized: "Update available", bundle: .appLanguage, comment: "A11y: the installed item has a newer version on Steam."),
                    String(localized: "Currently in use", bundle: .appLanguage, comment: "A11y: this wallpaper is the active one."),
                ])
            ) {
                Toggle("", isOn: CardBadgeGroupToggle.binding([$showsInLibrary, $showsUpdate, $showsInUse]))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel(Text("Status badges"))
            }
        } header: {
            SettingsSearchSectionHeader("Thumbnail badges", anchor: .workshopBadges)
        }
    }

    private static func badgeNames(_ names: [String]) -> String {
        names.formatted(.list(type: .and).locale(AppLanguagePreference.current.locale))
    }
}
