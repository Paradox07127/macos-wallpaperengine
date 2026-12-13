#if !LITE_BUILD
import AppKit
import LiveWallpaperCore
import SwiftUI

/// Main-actor isolated because `LocalizedStringKey` is not `Sendable`.
@MainActor
enum WorkshopLegalContent {
    struct Point: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let body: LocalizedStringKey
    }

    struct Reference: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let url: URL
    }

    static let points: [Point] = [
        Point(
            id: "files",
            title: "File access",
            body: "Loomscreen never asks for Full Disk Access. Library access comes from one folder you choose, stored as a security-scoped bookmark."
        ),
        Point(
            id: "signIn",
            title: "Steam sign-in",
            body: "Your Steam password and Steam Guard codes go to SteamCMD only. Loomscreen never stores them, and never sends them anywhere else."
        ),
        Point(
            id: "apiKey",
            title: "Web API key",
            body: "The Web API key is stored in this Mac's login keychain and is never synced. Forgetting it here does not revoke it; do that at steamcommunity.com/dev/apikey."
        ),
        Point(
            id: "requests",
            title: "Where requests go",
            body: "Workshop requests go straight to Valve over HTTPS. Nothing is sent to Loomscreen, and Loomscreen runs no server of its own."
        ),
        Point(
            id: "assets",
            title: "Wallpaper Engine assets",
            body: "Scene resources are read only. Loomscreen never modifies a Wallpaper Engine install, and downloading one requires a Steam account that already owns it."
        )
    ]

    static let references: [Reference] = [
        Reference(id: "tou", title: "Steam Web API Terms of Use", url: SteamWebAPIKeyLinks.terms),
        Reference(id: "limited", title: "About Limited Accounts", url: SteamWebAPIKeyLinks.limitedAccounts)
    ]
}

struct WorkshopLegalSection: View {
    @State private var fold = WorkshopSettingsFold(anchor: .workshopLegal)
    @Environment(\.settingsSearchMarks) private var searchMarks
    @Environment(\.settingsSearchRequest) private var searchRequest

    var body: some View {
        Section {
            DisclosureDivider(
                Text(fold.isExpanded ? "Hide details" : "Show details"),
                isExpanded: Binding(get: { fold.isExpanded }, set: { fold.setByUser($0) })
            )
            .onChange(of: searchMarks, initial: true) { _, marks in fold.reveal(marks) }
            // Picking the same result again leaves the marks equal, so the pick itself has to reopen the fold.
            .onChange(of: searchRequest) { fold.reveal(searchMarks) }

            if fold.isExpanded {
                ForEach(WorkshopLegalContent.points) { point in
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        Text(point.title)
                            .font(DesignTokens.Typography.bodyEmphasized)
                        Text(point.body)
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .settingsSearchRow(point.title)
                }

                HStack(spacing: DesignTokens.Spacing.md) {
                    ForEach(WorkshopLegalContent.references) { reference in
                        ExternalLinkButton(reference.title) {
                            NSWorkspace.shared.open(reference.url)
                        }
                        .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
            }
        } header: {
            SettingsSearchSectionHeader("Privacy & terms", anchor: .workshopLegal)
        }
    }
}
#endif
