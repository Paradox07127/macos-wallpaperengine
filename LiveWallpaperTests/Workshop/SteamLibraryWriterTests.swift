import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Testing

@Suite("Steam library write containment")
struct SteamLibraryPathsTests {
    private var contentRoot: URL { SteamLibraryPaths.workshopContentRoot() }

    /// The lenient `WPEPathSafety` check is a different contract and must NOT be tightened to match this one.
    @Test("Workshop ids are exactly 1-20 ASCII digits on the connector boundary")
    func workshopIDBoundaryIsASCIIDigitsOnly() {
        #expect(SteamLibraryPaths.isSafeWorkshopID("1"))
        #expect(SteamLibraryPaths.isSafeWorkshopID("3725117707"))
        #expect(SteamLibraryPaths.isSafeWorkshopID(String(repeating: "9", count: 20)))

        #expect(!SteamLibraryPaths.isSafeWorkshopID(""))
        #expect(!SteamLibraryPaths.isSafeWorkshopID(String(repeating: "9", count: 21)))
        #expect(!SteamLibraryPaths.isSafeWorkshopID("123abc"))
        #expect(!SteamLibraryPaths.isSafeWorkshopID(" 123"))
        #expect(!SteamLibraryPaths.isSafeWorkshopID("123\n"))
        #expect(!SteamLibraryPaths.isSafeWorkshopID("\u{FF11}\u{FF12}\u{FF13}"), "fullwidth digits")
        #expect(!SteamLibraryPaths.isSafeWorkshopID("\u{2460}"), "circled one")
        #expect(!SteamLibraryPaths.isSafeWorkshopID("\u{0664}"), "Arabic-Indic four")
        #expect(!SteamLibraryPaths.isSafeWorkshopID("-123"))
        #expect(!SteamLibraryPaths.isSafeWorkshopID("12.3"))
    }

    @Test("Nothing outside the Steam profile is writable")
    func pathsOutsideSteamAreRefused() {
        let steam = SteamLibraryPaths.steamRoot()
        #expect(!SteamLibraryPaths.isWritable(URL(fileURLWithPath: "/"), steamRoot: steam))
        #expect(!SteamLibraryPaths.isWritable(URL(fileURLWithPath: "/Applications"), steamRoot: steam))
        #expect(!SteamLibraryPaths.isWritable(
            URL(fileURLWithPath: SteamConnectorEnvironmentProbe.posixHomeDirectory()),
            steamRoot: steam
        ))
        #expect(!SteamLibraryPaths.isWritable(
            URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support/Steam/steamapps/common/wallpaper_engine"),
            steamRoot: steam
        ))
    }

}

@Suite("SteamCMD progress line")
struct SteamCMDProgressLineTests {
    @Test("The detailed form yields fraction and byte counts")
    func parsesDetailedForm() throws {
        let progress = try #require(
            SteamCMDProgressLine.parse("Update state (0x61) downloading, progress: 42.34 (12345 / 67890)")
        )
        #expect(progress.phase == .downloading)
        #expect(progress.fraction.map { abs($0 - 0.4234) < 0.0001 } == true)
        #expect(progress.downloadedBytes == 12345)
        #expect(progress.totalBytes == 67890)
    }
}

