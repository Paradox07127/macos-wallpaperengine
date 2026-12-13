#if !LITE_BUILD
import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE

@MainActor
final class WallpaperEngineImportService {
    enum ImportResult: Equatable, Sendable {
        case ready(WallpaperContent, origin: WPEOrigin)
        case unsupported(origin: WPEOrigin)
        /// A preset item: values for someone else's wallpaper, not a wallpaper.
        /// Callers register it in the preset library instead of installing it.
        case workshopPreset(ScenePreset)
        case rejected(reason: String)
        case sceneFailure(cause: WallpaperFailureCause, origin: WPEOrigin, descriptor: SceneDescriptor)
    }

    private let fileManager: FileManager
    private let validateVideo: @Sendable (URL) async throws -> Void
    private let makeBookmark: @MainActor @Sendable (URL) -> Data?

    init(
        fileManager: FileManager = .default,
        validateVideo: @escaping @Sendable (URL) async throws -> Void = { url in
            try await PlayableVideoLoader.validatePlayableVideo(at: url)
        },
        makeBookmark: @escaping @MainActor @Sendable (URL) -> Data? = { url in
            ResourceUtilities.createBookmark(for: url)
        }
    ) {
        self.fileManager = fileManager
        self.validateVideo = validateVideo
        self.makeBookmark = makeBookmark
    }

    func importProject(folder folderURL: URL) async throws -> ImportResult {
        let project = try WallpaperEngineProject.read(from: folderURL)

        // A preset has no entry of its own; routing it here would fall through to missing-entry and report an unsupported wallpaper.
        if let preset = project.scenePreset() {
            return .workshopPreset(preset)
        }
        guard let sourceBookmark = makeBookmark(folderURL) else {
            return .rejected(reason: String(localized: "macOS didn't grant access to this item. Choose it again, or move it into a folder you own.", bundle: .appLanguage, comment: "Wallpaper Engine import rejection reason; appears inside the invalid-package alert."))
        }

        switch project.type {
        case .video:
            return try await importVideo(project: project, folderURL: folderURL, sourceBookmark: sourceBookmark)
        case .web:
            return try await importWeb(project: project, folderURL: folderURL, sourceBookmark: sourceBookmark)
        case .scene:
            return try await importScene(project: project, folderURL: folderURL, sourceBookmark: sourceBookmark)
        case .application, .unknown:
            return .unsupported(origin: makeOrigin(
                project: project,
                sourceBookmark: sourceBookmark,
                cacheRelativePath: nil,
                resourceLocation: .unsupported
            ))
        }
    }

    private func importVideo(
        project: WallpaperEngineProject,
        folderURL: URL,
        sourceBookmark: Data
    ) async throws -> ImportResult {
        let pkgURL = folderURL.appendingPathComponent(project.packageFileName(in: folderURL, fileManager: fileManager))
        if fileManager.fileExists(atPath: pkgURL.path) {
            return try await importPackagedVideo(project: project, pkgURL: pkgURL, sourceBookmark: sourceBookmark)
        }
        return try await importUnpackagedVideo(project: project, folderURL: folderURL, sourceBookmark: sourceBookmark)
    }

    /// nil when the package cannot be opened; cancellation propagates.
    private func openPackage(_ pkgURL: URL) async throws -> WPEPackageSceneAssetProvider? {
        do {
            return try await WPEPackageSceneAssetProvider.open(packageURL: pkgURL)
        } catch let error as CancellationError {
            throw error
        } catch {
            return nil
        }
    }

