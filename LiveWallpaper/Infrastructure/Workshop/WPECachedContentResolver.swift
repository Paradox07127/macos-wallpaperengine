#if !LITE_BUILD
import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE

@MainActor
struct WPECachedContentResolver {
    private let applicationSupportRootURL: URL
    private let fileManager: FileManager
    private let makeBookmark: @MainActor @Sendable (URL) -> Data?

    init(
        applicationSupportRootURL: URL? = nil,
        fileManager: FileManager = .default,
        makeBookmark: @escaping @MainActor @Sendable (URL) -> Data? = { url in
            ResourceUtilities.createBookmark(for: url)
        }
    ) {
        self.fileManager = fileManager
        if let applicationSupportRootURL {
            self.applicationSupportRootURL = applicationSupportRootURL
        } else if let applicationSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) {
            self.applicationSupportRootURL = applicationSupport.appendingPathComponent("LiveWallpaper", isDirectory: true)
        } else {
            self.applicationSupportRootURL = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support/LiveWallpaper", isDirectory: true)
        }
        self.makeBookmark = makeBookmark
    }

    func content(for origin: WPEOrigin) -> WallpaperContent? {
        switch origin.resourceLocation {
        case .cache:
            // Rebuild legacy `.cache` imports from source; missing source is permanent loss.
            return sourceFolderContent(for: origin) ?? cacheContent(for: origin)
        case .sourceFolder:
            return sourceFolderContent(for: origin)
        default:
            return nil
        }
    }

    /// Provenance the content's own location can raise but never lower. A Workshop path overrides stored .userLocal; re-deriving both ways would un-isolate cached Workshop wallpapers.
    static func effectiveOriginKind(
        stored: HTMLOriginKind,
        sourceFolder: URL
    ) -> HTMLOriginKind {
        if stored == .workshopImport {
            return .workshopImport
        }
        return WallpaperEngineImportService.originKind(forSourceFolder: sourceFolder)
    }

    /// Every bookmark creation is a ScopedBookmarkAgent request; only the created Data is kept, never a resolved URL.
    private static var createdBookmarks = CreatedBookmarkCache()

    private func createdBookmark(_ kind: CreatedBookmarkKind, of url: URL, origin: WPEOrigin, entryFile: String) -> Data? {
        let key = CreatedBookmarkKey(sourceFolderBookmark: origin.sourceFolderBookmark, entryFile: entryFile, kind: kind)
        if let cached = Self.createdBookmarks[key] {
            return cached
        }
        guard let created = makeBookmark(url) else { return nil }
        Self.createdBookmarks.insert(created, for: key)
        return created
    }

    private struct PreviewKey: Hashable, Sendable {
        let origin: WPEOrigin

        func hash(into hasher: inout Hasher) {
            hasher.combine(origin.workshopID)
        }
    }

    private static let previewVideos = KeyedPreviewRequestPool<PreviewKey, WallpaperContent>(gate: .shared)

    static func previewVideo(for origin: WPEOrigin) async -> WallpaperContent? {
        guard !Task.isCancelled, origin.originalType == .video,
              origin.resourceLocation == .sourceFolder || origin.resourceLocation == .cache,
              let entryFile = origin.entryFile, !entryFile.isEmpty else { return nil }
        return await previewVideos.value(for: PreviewKey(origin: origin)) {
            let lookup = Task.detached(priority: .utility) { () -> (folderURL: URL, kind: CreatedBookmarkKind, url: URL)? in
                guard !Task.isCancelled,
                      let folderURL = try? SecurityScopedBookmarkResolver.shared
                          .resolve(origin.sourceFolderBookmark, target: .transient).get().url else { return nil }
                let didStart = folderURL.startAccessingSecurityScopedResource()
                defer { if didStart { folderURL.stopAccessingSecurityScopedResource() } }
                return videoEntry(in: folderURL, entryFile: entryFile, fileManager: .default).map { (folderURL, $0.kind, $0.url) }
            }
            let found = await withTaskCancellationHandler { await lookup.value } onCancel: { lookup.cancel() }
            let resolver = WPECachedContentResolver()
            guard !Task.isCancelled else { return nil }
            guard let found else { return resolver.cacheContent(for: origin) }
            let key = CreatedBookmarkKey(sourceFolderBookmark: origin.sourceFolderBookmark, entryFile: entryFile, kind: found.kind)
            let bookmark: Data
            if let cached = createdBookmarks[key] {
                bookmark = cached
            } else {
                let creation = Task.detached(priority: .utility) { () -> Data? in
                    let didStart = found.folderURL.startAccessingSecurityScopedResource()
                    defer { if didStart { found.folderURL.stopAccessingSecurityScopedResource() } }
                    return ResourceUtilities.createBookmark(for: found.url)
                }
                guard let created = await creation.value else { return nil }
                createdBookmarks.insert(created, for: key)
                bookmark = created
            }
            return found.kind == .videoEntry
                ? .video(bookmarkData: bookmark)
                : .video(bookmarkData: bookmark, packageEntryName: entryFile)
        }
    }

    private nonisolated static func videoEntry(
        in folderURL: URL, entryFile: String, fileManager: FileManager
    ) -> (kind: CreatedBookmarkKind, url: URL)? {
        if let looseURL = WPEPathSafety.resourceURL(root: folderURL, relativePath: entryFile),
           fileManager.fileExists(atPath: looseURL.path) {
            return (.videoEntry, looseURL)
        }
        let pkgURL = folderURL.appendingPathComponent(
            WallpaperEngineProject.packageFileName(entryFile: entryFile, in: folderURL, fileManager: fileManager)
        )
        guard fileManager.fileExists(atPath: pkgURL.path), packageContainsEntry(pkgURL, relativePath: entryFile) else { return nil }
        return (.packageEntry, pkgURL)
    }

    private func sourceFolderContent(for origin: WPEOrigin) -> WallpaperContent? {
        guard origin.originalType == .video || origin.originalType == .web,
              let entryFile = origin.entryFile, !entryFile.isEmpty else { return nil }
        guard let folderURL = try? SecurityScopedBookmarkResolver.shared
            .resolve(origin.sourceFolderBookmark, target: .transient).get().url
        else { return nil }
        return sourceFolderContent(for: origin, folderURL: folderURL, entryFile: entryFile)
    }

    private func sourceFolderContent(for origin: WPEOrigin, folderURL: URL, entryFile: String) -> WallpaperContent? {
        let didStart = folderURL.startAccessingSecurityScopedResource()
        defer { if didStart { folderURL.stopAccessingSecurityScopedResource() } }

        switch origin.originalType {
        case .video:
            guard let entry = Self.videoEntry(in: folderURL, entryFile: entryFile, fileManager: fileManager),
                  let bookmark = createdBookmark(entry.kind, of: entry.url, origin: origin, entryFile: entryFile) else { return nil }
            return entry.kind == .videoEntry
                ? .video(bookmarkData: bookmark)
                : .video(bookmarkData: bookmark, packageEntryName: entryFile)
        case .web:
            let looseEntryExists = WPEPathSafety.resourceURL(root: folderURL, relativePath: entryFile)
                .map { fileManager.fileExists(atPath: $0.path) } ?? false
            let pkgURL = folderURL.appendingPathComponent(
                WallpaperEngineProject.packageFileName(entryFile: entryFile, in: folderURL, fileManager: fileManager)
            )
            guard looseEntryExists || (fileManager.fileExists(atPath: pkgURL.path)
                && Self.packageContainsEntry(pkgURL, relativePath: entryFile)),
                let bookmark = createdBookmark(.webFolder, of: folderURL, origin: origin, entryFile: entryFile) else { return nil }
            return .html(
                source: .folder(bookmarkData: bookmark, indexFileName: entryFile),
                config: HTMLConfig(
                    physicalPixelLayout: HTMLWallpaperCompatibilityPolicy.shouldAutoEnablePhysicalPixelLayout(
                        folderURL: folderURL,
                        indexFileName: entryFile
                    ),
                    originKind: Self.effectiveOriginKind(
                        stored: origin.originKind,
                        sourceFolder: folderURL
                    )
                )
            )
        case .scene, .application, .unknown:
            return nil
        }
    }

    private nonisolated static func packageContainsEntry(_ pkgURL: URL, relativePath: String) -> Bool {
        guard let provider = try? WPEPackageSceneAssetProvider(packageURL: pkgURL) else { return false }
        return provider.exists(atRelativePath: relativePath)
    }

    private func cacheContent(for origin: WPEOrigin) -> WallpaperContent? {
        guard origin.resourceLocation == .cache,
              let cacheRelativePath = origin.cacheRelativePath,
              WPEPathSafety.isSafeCacheRelativePath(cacheRelativePath),
              let entryFile = origin.entryFile,
              !entryFile.isEmpty else {
            return nil
        }

        let safeSupportRoot = applicationSupportRootURL.standardizedFileURL.resolvingSymlinksInPath()
        let cacheURL = safeSupportRoot
            .appendingPathComponent(cacheRelativePath, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard WPEPathSafety.contains(cacheURL, in: safeSupportRoot) else {
            return nil
        }
        let entryURLCandidate = WPEPathSafety.resourceURL(root: cacheURL, relativePath: entryFile)
        let entryExistsInCache = entryURLCandidate.map { fileManager.fileExists(atPath: $0.path) } ?? false

        // Prefer source rebuild over stale cache; cache only if source is gone.
        if origin.originalType == .scene,
           let sourceBacked = sourceBackedSceneContent(
               for: origin,
               cacheRelativePath: cacheRelativePath,
               entryFile: entryFile
           ) {
            return sourceBacked
        }

        guard let entryURL = entryURLCandidate, entryExistsInCache else {
            return nil
        }

        switch origin.originalType {
        case .video:
            guard let bookmark = makeBookmark(entryURL) else { return nil }
            return .video(bookmarkData: bookmark)
        case .web:
            guard let bookmark = makeBookmark(cacheURL) else { return nil }
            return .html(
                source: .folder(bookmarkData: bookmark, indexFileName: entryFile),
                config: HTMLConfig(
                    physicalPixelLayout: HTMLWallpaperCompatibilityPolicy.shouldAutoEnablePhysicalPixelLayout(
                        folderURL: cacheURL,
                        indexFileName: entryFile
                    ),
                    originKind: Self.effectiveOriginKind(
                        stored: origin.originKind,
                        sourceFolder: cacheURL
                    )
                )
            )
        case .scene:
            var tier: SceneCapabilityTier = .unsupported
            var preflightTier: WPEScenePreflightTier?
            var preflightFeatureFlags: [WPESceneFeatureFlag] = []
            do {
                let data = try Data(contentsOf: entryURL)
                let document = try WPESceneDocumentParser.parse(data: data)
                let dependencyMounts = WPEDependencyMountResolver().mounts(
                    dependencyWorkshopIDs: origin.dependencyWorkshopIDs,
                    origin: origin
                )
                let engineRoot = WPEEngineAssetsLibrary.shared.resolveAuthorizedRoot()
                tier = WPESceneCapabilityClassifier().capabilityTier(
                    for: document,
                    cacheURL: cacheURL,
                    dependencyMounts: dependencyMounts,
                    engineAssetsRootURL: engineRoot
                )
                let synthesizedProject = WallpaperEngineProject(
                    workshopID: origin.workshopID,
                    title: origin.title,
                    entryFile: entryFile,
                    type: origin.originalType,
                    previewFileName: origin.previewFileName,
                    propertyCount: 0,
                    dependencyWorkshopIDs: origin.dependencyWorkshopIDs,
                    requiresWindowsPlugin: origin.requiresWindowsPlugin
                )
                let preflight = WPEScenePreflight.classify(
                    document: document,
                    project: synthesizedProject,
                    scenePackageEntries: scenePackageEntryNames(in: cacheURL, fileManager: fileManager)
                )
                preflightTier = preflight.tier
                preflightFeatureFlags = sortedPreflightFeatureFlags(preflight.featureFlags)
            } catch {
            }
            return .scene(SceneDescriptor(
                workshopID: origin.workshopID,
                cacheRelativePath: cacheRelativePath,
                entryFile: entryFile,
                capabilityTier: tier,
                dependencyWorkshopIDs: origin.dependencyWorkshopIDs,
                preflightTier: preflightTier,
                preflightFeatureFlags: preflightFeatureFlags
            ))
        case .application, .unknown:
            return nil
        }
    }

    private func sourceBackedSceneContent(
        for origin: WPEOrigin,
        cacheRelativePath: String,
        entryFile: String
    ) -> WallpaperContent? {
        guard let folderURL = try? SecurityScopedBookmarkResolver.shared
            .resolve(origin.sourceFolderBookmark, target: .transient).get().url
        else { return nil }
        let didStart = folderURL.startAccessingSecurityScopedResource()
        defer { if didStart { folderURL.stopAccessingSecurityScopedResource() } }

        let provider: any WPESceneAssetProvider
        let assetStorage: SceneAssetStorage
        let sceneData: Data

        let packageURL = folderURL.appendingPathComponent(
            WallpaperEngineProject.packageFileName(entryFile: entryFile, in: folderURL, fileManager: fileManager),
            isDirectory: false
        )
        if fileManager.fileExists(atPath: packageURL.path),
           let packageProvider = try? WPEPackageSceneAssetProvider(packageURL: packageURL),
           let packageSceneData = try? packageProvider.data(atRelativePath: entryFile) {
            provider = packageProvider
            assetStorage = .packageSource(fileName: packageURL.lastPathComponent)
            sceneData = packageSceneData
        } else {
            let directoryProvider = WPEDirectorySceneAssetProvider(rootURL: folderURL)
            guard let directorySceneData = try? directoryProvider.data(atRelativePath: entryFile) else {
                return nil
            }
            provider = directoryProvider
            assetStorage = .sourceDirectory
            sceneData = directorySceneData
        }
        guard let document = try? WPESceneDocumentParser.parse(data: sceneData) else {
            return nil
        }

        let synthesizedProject = WallpaperEngineProject(
            workshopID: origin.workshopID,
            title: origin.title,
            entryFile: entryFile,
            type: origin.originalType,
            previewFileName: origin.previewFileName,
            propertyCount: 0,
            dependencyWorkshopIDs: origin.dependencyWorkshopIDs,
            requiresWindowsPlugin: origin.requiresWindowsPlugin
        )
        return .scene(sceneDescriptor(document: document, provider: provider, assetStorage: assetStorage,
                                      project: synthesizedProject, mountOrigin: origin,
                                      cacheRelativePath: cacheRelativePath))
    }

}

