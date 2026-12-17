#if !LITE_BUILD
import AppKit
import Foundation
import LiveWallpaperCore
import Observation

@MainActor
@Observable
final class WPEEngineAssetsLibrary {
    static let shared = WPEEngineAssetsLibrary()

    private(set) var isAuthorized: Bool
    private(set) var lastError: String?
    private(set) var engineRootDisplayName: String?
    private(set) var releaseHealth = ReleaseHealth.current
    var hasOutdatedAssets: Bool { releaseHealth != .current }

    init() {
        self.isAuthorized = false
        self.lastError = nil
        self.engineRootDisplayName = nil
        _ = resolveAuthorizedRoot()
    }

    func requestAccess() async -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = Self.suggestedDirectoryToGrant()
        panel.prompt = L10n.Panel.grantAccess
        panel.message = String(
            localized: "Choose your Wallpaper Engine install folder. It must contain an assets folder.",
            defaultValue: "Choose your Wallpaper Engine install folder. It must contain an assets folder.",
            bundle: .appLanguage, comment: "Wallpaper Engine assets folder access panel message."
        )

        guard panel.runModal() == .OK, let selectedURL = panel.url else {
            return false
        }

        guard let engineRoot = Self.validatedEngineRoot(from: selectedURL) else {
            let message = String(
                localized: "The selected folder doesn't contain Wallpaper Engine assets. Choose the wallpaper_engine install folder or Wallpaper Engine.app.",
                defaultValue: "The selected folder doesn't contain Wallpaper Engine assets. Choose the wallpaper_engine install folder or Wallpaper Engine.app.",
                bundle: .appLanguage, comment: "Wallpaper Engine assets folder validation error."
            )
            Logger.warning(message, category: .fileAccess)
            lastError = message
            return false
        }

        do {
            // Bookmark the panel URL, not parent-normalized `engineRoot` (assets/ pick).
            let bookmarkData = try DirectoryBookmarks.createReadOnlyBookmark(for: selectedURL)
            // A manual link supersedes any prior downloaded install — drop the
            // managed marker so `resolveAuthorizedRoot` honors the new folder.
            SettingsManager.shared.wpeEngineAssetsManagedBuildID = nil
            SettingsManager.shared.saveWPEEngineAssetsBookmark(bookmarkData)
            isAuthorized = true
            engineRootDisplayName = engineRoot.lastPathComponent
            releaseHealth = Self.releaseHealth(engineRoot)
            lastError = nil
            return true
        } catch {
            let message = "Failed to save Wallpaper Engine assets access: \(error.localizedDescription)"
            Logger.error(message, category: .fileAccess)
            lastError = String(
                localized: "Couldn't save access to the Wallpaper Engine assets. Choose the folder again to grant access.",
                bundle: .appLanguage, comment: "Engine-assets bookmark creation failed; technical details are logged separately."
            )
            return false
        }
    }

    func resolveAuthorizedRoot() -> URL? {
        if let managed = Self.managedInstallRoot() {
            isAuthorized = true
            engineRootDisplayName = Self.managedDisplayName
            let buildID = SettingsManager.shared.wpeEngineAssetsManagedBuildID
            releaseHealth = SecurityScopedBookmarkResolver.withScopedAccess(managed) { _ in Self.releaseHealth(managed, managedBuildID: buildID) }
            lastError = nil
            return managed
        }
        return resolveAuthorizedRoot(using: DirectoryBookmarks.resolveDirectoryBookmark)
    }

    /// The engine root to show and scan, with the sandbox scope held on the URL of the resolve that found it until `end()`.
    struct RootAccess {
        let root: URL
        /// The resolved URL itself; `root` may be a derived copy that cannot open the scope.
        let scopedURL: URL
        let isOpen: Bool

        init(root: URL, scopedURL: URL) {
            self.root = root
            self.scopedURL = scopedURL
            isOpen = scopedURL.startAccessingSecurityScopedResource()
        }

        func end() {
            if isOpen {
                scopedURL.stopAccessingSecurityScopedResource()
            }
        }
    }

    /// `resolveAuthorizedRoot()` with its one resolve's scope kept open; nil when there is no usable root.
    func beginAuthorizedRootAccess() -> RootAccess? {
        if let managed = Self.managedInstallRoot() {
            isAuthorized = true
            engineRootDisplayName = Self.managedDisplayName
            let buildID = SettingsManager.shared.wpeEngineAssetsManagedBuildID
            releaseHealth = SecurityScopedBookmarkResolver.withScopedAccess(managed) { _ in Self.releaseHealth(managed, managedBuildID: buildID) }
            lastError = nil
            return RootAccess(root: managed, scopedURL: managed)
        }
        return authorizedRoot(using: DirectoryBookmarks.resolveDirectoryBookmark).map {
            RootAccess(root: $0.root, scopedURL: $0.resolved)
        }
    }

    func refresh() {
        _ = resolveAuthorizedRoot()
        if !Self.hasManagedInstall && SettingsManager.shared.loadWPEEngineAssetsBookmark() == nil {
            isAuthorized = false
            engineRootDisplayName = nil
        }
    }

    func clearAccess() {
        SettingsManager.shared.wpeEngineAssetsManagedBuildID = nil
        SettingsManager.shared.clearWPEEngineAssetsBookmark()
        isAuthorized = false
        engineRootDisplayName = nil
        releaseHealth = .current
        lastError = nil
    }
}