    private func importPackagedVideo(
        project: WallpaperEngineProject,
        pkgURL: URL,
        sourceBookmark: Data
    ) async throws -> ImportResult {
        guard let provider = try await openPackage(pkgURL),
              provider.exists(atRelativePath: project.entryFile) else {
            return .rejected(reason: String(localized: "Missing video entry \(project.entryFile) in package", bundle: .appLanguage, comment: "Wallpaper Engine import rejection reason; appears inside the invalid-package alert."))
        }

        // Provider's staging dir is removed on deinit (after this scope), so
        // nothing persists. Playback reads the entry windowed, in place.
        do {
            let stagedURL = try provider.stagedURL(atRelativePath: project.entryFile)
            try await validateVideo(stagedURL)
        } catch let error as CancellationError {
            throw error
        } catch {
            return .rejected(reason: describe(error))
        }


        guard let videoBookmark = makeBookmark(pkgURL) else {
            return .rejected(reason: String(localized: "macOS didn't grant access to this item. Choose it again, or move it into a folder you own.", bundle: .appLanguage, comment: "Wallpaper Engine import rejection reason; appears inside the invalid-package alert."))
        }

        let origin = makeOrigin(
            project: project,
            sourceBookmark: sourceBookmark,
            cacheRelativePath: nil,
            resourceLocation: .sourceFolder
        )
        return .ready(
            .video(bookmarkData: videoBookmark, packageEntryName: project.entryFile),
            origin: origin
        )
    }

    private func importUnpackagedVideo(
        project: WallpaperEngineProject,
        folderURL: URL,
        sourceBookmark: Data
    ) async throws -> ImportResult {
        guard let videoURL = WPEPathSafety.resourceURL(root: folderURL, relativePath: project.entryFile),
              fileManager.fileExists(atPath: videoURL.path) else {
            return .rejected(reason: String(localized: "Missing video entry \(project.entryFile)", bundle: .appLanguage, comment: "Wallpaper Engine import rejection reason; appears inside the invalid-package alert."))
        }

        do {
            try await validateVideo(videoURL)
        } catch let error as CancellationError {
            throw error
        } catch {
            return .rejected(reason: describe(error))
        }

        guard let videoBookmark = makeBookmark(videoURL) else {
            return .rejected(reason: String(localized: "macOS didn't grant access to this item. Choose it again, or move it into a folder you own.", bundle: .appLanguage, comment: "Wallpaper Engine import rejection reason; appears inside the invalid-package alert."))
        }

        let origin = makeOrigin(
            project: project,
            sourceBookmark: sourceBookmark,
            cacheRelativePath: nil,
            resourceLocation: .sourceFolder
        )
        return .ready(.video(bookmarkData: videoBookmark), origin: origin)
    }

    private func importWeb(
        project: WallpaperEngineProject,
        folderURL: URL,
        sourceBookmark: Data
    ) async throws -> ImportResult {
        let pkgURL = folderURL.appendingPathComponent(project.packageFileName(in: folderURL, fileManager: fileManager))
        if fileManager.fileExists(atPath: pkgURL.path) {
            guard let provider = try await openPackage(pkgURL),
                  provider.exists(atRelativePath: project.entryFile) else {
                return .rejected(reason: String(localized: "Missing web entry \(project.entryFile) in package", bundle: .appLanguage, comment: "Wallpaper Engine import rejection reason; appears inside the invalid-package alert."))
            }
        } else {
            guard let indexURL = WPEPathSafety.resourceURL(root: folderURL, relativePath: project.entryFile),
                  fileManager.fileExists(atPath: indexURL.path) else {
                return .rejected(reason: String(localized: "Missing web entry \(project.entryFile)", bundle: .appLanguage, comment: "Wallpaper Engine import rejection reason; appears inside the invalid-package alert."))
            }
        }

        guard let folderBookmark = makeBookmark(folderURL) else {
            return .rejected(reason: String(localized: "macOS didn't grant access to this item. Choose it again, or move it into a folder you own.", bundle: .appLanguage, comment: "Wallpaper Engine import rejection reason; appears inside the invalid-package alert."))
        }

        let originKind = WallpaperEngineImportService.originKind(forSourceFolder: folderURL)
        let origin = makeOrigin(
            project: project,
            sourceBookmark: sourceBookmark,
            cacheRelativePath: nil,
            resourceLocation: .sourceFolder,
            originKind: originKind
        )
        let content = WallpaperContent.html(
            source: .folder(bookmarkData: folderBookmark, indexFileName: project.entryFile),
            config: HTMLConfig(
                physicalPixelLayout: HTMLWallpaperCompatibilityPolicy.shouldAutoEnablePhysicalPixelLayout(
                    folderURL: folderURL,
                    indexFileName: project.entryFile
                ),
                originKind: originKind
            )
        )
        return .ready(content, origin: origin)
    }


