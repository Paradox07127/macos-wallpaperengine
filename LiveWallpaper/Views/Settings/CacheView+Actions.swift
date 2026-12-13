#if !LITE_BUILD
import LiveWallpaperCore
import SwiftUI

@MainActor
@Observable
final class StorageScanModel {
    static let shared = StorageScanModel()

    var storageMeasurements: [AppStorageMeasurement] = []
    var inventory: WPEStorageInventory?
    var linkedSources: [StorageLinkedSource] = []
    var unresolvedSources = 0
    var isLoading = true
    var inventoryGeneration: UInt64 = 0
    var completedLocations = 0
    var totalLocations = 0
    @ObservationIgnored var inventoryScan: Task<WPEStorageInventory, Never>?
    @ObservationIgnored var storageScan: Task<[AppStorageMeasurement], Never>?

    func record(_ measurement: AppStorageMeasurement, generation: UInt64) {
        guard generation == inventoryGeneration else { return }
        if let index = storageMeasurements.firstIndex(where: { $0.id == measurement.id }) {
            storageMeasurements[index] = measurement
        } else {
            storageMeasurements.append(measurement)
        }
        completedLocations += 1
    }
}

extension WPECacheManagementView {
    func refreshStats() async {
        await refreshInventory()
    }

    private var storageLocations: [AppStorageLocation] {
        AppStorageLocation.current(systemWallpaperRoot: exportService.videosDirectory.deletingLastPathComponent())
    }

    private func refreshInventory() async {
        let model = scanModel
        model.inventoryScan?.cancel()
        model.storageScan?.cancel()
        model.inventoryGeneration &+= 1
        let generation = inventoryGeneration
        let animation = reduceMotion ? DesignTokens.Motion.reducedMotionFade : DesignTokens.Motion.stateChange
        withAnimation(animation) {
            model.isLoading = true
            model.completedLocations = 0
            model.totalLocations = 0
        }
        let locations = storageLocations
        let externalRoots = [
            exportService.videosDirectory,
            WPEEngineAssetsLibrary.shared.resolveAuthorizedRoot(),
            (try? doctorService.resolveWorkdirURL()).map { SteamLibraryPaths.workshopContentRoot(steamRoot: $0) },
        ].compactMap(\.self)
        let protectedRoots = locations.filter {
            [.steamProfiles, .credentials, .application, .configuration, .preferences, .webData, .steamTools, .systemMetadata].contains($0.kind)
        }.map(\.url)
        let linked = await StorageLinkedSources.current(excluding: externalRoots + protectedRoots)
        guard generation == inventoryGeneration, !Task.isCancelled else { return }
        withAnimation(animation) {
            model.totalLocations = locations.count + linked.sources.count + 1
            model.linkedSources = linked.sources
            model.unresolvedSources = linked.unresolved
        }
        let appScan = Task {
            await StorageLinkedSources.scan(linked.sources, locations: locations, excluding: externalRoots) { @MainActor measurement in
                withAnimation(animation) { model.record(measurement, generation: generation) }
            }
        }
        let scan = Task { await WPEStorageInventory.compute(doctor: doctorService) }
        model.storageScan = appScan
        model.inventoryScan = scan
        let scanned = await scan.value
        guard generation == inventoryGeneration else { return }
        guard !Task.isCancelled else { return }
        withAnimation(animation) {
            model.inventory = scanned
            model.completedLocations += 1
        }
        model.inventoryScan = nil
        let measured = await appScan.value
        guard generation == inventoryGeneration, !Task.isCancelled else { return }
        withAnimation(animation) {
            model.storageMeasurements = measured
            model.isLoading = false
        }
        model.storageScan = nil
        #if DEBUG
        await refreshTestArtifacts()
        #endif
    }

    private func measureCaches(_ kinds: Set<AppStorageLocation.Kind>) async -> [AppStorageMeasurement] {
        let locations = storageLocations
        let targets = locations.filter { kinds.contains($0.kind) }
        let others = locations.filter { !kinds.contains($0.kind) }.map(\.url)
        return await AppStorageScanner.shared.scan(targets, excluding: others)
    }

    func clearCache(_ kind: AppStorageLocation.Kind) async {
        guard !isClearing else { return }
        isClearing = true
        defer { isClearing = false }
        let before = await measureCaches([kind])
        do { try await performClear(kind) } catch { errorMessage = error.localizedDescription }
        let after = await measureCaches([kind])
        lastStorageFreedBytes = Self.freedBytes(of: [kind], before: before, after: after)
        await refreshStats()
    }

    private func performClear(_ kind: AppStorageLocation.Kind) async throws {
        switch kind {
        case .video: _ = await WPEVideoTextureDiskCache.shared.purgeAll()
        case .query: await workshopServices.queryCache.clear()
        case .previews: await WorkshopPreviewDiskCache.shared.clear()
        case .shaders:
            try await WPEParityShaderDiskCache.shared.purge()
        case .compressedTextures:
            await Task.detached(priority: .utility) { WPEParityTextureCompression.shared.cache.removeAll() }.value
        case .audio: try await OggAudioTranscoder.shared.clearCache()
        case .webCache:
            await WebCacheMaintenance.clear()
        default: break
        }
    }

    private func clearAllCaches() async {
        guard !isClearing else { return }
        isClearing = true
        defer { isClearing = false }
        let kinds = Set(AppStorageLocation.Kind.allCases.filter(\.canClear))
        let before = await measureCaches(kinds)
        for kind in AppStorageLocation.Kind.allCases where kind.canClear {
            do { try await performClear(kind) } catch { errorMessage = error.localizedDescription }
        }
        let after = await measureCaches(kinds)
        lastStorageFreedBytes = Self.freedBytes(of: kinds, before: before, after: after)
        await refreshStats()
    }

    /// Sums each target location's shrink only, so caches that grow during the clear do not offset it.
    /// nil = a target could not be read in full before or after the clear, so no figure is exact.
    static func freedBytes(
        of kinds: Set<AppStorageLocation.Kind>, before: [AppStorageMeasurement], after: [AppStorageMeasurement]
    ) -> UInt64? {
        let targets = before.filter { kinds.contains($0.location.kind) }
        let targetsAfter = after.filter { kinds.contains($0.location.kind) }
        guard !targets.contains(where: { $0.status == .partial || $0.status == .unavailable }),
              !targetsAfter.contains(where: { $0.status == .partial || $0.status == .unavailable }) else { return nil }
        let remaining = Dictionary(targetsAfter.map { ($0.id, $0.bytes) }, uniquingKeysWith: +)
        return targets.reduce(0) { freed, measurement in
            let left = remaining[measurement.id] ?? 0
            return freed + (measurement.bytes > left ? measurement.bytes - left : 0)
        }
    }

    func confirmClearAllCaches() {
        let size = byteFormatter.string(fromByteCount: Int64(clamping: clearableBytes))
        pendingDestructive = PendingDestructive(.clearAllStorageCaches(byteSize: size)) {
            Task { await clearAllCaches() }
        }
    }
}
#endif
