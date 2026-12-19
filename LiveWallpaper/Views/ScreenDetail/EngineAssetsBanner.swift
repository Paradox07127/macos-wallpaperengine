#if !LITE_BUILD
import LiveWallpaperCore
import SwiftUI

struct EngineAssetsBanner: View {
    /// Applied only while the banner shows, so a hidden banner takes no room.
    var margins = EdgeInsets(
        top: DesignTokens.Spacing.lg, leading: DesignTokens.Spacing.xl, bottom: 0, trailing: DesignTokens.Spacing.xl
    )
    @Environment(\.featureCatalog) private var featureCatalog
    @State private var engineAssets = WPEEngineAssetsLibrary.shared
    @State private var engineInstaller = WPEEngineAssetsInstaller.shared
    @Environment(WorkshopSetupController.self) private var setupController

    static func shouldShow(isFeatureEnabled: Bool, hasEngineAssets: Bool) -> Bool {
        isFeatureEnabled && !hasEngineAssets
    }

    enum Notice: Equatable {
        case missing
        case outdatedDownload
        case updateFailed(String)
        case outdatedLinked
    }

    static func notice(
        isFeatureEnabled: Bool, hasEngineAssets: Bool, hasOutdatedAssets: Bool, hasManagedInstall: Bool, updateFailure: String? = nil
    ) -> Notice? {
        if shouldShow(isFeatureEnabled: isFeatureEnabled, hasEngineAssets: hasEngineAssets) { return .missing }
        guard isFeatureEnabled, hasOutdatedAssets else { return nil }
        guard hasManagedInstall else { return .outdatedLinked }
        return updateFailure.map(Notice.updateFailed) ?? .outdatedDownload
    }

    private var notice: Notice? {
        Self.notice(
            isFeatureEnabled: featureCatalog.isEnabled(.wpeImport),
            hasEngineAssets: WorkshopStepState.hasEngineAssets(
                library: engineAssets,
                installer: engineInstaller
            ),
            hasOutdatedAssets: engineAssets.hasOutdatedAssets,
            hasManagedInstall: engineInstaller.hasManagedInstall,
            updateFailure: {
                if case let .failed(message) = engineInstaller.phase { return message }
                return nil
            }()
        )
    }

    var body: some View {
        if let notice {
            Group {
                switch notice {
                case .missing:
                    InlineNoticeBanner(
                        tint: DesignTokens.Colors.Status.warning,
                        symbol: "shippingbox.and.arrow.backward",
                        title: Text("Wallpaper Engine assets aren't set up"),
                        message: Text("Missing shared assets may leave parts of a scene invisible."),
                        surface: .content
                    ) {
                        Button(action: openAssetsSettings) {
                            Label("Get Assets", systemImage: "arrow.right")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityHint(Text("Opens the Workshop settings page to download or link Wallpaper Engine assets"))
                    }
                case .outdatedDownload, .updateFailed:
                    let failure: String? = if case let .updateFailed(message) = notice { message } else { nil }
                    InlineNoticeBanner(
                        tint: failure == nil ? DesignTokens.Colors.Status.warning : DesignTokens.Colors.Status.danger,
                        symbol: failure == nil ? "exclamationmark.arrow.triangle.2.circlepath" : "exclamationmark.triangle",
                        title: failure == nil ? attentionTitle : Text("Couldn't update Wallpaper Engine assets"),
                        message: (setupController.engineAssetsError ?? failure).map { Text(verbatim: $0) } ?? downloadAttentionMessage,
                        surface: .content
                    ) {
                        Button {
                            setupController.downloadEngineAssets()
                        } label: {
                            Label("Update Assets", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(engineInstaller.isBusy || setupController.isPreflightingDownload)
                        .accessibilityHint(Text("Downloads the current Wallpaper Engine assets"))
                    }
                case .outdatedLinked:
                    InlineNoticeBanner(
                        tint: DesignTokens.Colors.Status.warning,
                        symbol: "exclamationmark.arrow.triangle.2.circlepath",
                        title: attentionTitle,
                        message: linkedAttentionMessage,
                        surface: .content
                    ) {
                        Button(action: openAssetsSettings) {
                            Label("View Assets", systemImage: "arrow.right")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityHint(Text("Opens the Workshop settings page for Wallpaper Engine assets"))
                    }
                }
            }
            .transition(.opacity)
            .padding(margins)
            .task {
                engineInstaller.refreshManagedInstallState()
            }
        }
    }

    private var attentionTitle: Text {
        switch engineAssets.releaseHealth {
        case .unreadable: Text("Wallpaper Engine assets can't be read")
        case .incomplete: Text("Wallpaper Engine assets are incomplete")
        case .current, .obsolete: Text("Wallpaper Engine assets are out of date")
        }
    }

    private var downloadAttentionMessage: Text {
        switch engineAssets.releaseHealth {
        case .unreadable, .incomplete: Text("Some files Wallpaper Engine 2.9 needs are missing or unreadable. Download the assets again so scenes render as intended.")
        case .current, .obsolete: Text("Scenes follow Wallpaper Engine 2.9. Update the downloaded assets so scenes render as intended.")
        }
    }

    private var linkedAttentionMessage: Text {
        switch engineAssets.releaseHealth {
        case .unreadable: Text("Check the linked folder's permissions, or link it again.")
        case .incomplete: Text("Some files Wallpaper Engine 2.9 needs are missing. Verify Wallpaper Engine's files in Steam to restore them.")
        case .current, .obsolete: Text("Scenes follow Wallpaper Engine 2.9. Update Wallpaper Engine in Steam to refresh the linked assets.")
        }
    }

    private func openAssetsSettings() {
        NotificationCenter.default.post(
            name: .openSettingsSection,
            object: nil,
            userInfo: [
                "destination": SettingsNavigation.workshopSetup.rawValue,
                "anchor": SettingsSearchAnchor.workshopAssets.rawValue,
            ]
        )
    }
}
#endif