    /// `.workshopImport` only under steamapps/workshop/content/431960/<id>/; else `.userLocal`.
    nonisolated static func originKind(forSourceFolder folderURL: URL) -> HTMLOriginKind {
        let canonical = folderURL.standardizedFileURL.resolvingSymlinksInPath().path
        let components = canonical.split(separator: "/", omittingEmptySubsequences: true)
        guard let id = components.last,
              UInt64(id) != nil,
              components.count >= 5,
              components.suffix(5).dropLast().map(String.init) == SteamLibraryPaths.workshopContentComponents else {
            return .userLocal
        }
        return .workshopImport
    }

    private func importScene(
        project: WallpaperEngineProject,
        folderURL: URL,
        sourceBookmark: Data
    ) async throws -> ImportResult {
        if project.requiresWindowsPlugin {
            return .unsupported(origin: makeOrigin(
                project: project,
                sourceBookmark: sourceBookmark,
                cacheRelativePath: nil,
                resourceLocation: .unsupported
            ))
        }

        let missingDeps = await missingDependencies(
            declared: project.dependencyWorkshopIDs,
            sourceFolderURL: folderURL
        )
        if !missingDeps.isEmpty {
            return .unsupported(origin: makeOrigin(
                project: project,
                sourceBookmark: sourceBookmark,
                cacheRelativePath: nil,
                resourceLocation: .unsupported,
                missingDependencyIDs: missingDeps
            ))
        }

        let pkgURL = folderURL.appendingPathComponent(project.packageFileName(in: folderURL, fileManager: fileManager))
        let packaged = fileManager.fileExists(atPath: pkgURL.path)
        do {
            let provider: any WPESceneAssetProvider
            let assetStorage: SceneAssetStorage
            if packaged {
                provider = try await WPEPackageSceneAssetProvider.open(packageURL: pkgURL)
                assetStorage = .packageSource(fileName: pkgURL.lastPathComponent)
            } else {
                provider = WPEDirectorySceneAssetProvider(rootURL: folderURL)
                assetStorage = .sourceDirectory
            }
            let document = try WPESceneDocumentParser.parse(data: provider.data(atRelativePath: project.entryFile))
            let descriptor = sceneDescriptor(document: document, provider: provider, assetStorage: assetStorage,
                                             project: project, mountOrigin: nil,
                                             cacheRelativePath: cacheRelativePath(for: project))
            let origin = makeOrigin(
                project: project,
                sourceBookmark: sourceBookmark,
                cacheRelativePath: cacheRelativePath(for: project),
                resourceLocation: .cache
            )
            if descriptor.capabilityTier == .unsupported {
                return .unsupported(origin: origin)
            }
            return .ready(.scene(descriptor), origin: origin)
        } catch let error as CancellationError {
            throw error
        } catch {
            let origin = makeOrigin(project: project, sourceBookmark: sourceBookmark, cacheRelativePath: cacheRelativePath(for: project), resourceLocation: .cache)
            let descriptor = SceneDescriptor(workshopID: project.workshopID, cacheRelativePath: cacheRelativePath(for: project), entryFile: project.entryFile, capabilityTier: .imageOnly, assetStorage: packaged ? .packageSource(fileName: pkgURL.lastPathComponent) : .sourceDirectory, dependencyWorkshopIDs: project.dependencyWorkshopIDs)
            return .sceneFailure(cause: SceneFailureCause.make(error), origin: origin, descriptor: descriptor)
        }
    }