@Suite("Steam write containment against symlinks")
struct SteamLibrarySymlinkContainmentTests {
    private func makeSteamTree() throws -> (root: URL, cleanup: () -> Void) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("steam-containment-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("steamapps/workshop/content/431960", isDirectory: true),
            withIntermediateDirectories: true
        )
        return (root, { try? FileManager.default.removeItem(at: root) })
    }

    @Test("A symlinked ancestor makes everything under it unwritable")
    func symlinkedAncestorIsRefused() throws {
        let tree = try makeSteamTree()
        defer { tree.cleanup() }

        let outside = tree.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(
            at: outside.appendingPathComponent("3725117707", isDirectory: true),
            withIntermediateDirectories: true
        )
        let contentRoot = tree.root.appendingPathComponent("steamapps/workshop/content/431960")
        try FileManager.default.removeItem(at: contentRoot)
        try FileManager.default.createSymbolicLink(at: contentRoot, withDestinationURL: outside)

        #expect(!SteamLibraryPaths.isWritable(contentRoot, steamRoot: tree.root))
        #expect(!SteamLibraryPaths.isWritable(
            contentRoot.appendingPathComponent("3725117707"), steamRoot: tree.root
        ))
    }

    @Test("A symlinked leaf is refused too")
    func symlinkedLeafIsRefused() throws {
        let tree = try makeSteamTree()
        defer { tree.cleanup() }
        let outside = tree.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let item = tree.root.appendingPathComponent("steamapps/workshop/content/431960/3725117707")
        try FileManager.default.createSymbolicLink(at: item, withDestinationURL: outside)
        #expect(!SteamLibraryPaths.isWritable(item, steamRoot: tree.root))
    }

    @Test("Paths outside the two subtrees stay refused")
    func nonAllowedSubtreesAreRefused() throws {
        let tree = try makeSteamTree()
        defer { tree.cleanup() }
        #expect(!SteamLibraryPaths.isWritable(tree.root.appendingPathComponent("config"), steamRoot: tree.root))
        #expect(!SteamLibraryPaths.isWritable(tree.root.appendingPathComponent("steamapps"), steamRoot: tree.root))
        #expect(!SteamLibraryPaths.isWritable(
            tree.root.appendingPathComponent("steamapps/workshop/content/431960/../../../config"),
            steamRoot: tree.root
        ))
    }
}
@Suite("Public build branch isolation")
struct PublicBranchIsolationTests {
    @Test("The depot manifest's public block is skipped in favour of the branches block")
    func depotManifestPublicBlockIsNotMistakenForTheBranch() {
        let dump = """
        "431960"
        {
            "depots"
            {
                "431961"
                {
                    "manifests"
                    {
                        "public"
                        {
                            "gid"  "3687007859740550172"
                            "size"  "826275581"
                            "download"  "377252704"
                        }
                        "beta"
                        {
                            "gid"  "7042750516601784480"
                            "size"  "1135796960"
                            "download"  "662600352"
                        }
                    }
                }
                "branches"
                {
                    "beta"
                    {
                        "buildid"  "24783785"
                        "description"  "public beta testing, preview for next update"
                    }
                    "public"
                    {
                        "buildid"  "23967692"
                        "timeupdated"  "1782747434"
                    }
                }
            }
        }
        """
        #expect(SteamConnectorBuildInfo.parsePublicBuildID(from: dump) == "23967692")
    }
}

@Suite("Connector queue-wait expiry")
struct ConnectorQueueExpiryTests {
    @Test("Every queued SteamCMD entry point checks the caller has not given up")
    func everyQueuedBodyChecksExpiry() throws {
        let source = try String(
            contentsOf: RepositoryRoot.url("SteamConnector/SteamConnector.swift"),
            encoding: .utf8
        )
        let serialBodies = source.components(separatedBy: "Self.steamCMDQueue.async {").dropFirst()
        let downloadBodies = source.components(separatedBy: "Self.downloadQueue.addOperation {").dropFirst()
        let enqueues = serialBodies.count + downloadBodies.count
        // Both queues capture the caller before enqueueing. Isolated downloads also reject cancelled jobs,
        // after installing their response/cleanup defer and before preparing the workspace.
        let captures = source.components(separatedBy: "let liveness = callerLiveness").count - 1
        let serialGuards = serialBodies.filter {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("guard liveness.isLive(enqueuedAt: enqueuedAt) else")
        }.count
        let downloadGuards = downloadBodies.filter {
            $0.components(separatedBy: "let workspace: URL")[0]
                .contains("guard liveness.isLive(enqueuedAt: enqueuedAt), !job.isCancelled else")
        }.count
        let guards = serialGuards + downloadGuards
        #expect(enqueues > 0)
        #expect(captures == enqueues, "a queued body enqueues without capturing the caller's liveness")
        #expect(guards == enqueues, "a queued body is missing its abandonment check")
    }
}