// MARK: - Managed (downloaded) install

extension WPEEngineAssetsLibrary {
    /// Durable marker used when disk publication completed but Steam's build ID was unavailable.
    nonisolated static let unknownManagedBuildMarker = "0"

    static var managedDisplayName: String { String(
        localized: "Wallpaper Engine (downloaded)",
        defaultValue: "Wallpaper Engine (downloaded)",
        bundle: .appLanguage, comment: "Engine-assets status when the assets were downloaded in-app via SteamCMD."
    ) }

    nonisolated static func sharedLibraryInstallRoot(steamRoot: URL) -> URL {
        steamRoot.appendingPathComponent("steamapps/common/wallpaper_engine", isDirectory: true)
    }

    static var hasManagedInstall: Bool { managedInstallRoot() != nil }

    static func managedInstallRoot(fileManager: FileManager = .default) -> URL? {
        guard SettingsManager.shared.wpeEngineAssetsManagedBuildID != nil,
              let bookmark = SettingsManager.shared.loadWPEEngineAssetsBookmark(),
              case .success(let resolved) = SecurityScopedBookmarkResolver.shared.resolve(
                bookmark,
                target: .transient
              )
        else {
            if SettingsManager.shared.wpeEngineAssetsManagedBuildID != nil,
               SettingsManager.shared.loadWPEEngineAssetsBookmark() == nil {
                SettingsManager.shared.wpeEngineAssetsManagedBuildID = nil
            }
            return nil
        }
        let didStart = resolved.url.startAccessingSecurityScopedResource()
        defer { if didStart { resolved.url.stopAccessingSecurityScopedResource() } }
        if hasAssetsSubdirectory(resolved.url, fileManager: fileManager) { return resolved.url }
        // Scope failures are transient after leaving the container — don't clear the marker.
        guard didStart, managedAssetsAreMissing(resolved.url) else {
            Logger.info(
                "Wallpaper Engine assets are temporarily unreachable; keeping the link",
                category: .fileAccess
            )
            return nil
        }
        SettingsManager.shared.wpeEngineAssetsManagedBuildID = nil
        return nil
    }

    @discardableResult
    static func adoptManagedInstall(at root: URL, buildID: String?) -> Bool {
        do {
            let bookmark = try DirectoryBookmarks.createReadOnlyBookmark(for: root)
            SettingsManager.shared.saveWPEEngineAssetsBookmark(bookmark)
            SettingsManager.shared.wpeEngineAssetsManagedBuildID =
                buildID ?? unknownManagedBuildMarker
            return true
        } catch {
            Logger.error(
                "Failed to bookmark the connector-installed Wallpaper Engine assets: \(error.localizedDescription)",
                category: .fileAccess
            )
            return false
        }
    }

