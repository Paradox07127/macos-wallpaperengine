import AVFoundation
import Foundation
import LiveWallpaperCore

enum LibraryMetadata: Equatable, Sendable {
    case notApplicable
    case video(Video)

    struct Video: Codable, Equatable, Sendable {
        let resolution: CGSize?
        let isHDR: Bool
        /// Seconds; nil when the asset has no finite duration.
        let duration: TimeInterval?
        /// Bytes on disk, including the whole package for a packaged entry.
        let fileSize: Int64?
        let probedAt: Date
    }

    var resolutionShortLabel: String? {
        guard case let .video(video) = self, let size = video.resolution else { return nil }
        return VideoFormatInfo.resolutionShortLabel(width: Int(size.width), height: Int(size.height))
    }
}

@MainActor
final class LibraryMetadataSidecar {
    typealias Probe = @Sendable (URL, String?) async throws -> LibraryMetadata.Video?

    private struct Key: Codable, Hashable, Sendable {
        let path: String
        let entryName: String?
        /// Size and modification time of the file behind the path. The same path is a different
        /// video after a re-download or a Workshop update, and a record keyed on the path alone
        /// would keep serving the old duration, HDR flag and 4K verdict forever.
        let revision: String?
    }

    private struct Source: Hashable {
        let bookmarkData: Data
        let entryName: String?
    }

    private static let metadataGate = PreviewWorkGate(limit: 2)
    private let fileURL: URL
    private let probe: Probe
    private var records: [Key: LibraryMetadata.Video]
    private var resolvedKeys: [Source: Key] = [:]
    private let probes = PreviewRequestPool<LibraryMetadata.Video>(gate: LibraryMetadataSidecar.metadataGate)
    private var writeTask: Task<Void, Never>?
    private var needsWrite = false

    init(
        directory: ConfigurationDirectory = ConfigurationDirectory(),
        probe: @escaping Probe = LibraryMetadataSidecar.probeVideo
    ) {
        fileURL = directory.root.appendingPathComponent("library-metadata.json", isDirectory: false)
        self.probe = probe
        records = (try? JSONDecoder().decode(
            [Key: LibraryMetadata.Video].self, from: Data(contentsOf: fileURL)
        )) ?? [:]
    }

    func cached(for bookmark: WallpaperBookmark) -> LibraryMetadata? {
        guard case let .video(bookmarkData, entryName) = bookmark.content else { return .notApplicable }
        return resolvedKeys[Source(bookmarkData: bookmarkData, entryName: entryName)]
            .flatMap { records[$0] }
            .map(LibraryMetadata.video)
    }

    func metadata(for bookmark: WallpaperBookmark) async -> LibraryMetadata? {
        guard case let .video(bookmarkData, entryName) = bookmark.content else { return .notApplicable }
        guard let (key, url) = await PreviewWorkGate.shared.runDetached({
            Self.resource(for: bookmark)
        }), !Task.isCancelled else { return nil }
        resolvedKeys[Source(bookmarkData: bookmarkData, entryName: entryName)] = key
        if let record = records[key] {
            return .video(record)
        }
        let probe = probe
        return await probes.value(for: "\(key.path)|\(key.entryName ?? "")|\(key.revision ?? "")") { [weak self] in
            let record = await Task.detached(priority: .utility) { () -> LibraryMetadata.Video? in
                let didStart = url.startAccessingSecurityScopedResource()
                defer {
                    if didStart {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                return try? await probe(url, key.entryName)
            }.value
            guard let self, let record else { return nil }
            records[key] = record
            await persist()
            return record
        }.map(LibraryMetadata.video)
    }

    private func persist() async {
        needsWrite = true
        if let writeTask {
            await writeTask.value
            return
        }
        let task = Task { @MainActor in
            defer { writeTask = nil }
            while needsWrite {
                needsWrite = false
                let snapshot = records
                let url = fileURL
                await Task.detached(priority: .utility) {
                    Self.write(snapshot, to: url)
                }.value
            }
        }
        writeTask = task
        await task.value
    }

    private nonisolated static func write(_ records: [Key: LibraryMetadata.Video], to fileURL: URL) {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONEncoder().encode(records).write(to: fileURL, options: .atomic)
        } catch {
            Logger.warning("Library metadata write failed: \(error.localizedDescription)", category: .ui)
        }
    }

    private nonisolated static func resource(for bookmark: WallpaperBookmark) -> (Key, URL)? {
        guard case let .video(bookmarkData, entryName) = bookmark.content,
              case let .success(resolved) = SecurityScopedBookmarkResolver.shared.resolve(
                  bookmarkData, target: .transient
              ) else { return nil }
        return (
            Key(path: resolved.url.path, entryName: entryName, revision: Self.revision(of: resolved.url)),
            resolved.url
        )
    }

    private nonisolated static func revision(of url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let modified = values.contentModificationDate else { return nil }
        return "\(Int64(modified.timeIntervalSince1970 * 1000)):\(values.fileSize ?? -1)"
    }

    private nonisolated static func probeVideo(url: URL, entryName: String?) async throws -> LibraryMetadata.Video? {
        let asset: AVURLAsset
        let loader: InMemoryVideoAssetLoader?
        let format: VideoFormatInfo?
        if let entryName {
            let result = try InMemoryVideoAssetLoader.loadPackageEntry(packageURL: url, entryName: entryName)
            loader = result.loader
            asset = AVURLAsset(url: result.customURL, options: [
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
                AVURLAssetAllowsCellularAccessKey: false,
                AVURLAssetAllowsExpensiveNetworkAccessKey: false,
                AVURLAssetAllowsConstrainedNetworkAccessKey: false,
            ])
            asset.resourceLoader.setDelegate(result.loader, queue: DispatchQueue(
                label: "app.livewallpaper.library-metadata-loader", qos: .utility
            ))
        } else {
            loader = nil
            asset = AVURLAsset(url: url)
        }
        // AVFoundation holds its resource-loader delegate weakly across both loads.
        defer { loader?.retire([asset]) }
        guard try await !(asset.loadTracks(withMediaType: .video)).isEmpty else { return nil }
        if entryName != nil {
            format = try await PlayableVideoLoader.detectFormat(asset: asset)
        } else {
            format = await WallpaperThumbnailService.shared.videoFormatInfo(for: url, cacheKey: url.path)
        }
        guard let format else { return nil }
        let duration = try await asset.load(.duration).seconds
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return LibraryMetadata.Video(
            resolution: format.resolution, isHDR: format.isHDR,
            duration: duration.isFinite ? duration : nil,
            fileSize: (attributes?[.size] as? NSNumber)?.int64Value,
            probedAt: Date()
        )
    }
}