@Suite("SteamCMD child environment")
struct SteamCMDChildEnvironmentTests {
    @Test("Nothing that could redirect loading or leak credentials survives")
    func dangerousVariablesAreAbsent() {
        let env = SteamCMDChildEnvironment.make()
        for key in [
            "DYLD_INSERT_LIBRARIES", "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH",
            "SSH_AUTH_SOCK", "http_proxy", "https_proxy", "LD_PRELOAD",
        ] {
            #expect(env[key] == nil, "\(key) reached the child")
        }
    }

    /// A source-text ratchet on purpose: `SteamConnector.swift` is not reachable from this target,
    /// so dropping the assignment would leave every test above green.
    @Test("The spawn actually applies the whitelist")
    func spawnUsesTheWhitelist() throws {
        let source = try String(
            contentsOf: RepositoryRoot.url("SteamConnector/SteamConnector.swift"),
            encoding: .utf8
        )
        // Count invariant, not `contains`: a second spawn point sharing the first one's assignment
        // is exactly what `contains` cannot see.
        let spawns = source.components(separatedBy: "Process()").count - 1
        let whitelisted = source.components(
            separatedBy: "process.environment = SteamCMDChildEnvironment.make(home:"
        ).count - 1
        #expect(spawns >= 1)
        #expect(
            whitelisted == spawns,
            "every Process() in the connector must apply SteamCMDChildEnvironment"
        )
    }
}

@Suite("Steam library writer, behaviour")
struct SteamLibraryWriterBehaviourTests {
    @Test("Publishing merges target-only entries into the new tree without following links")
    func publishMergesTargetOnlyEntries() throws {
        let source = try Self.makeTree()
        let target = try Self.makeTree()
        defer { source.cleanup(); target.cleanup() }
        let fm = FileManager.default
        try fm.createDirectory(at: target.item.appendingPathComponent("extra"), withIntermediateDirectories: true)
        try Data("user".utf8).write(to: target.item.appendingPathComponent("extra/user.txt"))
        try Data("local".utf8).write(to: target.item.appendingPathComponent("a/local.txt"))
        try Data("stale".utf8).write(to: target.item.appendingPathComponent("project.json"))
        try fm.createSymbolicLink(atPath: target.item.appendingPathComponent("link").path, withDestinationPath: "/etc/passwd")
        let published = try SteamLibraryWriter.publishContent(
            components: SteamLibraryPaths.workshopContentComponents + [Self.itemID], from: source.root, to: target.root
        )
        #expect(try String(contentsOf: published.appendingPathComponent("extra/user.txt"), encoding: .utf8) == "user")
        #expect(try String(contentsOf: published.appendingPathComponent("a/local.txt"), encoding: .utf8) == "local")
        #expect(try String(contentsOf: published.appendingPathComponent("a/preview.jpg"), encoding: .utf8) == "mid")
        #expect(try String(contentsOf: published.appendingPathComponent("project.json"), encoding: .utf8) == "scene")
        #expect(!Self.exists(published.appendingPathComponent("link")))
        let siblings = try fm.contentsOfDirectory(atPath: published.deletingLastPathComponent().path)
        #expect(siblings == [Self.itemID])
        #expect(!Self.exists(source.item))
    }

