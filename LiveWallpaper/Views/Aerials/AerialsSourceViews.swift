#if !MAS_BUILD
import AppKit
import LiveWallpaperCore
import SwiftUI

/// Shown only while no aerials are listed, so a connected library without a scan error has none downloaded.
struct AerialsSourceStatusCard: View {
    enum Presentation {
        /// The guide card that fills a library page's content area.
        case page
        /// The state and its main action on one line, under the shelf's filter row.
        case inline
    }

    private enum Status {
        case unauthorized
        case scanFailed(message: String)
        case notDownloaded
    }

    var presentation: Presentation = .page
    private let library = AppleAerialsLibrary.shared

    private var status: Status {
        if !library.isAuthorized {
            return .unauthorized
        }
        if let error = library.lastScanError {
            return .scanFailed(message: Self.message(for: error))
        }
        return .notDownloaded
    }

    var body: some View {
        switch presentation {
        case .page: page
        case .inline: inline
        }
    }

    @ViewBuilder
    private var page: some View {
        switch status {
        case .unauthorized:
            LibraryGuideCard(
                icon: "sparkles.tv",
                tint: DesignTokens.Colors.LibraryTint.aerials,
                title: "Connect Apple Aerials",
                message: "Authorize access to downloaded aerials. Original files remain unchanged.",
                actionTitle: library.isScanning ? "Connecting…" : "Connect Library",
                actionSystemImage: "folder.badge.plus",
                isActionInProgress: library.isScanning,
                errorMessage: library.lastScanError.map(Self.message(for:)),
                action: connect
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .scanFailed(message):
            LibraryGuideCard(
                icon: "exclamationmark.triangle",
                tint: DesignTokens.Colors.LibraryTint.aerials,
                title: "Couldn't scan Aerials",
                actionTitle: "Reconnect",
                actionSystemImage: "folder.badge.gearshape",
                secondaryTitle: "Retry",
                secondarySystemImage: "arrow.clockwise",
                errorMessage: message,
                action: {
                    library.clearAccess()
                },
                secondaryAction: refresh
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notDownloaded:
            LibraryGuideCard(
                icon: "sparkles.tv",
                tint: DesignTokens.Colors.LibraryTint.aerials,
                title: "No aerials downloaded yet",
                message: "Download an aerial in System Settings, then refresh when the download completes.",
                actionTitle: "Open System Settings",
                actionSystemImage: "gearshape",
                secondaryTitle: "Refresh",
                secondarySystemImage: "arrow.clockwise",
                action: openWallpaperSettings,
                secondaryAction: refresh
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var inline: some View {
        switch status {
        case .unauthorized:
            inlineLine("Connect Apple Aerials", action: library.isScanning ? "Connecting…" : "Connect Library", perform: connect)
                .disabled(library.isScanning)
        case .scanFailed:
            inlineLine("Couldn't scan Aerials", action: "Retry", perform: refresh)
        case .notDownloaded:
            inlineLine("No aerials downloaded yet", action: "Open System Settings", perform: openWallpaperSettings)
        }
    }

    private func inlineLine(_ title: LocalizedStringKey, action: LocalizedStringKey, perform: @escaping () -> Void) -> some View {
        HStack(spacing: DesignTokens.EditDesk.Spacing.s12) {
            Text(title)
                .font(DesignTokens.EditDesk.Typography.chip)
                .foregroundStyle(DesignTokens.EditDesk.Colors.textSecondary)
            Button(action, action: perform)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private static func message(for error: AppleAerialsLibrary.ScanError) -> String {
        switch error {
        case let .accessNotSaved(detail):
            String(localized: "Couldn't save access to Apple Aerials: \(detail)", bundle: .appLanguage)
        case .directoryInaccessible:
            String(localized: "Couldn't open the Apple Aerials folder. Connect it again.", bundle: .appLanguage)
        case .noAerialsInFolder:
            String(
                localized: "The selected folder doesn't contain Apple wallpapers. Try ~/Library/Application Support/com.apple.wallpaper/aerials/.",
                bundle: .appLanguage
            )
        case let .scanFailed(detail):
            String(localized: "Couldn't scan Apple Aerials: \(detail)", bundle: .appLanguage)
        case let .bookmarkUnresolvable(detail):
            String(localized: "Couldn't find the connected Apple Aerials folder: \(detail)", bundle: .appLanguage)
        }
    }

    private func connect() {
        Task { _ = await library.requestAccess() }
    }

    private func refresh() {
        Task { await library.refresh() }
    }

    private func openWallpaperSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct AerialsSourceControls: View {
    private let library = AppleAerialsLibrary.shared
    @State private var pendingDestructive: PendingDestructive?

    var body: some View {
        HStack(spacing: DesignTokens.EditDesk.Spacing.s8) {
            GlassIconButton("arrow.clockwise", size: .large) {
                Task { await library.refresh() }
            }
            .help(Text("Refresh Aerials library"))
            .accessibilityLabel(Text("Refresh Aerials library"))
            .disabled(library.isScanning)
            GlassIconButton("folder.badge.minus", size: .large, role: .destructive) {
                pendingDestructive = PendingDestructive(.disconnectAerialsLibrary) {
                    library.clearAccess()
                }
            }
            .foregroundStyle(DesignTokens.Colors.Status.danger)
            .help(Text("Disconnect the Apple Aerials library folder"))
            .accessibilityLabel(Text("Disconnect Aerials Library"))
        }
        .confirmDestructive($pendingDestructive)
    }
}
#endif
