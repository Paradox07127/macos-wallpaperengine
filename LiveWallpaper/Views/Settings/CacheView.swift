#if !LITE_BUILD
import AppKit
import LiveWallpaperCore
import SwiftUI

@MainActor
struct WPECacheManagementView: View {
    let scanModel = StorageScanModel.shared
    @State var isClearing = false
    @State var pendingCache: AppStorageMeasurement?
    /// Outer nil = nothing cleared yet; inner nil = cleared, but the freed space could not be measured.
    @State var lastStorageFreedBytes: UInt64??
    @State var errorMessage: String?
    @State var pendingDestructive: PendingDestructive?
    @Binding private var pendingSearchAnchor: SettingsSearchAnchor?

    var linkedSources: [StorageLinkedSource] { scanModel.linkedSources }
    var unresolvedSources: Int { scanModel.unresolvedSources }
    var storageMeasurements: [AppStorageMeasurement] { scanModel.storageMeasurements }
    var isLoading: Bool { scanModel.isLoading }
    var inventory: WPEStorageInventory? { scanModel.inventory }
    var inventoryGeneration: UInt64 { scanModel.inventoryGeneration }

    @State var hoveredItemID: String?
    @State var selectedItemID: String?

    #if DEBUG
    @State var testArtifacts: TestTempArtifacts.Summary = .empty
    @State var lastTestArtifactFreedBytes: UInt64?
    #endif

    /// Workshop browse JSON cache (folded into Storage total + Clear All).
    @Environment(WorkshopServices.self) var workshopServices
    @Environment(SteamCMDDoctorService.self) var doctorService
    /// Includes the separate video copies used by macOS System Wallpaper.
    @Environment(WallpaperExportService.self) var exportService
    @Environment(\.featureCatalog) var featureCatalog
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    init(
        pendingSearchAnchor: Binding<SettingsSearchAnchor?> = .constant(nil)
    ) {
        _pendingSearchAnchor = pendingSearchAnchor
    }

    var body: some View {
        Form {
            storageSection
            testArtifactsSection
        }
        .settingsFormChrome()
        .settingsSearchAnchorScroller(page: .storage, pendingSearchAnchor: $pendingSearchAnchor)
        .onAppear {
            exportService.refresh()
            Task { await refreshInventory() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .wpeHistoryDidChange)) { _ in
            Task { await refreshInventory() }
        }
        .onDisappear {
            scanModel.inventoryGeneration &+= 1
            scanModel.inventoryScan?.cancel()
            scanModel.storageScan?.cancel()
        }
        .confirmationDialog("Clear this cache?", isPresented: Binding(
            get: { pendingCache != nil },
            set: {
                if !$0 {
                    pendingCache = nil
                }
            }
        ), titleVisibility: .visible, presenting: pendingCache) { measurement in
            Button("Clear Cache") {
                pendingCache = nil
                Task { await clearCache(measurement.location.kind) }
            }
            Button("Cancel", role: .cancel) { pendingCache = nil }
        } message: { measurement in
            Text(measurement.location.kind.title)
                + Text(verbatim: " · " + byteFormatter.string(fromByteCount: Int64(clamping: measurement.bytes)))
                + Text(verbatim: "\n\n" + String(localized: measurement.location.kind.detail, bundle: .appLanguage) + " ")
                + Text("Wallpapers and settings are kept.")
        }
        .confirmDestructive($pendingDestructive)
        .errorAlert("Cache Error", message: $errorMessage)
    }

    private static let storageByteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    var byteFormatter: ByteCountFormatter {
        Self.storageByteFormatter
    }
}
#endif
