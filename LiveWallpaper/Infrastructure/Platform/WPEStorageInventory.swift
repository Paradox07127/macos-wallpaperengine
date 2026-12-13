#if !LITE_BUILD
import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE

struct WPEStorageInventory: Sendable {
    struct ProjectEntry: Sendable, Identifiable {
        let workshopID: String
        let sizeBytes: UInt64
        let folderURL: URL
        /// Top-level `title` of the project's `project.json`; nil when absent, empty or unreadable.
        let title: String?
        var id: String {
            workshopID
        }
    }

    /// Downloaded Workshop wallpapers, largest first.
    let projects: [ProjectEntry]
    let projectsTotalBytes: UInt64
    let projectsRootURL: URL?
    /// The bookmarked Steam library `projectsRootURL` sits under. Revealing the
    /// tree needs its scope, and a derived child URL cannot open one itself.
    var projectsScopeRootURL: URL?
    /// Footprint of the linked Wallpaper Engine assets, 0 when none is linked.
    let engineAssetsBytes: UInt64
    let engineAssetsURL: URL?
    var engineAssetsScopeRootURL: URL?
    var isIncomplete = false

    struct ScanRoots: Sendable {
        let steamRoot: URL?
        let engineAssetsRoot: URL?

        /// `engineRoot` is the folder holding `assets/`; an assets-only grant does not cover the rest of it.
        static func linked(steamRoot: URL?, engineRoot: URL?) -> ScanRoots {
            ScanRoots(steamRoot: steamRoot, engineAssetsRoot: engineRoot?.appendingPathComponent("assets", isDirectory: true))
        }
    }

    @MainActor
    static func compute(doctor: SteamCMDDoctorService) async -> WPEStorageInventory {
        let steamAccess = try? doctor.beginWorkdirAccess()
        let steamRoot = steamAccess?.url
        let assetsAccess = WPEEngineAssetsLibrary.shared.beginAuthorizedRootAccess()
        let steamScopeRoot = steamAccess?.scopedURL
        defer {
            steamAccess?.end()
            assetsAccess?.end()
        }
        var inventory = await WPEStorageInventoryScanner.shared.scan(
            roots: .linked(steamRoot: steamRoot, engineRoot: assetsAccess?.root)
        )
        inventory.engineAssetsScopeRootURL = assetsAccess?.scopedURL
        inventory.projectsScopeRootURL = steamScopeRoot
        return inventory
    }
}

actor WPEStorageInventoryScanner {
    static let shared = WPEStorageInventoryScanner()

    func scan(
        roots: WPEStorageInventory.ScanRoots,
        budget: Int = WPEStoragePaths.defaultWalkBudget
    ) async -> WPEStorageInventory {
        // A budget PER ROOT, not one shared across both: a shared counter let whichever ran first spend it all and report the other as empty.
        async let assets = Self.scanEngineAssets(root: roots.engineAssetsRoot, budget: budget)
        async let workshop = Self.scanProjects(steamRoot: roots.steamRoot, budget: budget)
        let (assetsBytes, assetsURL, assetsComplete) = await assets
        let (projects, root, projectsComplete) = await workshop
        let isIncomplete = !assetsComplete || !projectsComplete
        if isIncomplete {
            Logger.warning(
                "Storage inventory stopped early or hit unreadable entries (budget \(budget)); reported sizes are lower bounds",
                category: .fileAccess
            )
        }
        return WPEStorageInventory(
            projects: projects,
            projectsTotalBytes: projects.reduce(0) { $0 + $1.sizeBytes },
            projectsRootURL: root,
            projectsScopeRootURL: roots.steamRoot,
            engineAssetsBytes: assetsBytes,
            engineAssetsURL: assetsURL,
            isIncomplete: isIncomplete
        )
    }

    private static func scanProjects(steamRoot: URL?, budget: Int) -> ([WPEStorageInventory.ProjectEntry], URL?, complete: Bool) {
        guard let steamRoot else { return ([], nil, true) }
        let fileManager = FileManager()
        var visited = 0
        var complete = true
        let root = SteamLibraryPaths.workshopContentRoot(steamRoot: steamRoot)
        let children: [URL]
        do {
            children = try fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            let cocoa = error as NSError
            let missing = cocoa.domain == NSCocoaErrorDomain && cocoa.code == NSFileReadNoSuchFileError
            // A reachable library without the content folder has simply downloaded nothing yet.
            if !missing || (try? steamRoot.checkResourceIsReachable()) != true {
                complete = false
            }
            return ([], nil, complete)
        }

        var entries: [WPEStorageInventory.ProjectEntry] = []
        for child in children {
            guard !Task.isCancelled, visited < budget else {
                complete = false
                break
            }
            let id = child.lastPathComponent
            guard WPEPathSafety.isSafeProjectID(id) else { continue }
            guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
                complete = false
                continue
            }
            // A symlinked id folder could point anywhere; refuse to walk it.
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let bytes = WPEStoragePaths.allocatedBytes(
                at: child,
                fileManager: fileManager,
                budget: budget,
                visited: &visited,
                complete: &complete
            )
            guard bytes > 0 else { continue }
            entries.append(
                WPEStorageInventory.ProjectEntry(workshopID: id, sizeBytes: bytes, folderURL: child, title: manifestTitle(in: child))
            )
        }
        return (entries.sorted { $0.sizeBytes > $1.sizeBytes }, root, complete && visited < budget)
    }

    private static func manifestTitle(in folder: URL) -> String? {
        guard let data = ResourceUtilities.boundedProjectManifestData(inFolder: folder),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = (manifest["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    private static func scanEngineAssets(root: URL?, budget: Int) -> (UInt64, URL?, complete: Bool) {
        guard let root else { return (0, nil, true) }
        let fileManager = FileManager()
        guard fileManager.fileExists(atPath: root.path(percentEncoded: false)) else { return (0, nil, false) }
        var visited = 0
        var complete = true
        let bytes = WPEStoragePaths.allocatedBytes(
            at: root,
            fileManager: fileManager,
            budget: budget,
            visited: &visited,
            complete: &complete
        )
        complete = complete && visited < budget
        return bytes > 0 ? (bytes, root, complete) : (0, nil, complete)
    }
}
#endif