    @Test("Publishing rejects source links without losing the old item or source")
    func failedPublishKeepsBothTrees() throws {
        let source = try Self.makeTree()
        let target = try Self.makeTree()
        defer { source.cleanup(); target.cleanup() }
        try FileManager.default.createSymbolicLink(atPath: source.item.appendingPathComponent("link").path, withDestinationPath: "/etc/passwd")
        #expect(throws: SteamLibraryWriter.WriteError.self) {
            try SteamLibraryWriter.publishContent(
                components: SteamLibraryPaths.workshopContentComponents + [Self.itemID], from: source.root, to: target.root
            )
        }
        #expect(Self.exists(source.item.appendingPathComponent("project.json")))
        #expect(Self.exists(target.item.appendingPathComponent("project.json")))
        let siblings = try FileManager.default.contentsOfDirectory(atPath: target.item.deletingLastPathComponent().path)
        #expect(siblings == [Self.itemID])
    }

    @Test("A cancelled publication or linked ledger cannot change the old item")
    func publicationRefusesCancellationAndLinkedLedger() throws {
        let source = try Self.makeTree()
        let target = try Self.makeTree()
        defer { source.cleanup(); target.cleanup() }
        let original = target.item.appendingPathComponent("project.json")
        try Data("old".utf8).write(to: original)
        #expect(throws: CancellationError.self) {
            try SteamLibraryWriter.publishWorkshopItem(workshopID: Self.itemID, from: source.root, to: target.root, isCancelled: { true })
        }
        let leaf = target.root.appendingPathComponent("steamapps/workshop/appworkshop_431960.acf")
        let sentinel = target.root.appendingPathComponent("sentinel")
        try Data("untouched".utf8).write(to: sentinel)
        try FileManager.default.createSymbolicLink(at: leaf, withDestinationURL: sentinel)
        let workerLeaf = source.root.appendingPathComponent("steamapps/workshop/appworkshop_431960.acf")
        try Data("\"AppWorkshop\" { \"appid\" \"431960\" }".utf8).write(to: workerLeaf)
        #expect(throws: SteamLibraryWriter.WriteError.self) {
            try SteamLibraryWriter.publishWorkshopItem(workshopID: Self.itemID, from: source.root, to: target.root)
        }
        #expect(try String(contentsOf: original, encoding: .utf8) == "old")
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "untouched")
        #expect(Self.exists(source.item))
    }

    @Test("Worker snapshots are private and abandoned credentials are reaped without touching live workers")
    func workerAccountIsolationAndCrashRecovery() throws {
        let scratch = try Self.makeTree()
        defer { scratch.cleanup() }
        let home = scratch.root.path
        let source = try SteamCMDProfile.acquire(accountName: "test_account", realHome: home)
        close(source.fd)
        let sourceSteam = try SteamCMDProfile.steamRoot(accountName: "test_account", realHome: home)
        let config = sourceSteam.appendingPathComponent("config/config.vdf")
        let token = "fictional cached login"
        try token.write(to: config, atomically: true, encoding: .utf8)
        try "old library".write(to: config.deletingLastPathComponent().appendingPathComponent("libraryfolders.vdf"), atomically: true, encoding: .utf8)
        let first = try SteamLibraryWriter.prepareDownloadWorkspace(id: UUID(), realHome: home)
        try SteamLibraryWriter.snapshotDownloadAccount(accountName: "test_account", to: first.root, realHome: home)
        let copy = try SteamCMDProfile.steamRoot(accountName: "test_account", realHome: first.root.path).appendingPathComponent("config/config.vdf")
        #expect(try String(contentsOf: copy, encoding: .utf8) == token)
        #expect(try String(contentsOf: config, encoding: .utf8) == token)
        #expect(!Self.exists(copy.deletingLastPathComponent().appendingPathComponent("libraryfolders.vdf")))
        let mode = try FileManager.default.attributesOfItem(atPath: first.root.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        let second = try SteamLibraryWriter.prepareDownloadWorkspace(id: UUID(), realHome: home)
        #expect(Self.exists(copy), "a live worker was reaped")
        close(first.fd) // Simulate a crashed service releasing its OS lease.
        let third = try SteamLibraryWriter.prepareDownloadWorkspace(id: UUID(), realHome: home)
        #expect(!Self.exists(first.root), "abandoned cached credentials survived the next job")
        #expect(Self.exists(second.root))
        close(second.fd)
        close(third.fd)
    }

    private static let itemID = "3725117707"

    private static func makeTree() throws -> (root: URL, item: URL, cleanup: () -> Void) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("steam-writer-\(UUID().uuidString)", isDirectory: true)
        let item = SteamLibraryPaths.workshopContentRoot(steamRoot: root)
            .appendingPathComponent(itemID, isDirectory: true)
        try fm.createDirectory(at: item.appendingPathComponent("a/b/c"), withIntermediateDirectories: true)
        try Data("scene".utf8).write(to: item.appendingPathComponent("project.json"))
        try Data("nested".utf8).write(to: item.appendingPathComponent("a/b/c/scene.pkg"))
        try Data("mid".utf8).write(to: item.appendingPathComponent("a/preview.jpg"))
        return (root, item, { try? fm.removeItem(at: root) })
    }

    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0
    }

    @Test("A symlink inside the item is unlinked, its target untouched")
    func symlinkInsideItemIsNotFollowed() throws {
        let tree = try Self.makeTree()
        defer { tree.cleanup() }
        let fm = FileManager.default

        let outside = tree.root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let bystander = outside.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: bystander)
        try fm.createSymbolicLink(
            at: tree.item.appendingPathComponent("a/escape"),
            withDestinationURL: outside
        )

        let result = SteamLibraryWriter.deleteWorkshopItem(
            workshopID: Self.itemID,
            steamRoot: tree.root
        )

        #expect(result.outcome == .deleted)
        #expect(!Self.exists(tree.item))
        #expect(Self.exists(bystander))
        #expect(Self.exists(outside))
    }

    @Test("A non-numeric id is refused before any filesystem work")
    func unsafeIDIsRefused() throws {
        let tree = try Self.makeTree()
        defer { tree.cleanup() }
        for id in ["../../config", "3725117707/../..", "", "abc"] {
            let result = SteamLibraryWriter.deleteWorkshopItem(workshopID: id, steamRoot: tree.root)
            #expect(result.outcome == .refused, "accepted id \(id)")
        }
        #expect(Self.exists(tree.item))
    }

    @Test("A pathologically deep tree is refused, not descended")
    func deepTreeIsRefused() throws {
        let tree = try Self.makeTree()
        defer { tree.cleanup() }
        let deep = tree.item.appendingPathComponent(
            Array(repeating: "d", count: 80).joined(separator: "/")
        )
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)

        let result = SteamLibraryWriter.deleteWorkshopItem(
            workshopID: Self.itemID,
            steamRoot: tree.root
        )

        #expect(result.outcome == .refused)
        #expect(Self.exists(tree.item))
    }
}