private enum CreatedBookmarkKind: Hashable {
    case videoEntry, packageEntry, webFolder
}

private struct CreatedBookmarkKey: Hashable {
    let sourceFolderBookmark: Data
    let entryFile: String
    let kind: CreatedBookmarkKind
}

/// Insertion-ordered; the oldest entry goes first once full.
private struct CreatedBookmarkCache {
    /// A shuffle pass makes one bookmark per video or web entry: 512 covers a large library at a few KB of Data per slot.
    static let capacity = 512

    private var bookmarks: [CreatedBookmarkKey: Data] = [:]
    private var insertionOrder: [CreatedBookmarkKey] = []

    subscript(key: CreatedBookmarkKey) -> Data? {
        bookmarks[key]
    }

    mutating func insert(_ bookmark: Data, for key: CreatedBookmarkKey) {
        guard bookmarks.updateValue(bookmark, forKey: key) == nil else { return }
        insertionOrder.append(key)
        if insertionOrder.count > Self.capacity {
            bookmarks[insertionOrder.removeFirst()] = nil
        }
    }
}

private func scenePackageEntryNames(
    in rootURL: URL,
    fileManager: FileManager,
    limit: Int = 10_000
) -> [String] {
    guard limit > 0,
          let enumerator = fileManager.enumerator(
              at: rootURL,
              includingPropertiesForKeys: [.isRegularFileKey],
              options: [.skipsHiddenFiles, .skipsPackageDescendants]
          ) else {
        return []
    }

    var entries: [String] = []
    entries.reserveCapacity(min(limit, 256))
    for case let url as URL in enumerator {
        guard entries.count < limit else { break }
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            continue
        }
        entries.append(url.lastPathComponent)
    }
    return entries
}


#endif