    private func makeOrigin(
        project: WallpaperEngineProject,
        sourceBookmark: Data,
        cacheRelativePath: String?,
        resourceLocation: WPEResourceLocation,
        missingDependencyIDs: [String] = [],
        originKind: HTMLOriginKind = .userLocal
    ) -> WPEOrigin {
        WPEOrigin(
            workshopID: project.workshopID,
            title: project.title,
            originalType: project.type,
            sourceFolderBookmark: sourceBookmark,
            cacheRelativePath: cacheRelativePath,
            previewFileName: project.previewFileName,
            entryFile: project.entryFile,
            resourceLocation: resourceLocation,
            dependencyWorkshopIDs: project.dependencyWorkshopIDs,
            missingDependencyIDs: missingDependencyIDs,
            requiresWindowsPlugin: project.requiresWindowsPlugin,
            originKind: originKind
        )
    }

    func missingDependencyIDs(inFolder folderURL: URL) async -> [String] {
        guard let project = try? WallpaperEngineProject.read(from: folderURL) else { return [] }
        return await missingDependencies(declared: project.dependencyWorkshopIDs, sourceFolderURL: folderURL)
    }

    /// Returns the subset of `declared` workshop IDs whose payload is not currently available as a sibling folder.
    private func missingDependencies(declared: [String], sourceFolderURL: URL) async -> [String] {
        guard !declared.isEmpty else { return [] }
        let available = subscribedWorkshopIDs(declared: declared, sourceFolderURL: sourceFolderURL)
        return declared.filter { !available.contains($0) }
    }

    private func subscribedWorkshopIDs(declared: [String], sourceFolderURL: URL) -> Set<String> {
        let workshopRoot = sourceFolderURL.deletingLastPathComponent()
        var hits: Set<String> = []
        for id in declared {
            guard WPEPathSafety.isSafeProjectID(id) else { continue }
            let dependencyURL = workshopRoot.appendingPathComponent(id, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: dependencyURL.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                continue
            }
            let manifest = dependencyURL.appendingPathComponent("project.json")
            if fileManager.fileExists(atPath: manifest.path) {
                hits.insert(id)
            }
        }
        return hits
    }

    private func cacheRelativePath(for project: WallpaperEngineProject) -> String {
        "wpe-cache/\(project.workshopID)"
    }


    private func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return String(describing: error)
    }
}

func sortedPreflightFeatureFlags(_ flags: Set<WPESceneFeatureFlag>) -> [WPESceneFeatureFlag] {
    flags.sorted { $0.rawValue < $1.rawValue }
}

@MainActor
func sceneDescriptor(
    document: WPESceneDocument,
    provider: any WPESceneAssetProvider,
    assetStorage: SceneAssetStorage,
    project: WallpaperEngineProject,
    mountOrigin: WPEOrigin?,
    cacheRelativePath: String
) -> SceneDescriptor {
    let dependencyMounts = WPEDependencyMountResolver().mounts(
        dependencyWorkshopIDs: project.dependencyWorkshopIDs,
        origin: mountOrigin
    )
    let tier = WPESceneCapabilityClassifier().capabilityTier(
        for: document,
        primaryProvider: provider,
        dependencyMounts: dependencyMounts,
        engineAssetsRootURL: WPEEngineAssetsLibrary.shared.resolveAuthorizedRoot()
    )
    let preflight = WPEScenePreflight.classify(document: document, project: project, scenePackageEntries: provider.entryNames)
    return SceneDescriptor(
        workshopID: project.workshopID,
        cacheRelativePath: cacheRelativePath,
        entryFile: project.entryFile,
        capabilityTier: tier,
        assetStorage: assetStorage,
        dependencyWorkshopIDs: project.dependencyWorkshopIDs,
        preflightTier: preflight.tier,
        preflightFeatureFlags: sortedPreflightFeatureFlags(preflight.featureFlags)
    )
}
#endif