@Suite("Wallpaper Engine prune, behaviour")
struct WallpaperEnginePruneBehaviourTests {
    private static func makeInstall(
        withAssets: Bool,
        assetsPopulated: Bool = true
    ) throws -> (root: URL, install: URL, cleanup: () -> Void) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("steam-prune-\(UUID().uuidString)", isDirectory: true)
        let install = SteamLibraryPaths.wallpaperEngineInstallRoot(steamRoot: root)
        try fm.createDirectory(at: install.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try Data("exe".utf8).write(to: install.appendingPathComponent("wallpaper64.exe"))
        try Data("dll".utf8).write(to: install.appendingPathComponent("bin/steam_api64.dll"))
        if withAssets {
            let assets = install.appendingPathComponent("assets/shaders", isDirectory: true)
            try fm.createDirectory(at: assets, withIntermediateDirectories: true)
            if assetsPopulated {
                try Data("frag".utf8).write(to: assets.appendingPathComponent("effect.frag"))
            } else {
                try fm.removeItem(at: install.appendingPathComponent("assets/shaders"))
            }
        }
        return (root, install, { try? fm.removeItem(at: root) })
    }

    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0
    }

    /// An empty `assets/` is a half-finished download, not a valid install.
    @Test("An empty assets/ aborts before anything is removed")
    func emptyAssetsRemovesNothing() throws {
        let tree = try Self.makeInstall(withAssets: true, assetsPopulated: false)
        defer { tree.cleanup() }

        #expect(throws: SteamLibraryWriter.WriteError.self) {
            try SteamLibraryWriter.pruneWallpaperEngineInstall(steamRoot: tree.root)
        }
        #expect(Self.exists(tree.install.appendingPathComponent("wallpaper64.exe")))
    }

    @Test("A symlinked install root is refused, its target untouched")
    func symlinkedInstallRootIsRefused() throws {
        let tree = try Self.makeInstall(withAssets: true)
        defer { tree.cleanup() }
        let fm = FileManager.default

        let outside = tree.root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside.appendingPathComponent("assets"), withIntermediateDirectories: true)
        let bystander = outside.appendingPathComponent("payroll.txt")
        try Data("keep".utf8).write(to: bystander)
        try fm.removeItem(at: tree.install)
        try fm.createSymbolicLink(at: tree.install, withDestinationURL: outside)

        #expect(throws: SteamLibraryWriter.WriteError.self) {
            try SteamLibraryWriter.pruneWallpaperEngineInstall(steamRoot: tree.root)
        }
        #expect(Self.exists(bystander))
    }
}

