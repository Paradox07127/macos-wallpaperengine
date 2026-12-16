#if !LITE_BUILD
import AppKit
import LiveWallpaperCore
import SwiftUI

struct WorkshopEngineAssetsSection: View {
    @Environment(WorkshopSetupController.self) private var controller

    static let checksUpdateAtLaunchKey = "loomscreen.workshop.checkAssetsUpdateAtLaunch.v1"
    @AppStorage(WorkshopEngineAssetsSection.checksUpdateAtLaunchKey, store: .appScoped()) private var checksAssetsUpdateAtLaunch = false

    @State private var engineAssets = WPEEngineAssetsLibrary.shared
    @State private var engineInstaller = WPEEngineAssetsInstaller.shared
    @State private var showingRemoveConfirm = false

    var body: some View {
        Section {
            SettingRow(
                icon: "shippingbox",
                iconColor: .brown,
                title: "Wallpaper Engine assets",
                info: "Set up shared assets before using scene wallpapers to avoid missing textures and effects. Video wallpapers do not need them. Linked files are read-only."
            ) {
                engineAssetsControl
                    .frame(maxHeight: 24)
            }
            .task {
                engineInstaller.refreshManagedInstallState()
                engineAssets.refresh()
            }

            if let fraction = downloadFraction {
                downloadProgressRow(fraction)
            }

            if engineInstaller.hasManagedInstall {
                SettingRow(
                    icon: "arrow.triangle.2.circlepath",
                    iconColor: .brown,
                    title: "Check for asset updates at launch",
                    info: "Checks the version only. Downloads require choosing Update."
                ) {
                    Toggle("", isOn: $checksAssetsUpdateAtLaunch)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityLabel(Text("Check for Wallpaper Engine asset updates at launch"))
                }
            }

            if let status = engineAssetsStatusLine {
                Text(verbatim: status.message)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(status.tint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            SettingsSearchSectionHeader("Scene resources", anchor: .workshopAssets)
        }
    }

    // MARK: - Download progress

    private var downloadFraction: Double? {
        guard engineInstaller.isBusy, case .downloading = engineInstaller.phase else { return nil }
        return engineInstaller.progress
    }

    private func downloadProgressRow(_ fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            ProgressView(value: fraction)
                .progressViewStyle(.linear)

            HStack(spacing: DesignTokens.Spacing.sm) {
                Text(verbatim: downloadProgressLabel(fraction))
                    .font(DesignTokens.Typography.metric)
                    .foregroundStyle(.secondary)

                Spacer(minLength: DesignTokens.Spacing.sm)

                Button("Cancel") { engineInstaller.cancel() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Downloading Wallpaper Engine assets"))
        .accessibilityValue(Text(verbatim: downloadProgressLabel(fraction)))
    }

    private func downloadProgressLabel(_ fraction: Double) -> String {
        let percent = Int((fraction * 100).rounded())
        guard let bytes = engineInstaller.progressBytes,
              let downloaded = bytes.downloaded, let total = bytes.total, total > 0 else {
            return "\(percent)%"
        }
        let formatter = WorkshopByteFormatter.megabytesAndUp
        return "\(percent)%  ·  \(formatter.string(fromByteCount: Int64(downloaded))) / \(formatter.string(fromByteCount: Int64(total)))"
    }

    // MARK: - Controls

    @ViewBuilder
    private var engineAssetsControl: some View {
        if controller.isPreflightingDownload {
            HStack(spacing: DesignTokens.Spacing.xs) {
                ProgressView().controlSize(.small)
                Text("Checking…").font(DesignTokens.Typography.caption).foregroundStyle(.secondary)
            }
        } else if engineInstaller.isBusy {
            engineAssetsBusyControl
        } else if engineInstaller.hasManagedInstall {
            engineAssetsManagedControl
        } else if engineAssets.isAuthorized {
            engineAssetsManualControl
        } else {
            engineAssetsUnlinkedControl
        }
    }

    @ViewBuilder
    private var engineAssetsBusyControl: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            switch engineInstaller.phase {
            case .downloading:
                if engineInstaller.progress == nil {
                    ProgressView().controlSize(.small)
                    Text("Starting…").font(DesignTokens.Typography.caption).foregroundStyle(.secondary)
                    Button("Cancel") { engineInstaller.cancel() }
                        .fixedSize()
                }
            case .pruning:
                ProgressView().controlSize(.small)
                Text("Finishing…").font(DesignTokens.Typography.caption).foregroundStyle(.secondary)
            case .checking:
                ProgressView().controlSize(.small)
                Text("Checking…").font(DesignTokens.Typography.caption).foregroundStyle(.secondary)
                Button("Cancel") { engineInstaller.cancel() }
                    .fixedSize()
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var engineAssetsManagedControl: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            if engineInstaller.updateAvailable || engineAssets.hasOutdatedAssets {
                Button("Update") { controller.downloadEngineAssets() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
            } else {
                Button("Check for updates") { controller.checkEngineAssetsUpdate() }
                    .fixedSize()
            }
            ExternalLinkButton("Show in Finder") { revealEngineAssetsInFinder() }
                .fixedSize()
                .accessibilityLabel(Text("Show Wallpaper Engine assets in Finder"))

            Button("Unlink", role: .destructive) { showingRemoveConfirm = true }
                .fixedSize()
                .destructiveControlTint()
                .help(Text("Stop using the linked Wallpaper Engine assets"))
                .confirmationDialog(
                    Text("Unlink Wallpaper Engine assets?"),
                    isPresented: $showingRemoveConfirm,
                    titleVisibility: .visible
                ) {
                    Button("Unlink") { engineInstaller.remove() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Loomscreen will stop using these Wallpaper Engine assets. Files in your Steam library will be kept. Scene wallpapers may have missing textures or effects until assets are linked again.")
                }
        }
    }

    @ViewBuilder
    private var engineAssetsManualControl: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Button("Change") { Task { await controller.linkEngineAssetsFolder() } }
                .fixedSize()
                .help(Text("Choose a different Wallpaper Engine install folder"))
            Button("Unlink", role: .destructive) {
                engineAssets.clearAccess()
                engineInstaller.clearTransientStatus()
            }
            .fixedSize()
            .destructiveControlTint()
            .help(Text("Remove access to the Wallpaper Engine install folder"))
        }
    }

    private var engineAssetsUnlinkedControl: some View {
        WorkshopSetupRoutes(
            primary: WorkshopSetupRoute(
                id: "assets.download",
                title: "Download automatically",
                unavailableReason: controller.engineAssetsDownloadBlockReason
            ) { controller.downloadEngineAssets() },
            secondary: [
                WorkshopSetupRoute(id: "assets.link", title: "Link manually") {
                    Task { await controller.linkEngineAssetsFolder() }
                }
            ],
            emphasizesPrimary: true
        )
    }

    private func revealEngineAssetsInFinder() {
        guard let root = WPEEngineAssetsLibrary.managedInstallRoot() ?? engineAssets.resolveAuthorizedRoot() else { return }
        let scope = root.startAccessingSecurityScopedResource()
        defer { if scope { root.stopAccessingSecurityScopedResource() } }
        NSWorkspace.shared.activateFileViewerSelecting([root])
    }

    // MARK: - Status line

    private struct EngineAssetsStatusLine {
        let message: String
        let tint: Color
    }

    private var engineAssetsStatusLine: EngineAssetsStatusLine? {
        if let engineAssetsError = controller.engineAssetsError {
            return EngineAssetsStatusLine(message: engineAssetsError, tint: DesignTokens.Colors.Status.warning)
        }
        if case .failed(let message) = engineInstaller.phase {
            return EngineAssetsStatusLine(message: message, tint: DesignTokens.Colors.Status.danger)
        }
        if controller.isPreflightingDownload {
            return EngineAssetsStatusLine(
                message: String(localized: "Checking SteamCMD readiness before downloading.", bundle: .appLanguage, comment: "Engine-assets settings status while preflighting SteamCMD."),
                tint: .secondary
            )
        }
        switch engineInstaller.phase {
        case .downloading:
            return EngineAssetsStatusLine(
                message: String(localized: "Downloading Wallpaper Engine; only the assets folder will be kept and linked.", bundle: .appLanguage, comment: "Engine-assets settings status while downloading."),
                tint: .secondary
            )
        case .pruning:
            // Removal also uses this phase; the control already shows "Finishing…".
            return nil
        case .checking:
            return EngineAssetsStatusLine(
                message: String(localized: "Checking Steam for the latest Wallpaper Engine build.", bundle: .appLanguage, comment: "Engine-assets settings status while checking for updates."),
                tint: .secondary
            )
        case .idle, .failed:
            break
        }
        if let error = engineAssets.lastError {
            return EngineAssetsStatusLine(message: error, tint: DesignTokens.Colors.Status.danger)
        }
        if engineInstaller.hasManagedInstall {
            switch engineAssets.releaseHealth {
            case .unreadable, .incomplete:
                return EngineAssetsStatusLine(
                    message: String(localized: "Some files Wallpaper Engine 2.9 needs are missing or unreadable. Choose Update to download the assets again.", bundle: .appLanguage, comment: "Engine-assets settings status when the downloaded assets lack or can't read files required by Wallpaper Engine 2.9."),
                    tint: DesignTokens.Colors.Status.warning
                )
            case .obsolete:
                return EngineAssetsStatusLine(
                    message: String(localized: "These Wallpaper Engine assets predate version 2.9. Choose Update to download the current version.", bundle: .appLanguage, comment: "Engine-assets settings status when the downloaded assets are older than Wallpaper Engine 2.9."),
                    tint: DesignTokens.Colors.Status.warning
                )
            case .current:
                return managedEngineAssetsStatusLine
            }
        }
        if engineAssets.isAuthorized {
            switch engineAssets.releaseHealth {
            case .unreadable:
                return EngineAssetsStatusLine(
                    message: String(localized: "The linked Wallpaper Engine folder can't be read. Check its permissions, or link it again.", bundle: .appLanguage, comment: "Engine-assets settings status when the linked folder or one of its required files can't be read."),
                    tint: DesignTokens.Colors.Status.danger
                )
            case .incomplete:
                return EngineAssetsStatusLine(
                    message: String(localized: "The linked folder is missing files Wallpaper Engine 2.9 needs. Verify Wallpaper Engine's files in Steam to restore them.", bundle: .appLanguage, comment: "Engine-assets settings status when the linked Steam folder lacks files required by Wallpaper Engine 2.9."),
                    tint: DesignTokens.Colors.Status.warning
                )
            case .obsolete:
                return EngineAssetsStatusLine(
                    message: String(localized: "These Wallpaper Engine assets predate version 2.9. Update Wallpaper Engine in Steam to refresh them.", bundle: .appLanguage, comment: "Engine-assets settings status when the linked Steam folder holds assets older than Wallpaper Engine 2.9."),
                    tint: DesignTokens.Colors.Status.warning
                )
            case .current:
                break
            }
            let name = engineAssets.engineRootDisplayName ?? String(
                localized: "selected folder",
                bundle: .appLanguage, comment: "Fallback display name for a manually linked engine-assets folder."
            )
            return EngineAssetsStatusLine(
                message: String(localized: "Linked to \(name).", bundle: .appLanguage, comment: "Engine-assets settings status for a manually linked folder."),
                tint: DesignTokens.Colors.Status.active
            )
        }
        if let reason = controller.engineAssetsDownloadBlockReason, !controller.hasEngineAssets {
            return EngineAssetsStatusLine(message: reason, tint: .secondary)
        }
        return EngineAssetsStatusLine(
            message: String(localized: "Not linked.", bundle: .appLanguage, comment: "Engine-assets settings status when no engine assets are linked."),
            tint: .secondary
        )
    }

    private var managedEngineAssetsStatusLine: EngineAssetsStatusLine? {
        switch engineInstaller.updateCheckOutcome {
        case .available:
            return EngineAssetsStatusLine(
                message: String(localized: "A Wallpaper Engine update is available on Steam. Your linked assets remain in use.", bundle: .appLanguage, comment: "Engine-assets settings status when an update is available."),
                tint: DesignTokens.Colors.Status.warning
            )
        case .upToDate:
            return EngineAssetsStatusLine(
                message: String(localized: "Wallpaper Engine assets are linked and up to date.", bundle: .appLanguage, comment: "Engine-assets settings status when downloaded assets are current."),
                tint: DesignTokens.Colors.Status.active
            )
        case .unableToCompare:
            return EngineAssetsStatusLine(
                message: String(localized: "Wallpaper Engine assets are linked, but their installed version could not be determined. You can keep using them, or choose Update to download the current version.", bundle: .appLanguage, comment: "Engine-assets settings status when installed build id is unknown."),
                tint: DesignTokens.Colors.Status.warning
            )
        case let .checkFailed(reason):
            return EngineAssetsStatusLine(
                message: String(
                    localized: "Wallpaper Engine assets are linked. \(reason.reason)",
                    bundle: .appLanguage, comment: "Engine-assets settings status when the update check fails; %@ is why it failed."
                ),
                tint: DesignTokens.Colors.Status.warning
            )
        case .checking:
            return EngineAssetsStatusLine(
                message: String(localized: "Checking Steam for the latest Wallpaper Engine build.", bundle: .appLanguage, comment: "Engine-assets settings status while checking for updates."),
                tint: .secondary
            )
        case .notChecked:
            return nil
        }
    }
}
#endif