    /// Container-local roots need no security scope (startAccessing returns false there).
    nonisolated static func isContainerInternal(_ url: URL) -> Bool {
        let home = canonicalPath(URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
        let target = canonicalPath(url)
        return target == home || target.hasPrefix(home + "/")
    }

    /// Symlink-resolved path without trailing slash (avoids `//` containment mismatch).
    nonisolated static func canonicalPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

// MARK: - Bookmark Resolution

extension WPEEngineAssetsLibrary {
    typealias DirectoryBookmarkResolver = (Data) throws -> DirectoryBookmarkResolution

    func resolveAuthorizedRoot(using resolver: DirectoryBookmarkResolver) -> URL? {
        authorizedRoot(using: resolver)?.root
    }

    /// `resolved` is the URL the bookmark resolve returned, the one that can open the scope.
    private func authorizedRoot(using resolver: DirectoryBookmarkResolver) -> (root: URL, resolved: URL)? {
        guard let bookmarkData = SettingsManager.shared.loadWPEEngineAssetsBookmark() else {
            isAuthorized = false
            engineRootDisplayName = nil
            releaseHealth = .current
            lastError = nil
            return nil
        }

        do {
            let resolution = try resolver(bookmarkData)
                // The fileExists probes need the scope open — outside the container a
                // valid grant otherwise reads as "no assets" (managed path already
                // holds it in managedInstallRoot).
            let (validatedRoot, health) = SecurityScopedBookmarkResolver.withScopedAccess(resolution.url) { _ in
                let root = Self.validatedEngineRoot(from: resolution.url)
                return (root, root.map { Self.releaseHealth($0) } ?? .unreadable)
            }
            // No assets/ → unauthorized for resolution; keep bookmark (may be transient).
                guard let rootURL = validatedRoot else {
                Logger.warning(
                    "Resolved Wallpaper Engine root has no assets folder; treating as unauthorized: \(resolution.url.path(percentEncoded: false))",
                    category: .fileAccess
                )
                isAuthorized = false
                engineRootDisplayName = nil
                releaseHealth = health
                lastError = nil
                return nil
            }

            if resolution.isStale {
                Logger.info(
                    "Wallpaper Engine assets bookmark is stale; refreshing in place",
                    category: .fileAccess
                )
                // Re-bookmark the granted/resolved URL, not parent-normalized rootURL.
                SecurityScopedBookmarkResolver.withScopedAccess(resolution.url) { _ in
                    if let fresh = try? DirectoryBookmarks.createReadOnlyBookmark(for: resolution.url) {
                        SettingsManager.shared.saveWPEEngineAssetsBookmark(fresh)
                    }
                }
            }

            isAuthorized = true
            engineRootDisplayName = rootURL.lastPathComponent
            releaseHealth = health
            lastError = nil
            return (rootURL, resolution.url)
        } catch {
            let message = "Failed to resolve Wallpaper Engine assets bookmark: \(error.localizedDescription)"
            Logger.error(message, category: .fileAccess)
            isAuthorized = false
            engineRootDisplayName = nil
            releaseHealth = .unreadable
            lastError = String(
                localized: "Couldn't access the linked Wallpaper Engine assets. Choose the folder again to restore access.",
                bundle: .appLanguage, comment: "Engine-assets bookmark resolution failed; technical details are logged separately."
            )
            return nil
        }
    }
}

// MARK: - Location Helpers

extension WPEEngineAssetsLibrary {
    nonisolated static func suggestedDirectoryToGrant(fileManager: FileManager = .default) -> URL? {
        let steamRoot = SystemWallpaperPaths.realHomeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Steam", isDirectory: true)
            .appendingPathComponent("steamapps", isDirectory: true)
            .appendingPathComponent("common", isDirectory: true)
            .appendingPathComponent("wallpaper_engine", isDirectory: true)
        let appRoot = URL(fileURLWithPath: "/Applications/Wallpaper Engine.app", isDirectory: true)
        let appResources = appRoot
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)

        let candidates = [steamRoot, appResources, appRoot]
        if let valid = candidates.compactMap({ validatedEngineRoot(from: $0, fileManager: fileManager) }).first {
            return valid
        }
        if let existing = candidates.first(where: { DirectoryBookmarks.directoryExists($0, fileManager: fileManager) }) {
            return existing
        }
        return steamRoot.deletingLastPathComponent()
    }

    nonisolated static func validatedEngineRoot(from selectedURL: URL, fileManager: FileManager = .default) -> URL? {
        let root = selectedURL.standardizedFileURL.resolvingSymlinksInPath()
        if hasAssetsSubdirectory(root, fileManager: fileManager) {
            return root
        }

        let appResources = root
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        if hasAssetsSubdirectory(appResources, fileManager: fileManager) {
            return appResources
        }

        // The user may have drilled into the `assets` folder itself; its parent
        // is the canonical root (the resolver appends `assets/` again).
        if root.lastPathComponent == "assets",
           DirectoryBookmarks.directoryExists(root, fileManager: fileManager),
           hasAssetsSubdirectory(root.deletingLastPathComponent(), fileManager: fileManager) {
            return root.deletingLastPathComponent()
        }
        return nil
    }

    enum ReleaseHealth: Equatable {
        case current
        case unreadable
        case incomplete
        case obsolete
    }

    nonisolated static let requiredReleaseFiles = [
        "scripts/jsclasses/baseclasses.js",
        "materials/util/depthresolve.json",
        "materials/util/ssao.json",
        "materials/util/volumetrics_directional.json",
        "shaders/common_depth.h",
        "shaders/common_volumetrics.h",
        "shaders/depthresolve.frag",
        "shaders/depthresolve.vert",
        "shaders/ssao.frag",
        "shaders/ssao.vert",
        "shaders/volumetricsdirectional.frag",
        "shaders/volumetricsdirectional.vert",
    ]

    nonisolated static let lastPre29SteamBuildID = 27_098_361

    nonisolated static func releaseHealth(
        _ rootURL: URL,
        managedBuildID: String? = nil,
        fileManager: FileManager = .default
    ) -> ReleaseHealth {
        enum Entry: Equatable {
            case missing, unreadable, directory, file(size: off_t), other
        }
        func entry(_ path: String) -> Entry {
            var info = stat()
            guard stat(path, &info) == 0 else { return [ENOENT, ENOTDIR].contains(errno) ? .missing : .unreadable }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: return .directory
            case S_IFREG: return .file(size: info.st_size)
            default: return .other
            }
        }
        let assets = rootURL.appendingPathComponent("assets", isDirectory: true)
        guard fileManager.isReadableFile(atPath: assets.path(percentEncoded: false)) else { return .unreadable }
        if let managedBuildID, managedBuildID != unknownManagedBuildMarker, let buildNumber = Int(managedBuildID) {
            if buildNumber <= lastPre29SteamBuildID { return .obsolete }
        } else {
            let markers = ["datasets", "quickeffects"].map { entry(assets.appendingPathComponent($0).path(percentEncoded: false)) }
            if !markers.contains(.directory) { return markers.contains(.unreadable) ? .unreadable : .obsolete }
        }
        for relativePath in requiredReleaseFiles {
            let path = assets.appendingPathComponent(relativePath).path(percentEncoded: false)
            switch entry(path) {
            case .unreadable: return .unreadable
            case let .file(size) where size > 0:
                guard fileManager.isReadableFile(atPath: path) else { return .unreadable }
            default: return .incomplete
            }
        }
        return .current
    }

    nonisolated static func managedAssetsAreMissing(_ rootURL: URL) -> Bool {
        var info = stat()
        guard stat(rootURL.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        let assets = rootURL.appendingPathComponent("assets", isDirectory: true).path(percentEncoded: false)
        guard stat(assets, &info) == 0 else { return [ENOENT, ENOTDIR].contains(errno) }
        return info.st_mode & S_IFMT != S_IFDIR
    }

    nonisolated static func hasAssetsSubdirectory(_ rootURL: URL, fileManager: FileManager = .default) -> Bool {
        DirectoryBookmarks.directoryExists(rootURL.appendingPathComponent("assets", isDirectory: true), fileManager: fileManager)
    }
}
#endif