@Suite("Wallpaper Engine staging reset before an update")
struct WallpaperEngineStagingResetTests {
    private static func makeProfile(
        stateFlags: Int,
        installEntries: [String]
    ) throws -> (home: URL, steamapps: URL, cleanup: () -> Void) {
        let fm = FileManager.default
        let home = fm.temporaryDirectory
            .appendingPathComponent("steam-staging-reset-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let steamapps = try SteamCMDProfile.steamRoot(accountName: "alice", realHome: home.path)
            .appendingPathComponent("steamapps", isDirectory: true)
        let install = steamapps.appendingPathComponent("common/wallpaper_engine", isDirectory: true)
        try fm.createDirectory(at: install, withIntermediateDirectories: true)
        for entry in installEntries {
            try Data("x".utf8).write(to: install.appendingPathComponent(entry))
        }
        try fm.createDirectory(at: steamapps.appendingPathComponent("downloading/431960"), withIntermediateDirectories: true)
        try fm.createDirectory(at: steamapps.appendingPathComponent("temp/431960"), withIntermediateDirectories: true)
        try Data("\"AppState\"\n{\n\t\"appid\"\t\t\"431960\"\n\t\"StateFlags\"\t\t\"\(stateFlags)\"\n\t\"buildid\"\t\t\"23967692\"\n}\n".utf8)
            .write(to: steamapps.appendingPathComponent("appmanifest_431960.acf"))
        try Data("libs".utf8).write(to: steamapps.appendingPathComponent("libraryfolders.vdf"))
        return (home, steamapps, { try? fm.removeItem(at: home) })
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    @Test("A pruned install that still reads as installed loses its manifest and staged delta")
    func resetsPrunedInstall() throws {
        let profile = try Self.makeProfile(stateFlags: 1062, installEntries: [])
        defer { profile.cleanup() }
        #expect(try SteamLibraryWriter.resetPrunedWallpaperEngineStaging(accountName: "alice", realHome: profile.home.path))
        #expect(!Self.exists(profile.steamapps.appendingPathComponent("appmanifest_431960.acf")))
        #expect(!Self.exists(profile.steamapps.appendingPathComponent("downloading")))
        #expect(!Self.exists(profile.steamapps.appendingPathComponent("temp")))
        #expect(Self.exists(profile.steamapps.appendingPathComponent("libraryfolders.vdf")))
    }

    @Test("An interrupted first download keeps its staged bytes")
    func keepsInterruptedDownload() throws {
        let profile = try Self.makeProfile(stateFlags: 1026, installEntries: [])
        defer { profile.cleanup() }
        #expect(try !SteamLibraryWriter.resetPrunedWallpaperEngineStaging(accountName: "alice", realHome: profile.home.path))
        #expect(Self.exists(profile.steamapps.appendingPathComponent("appmanifest_431960.acf")))
        #expect(Self.exists(profile.steamapps.appendingPathComponent("downloading/431960")))
    }

    @Test("An install that still has its files is left for SteamCMD to patch")
    func keepsUnprunedInstall() throws {
        let profile = try Self.makeProfile(stateFlags: 4, installEntries: ["wallpaper64.exe"])
        defer { profile.cleanup() }
        #expect(try !SteamLibraryWriter.resetPrunedWallpaperEngineStaging(accountName: "alice", realHome: profile.home.path))
        #expect(Self.exists(profile.steamapps.appendingPathComponent("appmanifest_431960.acf")))
        #expect(Self.exists(profile.steamapps.appendingPathComponent("common/wallpaper_engine/wallpaper64.exe")))
    }

    @Test("A staged delta that cannot be removed keeps the manifest so the reset can run again")
    func keepsManifestWhenStagingRemovalFails() throws {
        let profile = try Self.makeProfile(stateFlags: 1062, installEntries: [])
        defer { profile.cleanup() }
        let locked = profile.steamapps.appendingPathComponent("downloading/431960")
        try Data("x".utf8).write(to: locked.appendingPathComponent("chunk"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        #expect(throws: SteamLibraryWriter.WriteError.self) {
            try SteamLibraryWriter.resetPrunedWallpaperEngineStaging(accountName: "alice", realHome: profile.home.path)
        }
        #expect(Self.exists(profile.steamapps.appendingPathComponent("appmanifest_431960.acf")))
    }

    @Test("An install path that is a link is refused, not read as absent", arguments: ["common", "common/wallpaper_engine"])
    func refusesLinkedInstallPath(_ linked: String) throws {
        let profile = try Self.makeProfile(stateFlags: 1062, installEntries: ["wallpaper64.exe"])
        defer { profile.cleanup() }
        let link = profile.steamapps.appendingPathComponent(linked, isDirectory: true)
        let moved = profile.home.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.moveItem(at: link, to: moved)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: moved)
        #expect(throws: SteamLibraryWriter.WriteError.self) {
            try SteamLibraryWriter.resetPrunedWallpaperEngineStaging(accountName: "alice", realHome: profile.home.path)
        }
        #expect(Self.exists(profile.steamapps.appendingPathComponent("appmanifest_431960.acf")))
        #expect(Self.exists(profile.steamapps.appendingPathComponent("downloading/431960")))
    }
}

@Suite("SteamCMD isolated profiles")
struct SteamCMDProfileTests {
    @Test("A profile redirected into the Steam client is refused")
    func rejectsRedirectedProfile() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let home = try SteamCMDProfile.home(accountName: "alice", realHome: scratch.path)
        try FileManager.default.createDirectory(at: home.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home, withDestinationURL: scratch)
        #expect(throws: SteamCMDProfile.ProfileError.self) {
            let lease = try SteamCMDProfile.acquire(accountName: "alice", realHome: scratch.path)
            close(lease.fd)
        }
    }

    private static func probeFixture() throws -> (home: URL, outside: URL) {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let home = scratch.appendingPathComponent("home", isDirectory: true)
        let outside = scratch.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        return (home, outside)
    }

    private static func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions] as? Int
    }

    @Test("A linked level anywhere on the probe chain is refused and nothing is created through it")
    func linkedProbeLevelIsRefused() throws {
        let id = UUID()
        for linked in ["alice", "alice/SubscriptionProbe", "alice/SubscriptionProbe/\(id.uuidString)",
                       "alice/SubscriptionProbe/\(id.uuidString)/steamapps"] {
            let (home, outside) = try Self.probeFixture()
            defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }
            let link = SteamCMDProfile.root(realHome: home.path).appendingPathComponent("Accounts/\(linked)", isDirectory: true)
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            #expect(throws: SteamCMDProfile.ProfileError.self, Comment(rawValue: linked)) {
                try SteamCMDProfile.prepareSubscriptionProbe(accountName: "alice", id: id, realHome: home.path)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty, Comment(rawValue: linked))
        }
    }

    @Test("A link planted at the probe manifest path is not written through")
    func plantedManifestLinkIsNotFollowed() throws {
        let (home, outside) = try Self.probeFixture()
        defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }
        let id = UUID()
        let steamapps = try SteamCMDProfile.subscriptionProbeDirectory(accountName: "alice", id: id, realHome: home.path)
            .appendingPathComponent("steamapps", isDirectory: true)
        try FileManager.default.createDirectory(at: steamapps, withIntermediateDirectories: true)
        let victim = outside.appendingPathComponent("victim.txt", isDirectory: false)
        try Data("keep".utf8).write(to: victim)
        try FileManager.default.createSymbolicLink(
            at: steamapps.appendingPathComponent("appmanifest_431960.acf", isDirectory: false), withDestinationURL: victim
        )
        #expect(throws: SteamCMDProfile.ProfileError.self) {
            try SteamCMDProfile.prepareSubscriptionProbe(accountName: "alice", id: id, realHome: home.path)
        }
        #expect(try String(contentsOf: victim, encoding: .utf8) == "keep")
    }

    static let subscriptionsVDF = """
    "subscribedfiles"
    {
    \t"appid"\t\t"431960"
    \t"time_last_updated"\t\t"1790817072"
    \t"0"
    \t{
    \t\t"publishedfileid"\t\t"3647999330"
    \t\t"time_subscribed"\t\t"1786170811"
    \t\t"disabled_locally"\t\t"0"
    \t}
    \t"1"
    \t{
    \t\t"publishedfileid"\t\t"../x"
    \t\t"time_subscribed"\t\t"1786170812"
    \t}
    \t"2"
    \t{
    \t\t"time_subscribed"\t\t"1786170813"
    \t\t"publishedfileid"\t\t"3605861317"
    \t}
    \t"3"
    \t{
    \t\t"publishedfileid"\t\t"3647999330"
    \t}
    }
    """

    @Test("A truncated or empty subscriptions file is no answer, not an empty list")
    func truncatedSubscriptionsFileIsNoAnswer() {
        let truncated = String(Self.subscriptionsVDF.dropLast(40))
        #expect(SteamWorkshopManifest.subscribedIDs(fromSubscriptionsVDF: truncated) == nil)
        #expect(SteamWorkshopManifest.subscribedIDs(fromSubscriptionsVDF: "") == nil)
    }
}

@Suite("Profile directory removal never follows a link")
struct SteamProfileDirectoryRemovalTests {
    @Test("A link is unlinked and its target kept; a linked parent is refused; a real tree goes")
    func linksAreUnlinkedNotFollowed() throws {
        let fm = FileManager.default
        let stamp = UUID().uuidString
        let root = fm.temporaryDirectory.appendingPathComponent("profile-removal-\(stamp)", isDirectory: true)
        let outside = fm.temporaryDirectory.appendingPathComponent("profile-removal-outside-\(stamp)", isDirectory: true)
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: outside)
        }
        let accounts = root.appendingPathComponent("Accounts", isDirectory: true)
        try fm.createDirectory(at: accounts, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let keep = outside.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: keep)

        let link = accounts.appendingPathComponent("alice")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        try SteamLibraryWriter.removeDirectory(link, under: root)
        #expect(throws: (any Error).self) { try fm.destinationOfSymbolicLink(atPath: link.path) }
        #expect(fm.fileExists(atPath: keep.path), "removal followed the link into its target")

        try fm.removeItem(at: accounts)
        try fm.createSymbolicLink(at: accounts, withDestinationURL: outside)
        #expect(throws: SteamLibraryWriter.WriteError.self) {
            try SteamLibraryWriter.removeDirectory(accounts.appendingPathComponent("keep.txt"), under: root)
        }
        #expect(fm.fileExists(atPath: keep.path), "removal walked through a linked parent")

        try fm.removeItem(at: accounts)
        let real = accounts.appendingPathComponent("bob", isDirectory: true)
        try fm.createDirectory(at: real.appendingPathComponent("config", isDirectory: true), withIntermediateDirectories: true)
        try Data("s".utf8).write(to: real.appendingPathComponent("config/config.vdf"))
        try SteamLibraryWriter.removeDirectory(real, under: root)
        #expect(!fm.fileExists(atPath: real.path))
        #expect(fm.fileExists(atPath: accounts.path), "the parent went with it")
    }

    /// A name over NAME_MAX (255 bytes) makes `fstatat` fail with ENAMETOOLONG, not ENOENT —
    /// a deterministic non-ENOENT failure reachable without root.
    @Test("An fstatat failure other than ENOENT must not be reported as removed")
    func nonENOENTStatFailureThrows() throws {
        let fm = FileManager.default
        let stamp = UUID().uuidString
        let root = fm.temporaryDirectory.appendingPathComponent("profile-removal-toolong-\(stamp)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let dir = root.appendingPathComponent("Accounts", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tooLong = dir.appendingPathComponent(String(repeating: "x", count: 300))
        #expect(throws: SteamLibraryWriter.WriteError.self) {
            try SteamLibraryWriter.removeDirectory(tooLong, under: root)
        }
    }
}
