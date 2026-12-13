import Combine
import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("ConfigurationBundle / ConfigurationPorter round-trip")
@MainActor
struct ConfigurationPorterTests {
    @Test("Encodes and decodes a populated bundle losslessly")
    func roundTripsPopulatedBundle() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let bundle = ConfigurationBundle(
            schemaVersion: 1,
            appBundleID: Bundle.main.bundleIdentifier!,
            appVersion: "test-1.0",
            exportedAt: Date(timeIntervalSince1970: 1_750_000_000),
            screenConfigurations: [
                ScreenConfiguration(screenID: 1, wallpaper: .video(bookmarkData: Data([0x01, 0x02])))
            ],
            globalSettings: GlobalSettings(),
            wallpaperBookmarks: []
        )

        let data = try ConfigurationPorter.encode(bundle)
        let destination = directory.appendingPathComponent("export.lwconfig")
        try data.write(to: destination)

        let decoded = try ConfigurationPorter.decode(from: destination)

        #expect(decoded.schemaVersion == bundle.schemaVersion)
        #expect(decoded.appBundleID == bundle.appBundleID)
        #expect(decoded.appVersion == bundle.appVersion)
        #expect(decoded.screenConfigurations?.count == 1)
        #expect(decoded.screenConfigurations?.first?.screenID == 1)
        #expect(decoded.wallpaperBookmarks?.isEmpty == true)
    }

    @Test("Rejects bundles whose schema is newer than this build")
    func rejectsTooNewSchema() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let bundle = ConfigurationBundle(
            schemaVersion: ConfigurationBundle.currentSchemaVersion + 1
        )
        let destination = directory.appendingPathComponent("future.lwconfig")
        try ConfigurationPorter.encode(bundle).write(to: destination)

        do {
            _ = try ConfigurationPorter.decode(from: destination)
            Issue.record("Expected unsupportedSchemaVersion error")
        } catch ConfigurationPorter.ImportError.unsupportedSchemaVersion(let found, let supported) {
            #expect(found == ConfigurationBundle.currentSchemaVersion + 1)
            #expect(supported == ConfigurationBundle.currentSchemaVersion)
        }
    }

    @Test("Rejects bundles for a different app")
    func rejectsWrongBundleID() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let bundle = ConfigurationBundle(appBundleID: "com.example.NotLiveWallpaper")
        let destination = directory.appendingPathComponent("foreign.lwconfig")
        try ConfigurationPorter.encode(bundle).write(to: destination)

        do {
            _ = try ConfigurationPorter.decode(from: destination)
            Issue.record("Expected bundleMismatch error")
        } catch ConfigurationPorter.ImportError.bundleMismatch(_, let found) {
            #expect(found == "com.example.NotLiveWallpaper")
        }
    }

    @Test("Rejects files larger than the import size cap")
    func rejectsOversizedFile() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let destination = directory.appendingPathComponent("huge.lwconfig")
        let chunk = Data(repeating: 0, count: 1024 * 1024)
        let created = FileManager.default.createFile(atPath: destination.path(percentEncoded: false), contents: nil)
        #expect(created)
        let handle = try FileHandle(forWritingTo: destination)
        for _ in 0..<17 {
            try handle.write(contentsOf: chunk)
        }
        try handle.close()

        do {
            _ = try ConfigurationPorter.decode(from: destination)
            Issue.record("Expected fileTooLarge error")
        } catch ConfigurationPorter.ImportError.fileTooLarge(let bytes) {
            #expect(bytes >= 17 * 1024 * 1024)
        }
    }

    // MARK: - Screen schemes

    private func sampleScheme(name: String) -> ScreenScheme {
        // Whole-second timestamps: the porter encodes ISO-8601, which has no sub-second
        // field, so `Date()` would not survive the round-trip.
        let stamp = Date(timeIntervalSince1970: 1_750_000_000)
        return ScreenScheme(
            name: name,
            configuration: ScreenConfiguration(
                screenID: 91,
                wallpaper: .video(bookmarkData: Data([0xC0, 0xDE]))
            ),
            overlay: MonitorOverlayConfiguration(enabled: true, level: .front),
            createdAt: stamp,
            updatedAt: stamp,
            sourceDisplayName: "Studio Display"
        )
    }

    @Test("A backup written before schemes existed still decodes, with no schemes")
    func decodesLegacyBundleWithoutSchemesField() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Hand-built because encoding a nil-schemes bundle would prove nothing — the
        // encoder omits the key either way.
        let legacy: [String: Any] = try [
            "schemaVersion": ConfigurationBundle.currentSchemaVersion,
            "appBundleID": #require(Bundle.main.bundleIdentifier),
            "exportedAt": "2026-01-01T00:00:00Z",
            "wallpaperBookmarks": [],
        ]
        let destination = directory.appendingPathComponent("legacy.lwconfig")
        let encoded = try JSONSerialization.data(withJSONObject: legacy, options: [])
        try encoded.write(to: destination)

        let decoded = try ConfigurationPorter.decode(from: destination)

        #expect(decoded.screenSchemes?.isEmpty ?? true)
        #expect(decoded.wallpaperBookmarks?.isEmpty == true)
    }

    @Test("An export leaves out every section whose file and backup are both unreadable")
    func exportLeavesOutUnreadableSections() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.ExportUnreadable")
        defer { scratch.discard() }
        let root = try makeTempDirectory()
        let directory = ConfigurationDirectory(root: root)
        let files: [ConfigurationDirectory.File] = [.screenConfigurations, .globalSettings, .wallpaperBookmarks, .screenSchemes]
        for file in files {
            try Data("{ not json".utf8).write(to: directory.url(for: file))
            try Data("{ not json either".utf8).write(to: directory.url(for: file).appendingPathExtension("bak"))
        }
        let manager = SettingsManager(directory: directory, defaults: scratch.defaults)

        let bundle = ConfigurationPorter.currentBundle(from: manager)

        #expect(bundle.screenConfigurations == nil, "an import of this export would replace every display with none")
        #expect(bundle.globalSettings == nil, "an import of this export would replace the settings with defaults")
        #expect(bundle.wallpaperBookmarks == nil)
        #expect(bundle.screenSchemes == nil)
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("An export reports the bookmarks section it left out because the archive is unreadable")
    func exportReportsUnreadableBookmarks() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.ExportReportsUnreadable")
        defer { scratch.discard() }
        let root = try makeTempDirectory()
        let directory = ConfigurationDirectory(root: root)
        try Data("{ not json".utf8).write(to: directory.url(for: .wallpaperBookmarks))
        try Data("{ not json either".utf8).write(to: directory.url(for: .wallpaperBookmarks).appendingPathExtension("bak"))
        let manager = SettingsManager(directory: directory, defaults: scratch.defaults)

        let document = try ConfigurationDocument.snapshot(from: manager)

        #expect(document.unreadableSections == [.bookmarks], "the user is not told which sections the export left out")
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("An export leaves out and reports unreadable library and Workshop bookmark archives")
    func exportReportsUnreadableBookmarkStores() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.ExportUnreadableStores")
        defer { scratch.discard() }
        let root = try makeTempDirectory()
        let manager = SettingsManager(directory: ConfigurationDirectory(root: root), defaults: scratch.defaults)
        scratch.defaults.set(Data("{ not json".utf8), forKey: LibraryBookmarkStore.preferencesKey)
        scratch.defaults.set(Data("{ not json".utf8), forKey: WorkshopBookmarkStore.preferencesKey)
        let library = LibraryBookmarkStore(defaults: scratch.defaults)
        let workshop = WorkshopBookmarkStore(defaults: scratch.defaults)

        let bundle = ConfigurationPorter.currentBundle(from: manager, libraryBookmarks: library, workshopBookmarks: workshop)
        let document = try ConfigurationDocument.snapshot(from: manager, libraryBookmarks: library, workshopBookmarks: workshop)

        #expect(bundle.libraryBookmarks == nil, "an empty list would tell a restore this machine marked nothing")
        #expect(bundle.workshopBookmarks == nil)
        #expect(document.unreadableSections == [.libraryBookmarks, .workshopBookmarks], "the user is not told the export left out the bookmarks")
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("An export takes its bookmarks from the stores it is given")
    func exportReadsGivenBookmarkStores() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.ExportGivenStores")
        defer { scratch.discard() }
        let root = try makeTempDirectory()
        let manager = SettingsManager(directory: ConfigurationDirectory(root: root), defaults: scratch.defaults)
        let library = LibraryBookmarkStore(defaults: scratch.defaults)
        library.add("workshop:42")
        let workshop = WorkshopBookmarkStore(defaults: scratch.defaults)
        workshop.add(WorkshopBookmark(id: 42, rawTitle: "Given", previewImageURL: nil, tags: []))

        let bundle = ConfigurationPorter.currentBundle(from: manager, libraryBookmarks: library, workshopBookmarks: workshop)

        #expect(bundle.libraryBookmarks == ["workshop:42"])
        #expect(bundle.workshopBookmarks?.map(\.id) == [42])
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("apply merges backup schemes into the current archive instead of replacing it")
    func applyMergesSchemesIntoArchive() {
        let manager = SettingsManager.shared
        let previous = manager.loadScreenSchemes()
        defer {
            manager.saveScreenSchemes(previous)
            SchemeStore.shared.reload()
        }

        let existing = sampleScheme(name: "Existing")
        manager.saveScreenSchemes([existing])

        let incoming = sampleScheme(name: "FromBackup")
        _ = ConfigurationPorter.apply(ConfigurationBundle(screenSchemes: [incoming]))

        let archive = manager.loadScreenSchemes()
        #expect(archive.count == 2, "Import must merge into the archive, not replace it")
        #expect(archive.contains { $0.id == existing.id })
        #expect(archive.contains { $0.id == incoming.id })
        #expect(SchemeStore.shared.schemes.count == 2, "The observable store must see the import")
    }

    @Test("The import summary leaves out every section an unreadable archive refused to save")
    func applySummaryLeavesOutRefusedSections() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.ImportRefused")
        defer { scratch.discard() }
        let root = try makeTempDirectory()
        let directory = ConfigurationDirectory(root: root)
        let files: [ConfigurationDirectory.File] = [.screenConfigurations, .globalSettings, .wallpaperBookmarks, .screenSchemes]
        for file in files {
            try Data("{ not json".utf8).write(to: directory.url(for: file))
            try Data("{ not json either".utf8).write(to: directory.url(for: file).appendingPathExtension("bak"))
        }
        let manager = SettingsManager(directory: directory, defaults: scratch.defaults)
        let bundle = ConfigurationBundle(
            screenConfigurations: [ScreenConfiguration(screenID: 92, wallpaper: .video(bookmarkData: Data([0x92])))],
            globalSettings: GlobalSettings(),
            wallpaperBookmarks: [WallpaperBookmark(label: "Refused", content: .video(bookmarkData: Data([0x93])))],
            screenSchemes: [sampleScheme(name: "Refused")]
        )

        let summary = ConfigurationPorter.apply(bundle, manager: manager)

        #expect(summary.displayCount == nil, "the summary reports displays the unreadable archive refused")
        #expect(!summary.didRestoreGlobalSettings, "the summary reports settings the unreadable archive refused")
        #expect(summary.bookmarkCount == nil, "the summary reports bookmarks the unreadable archive refused")
        #expect(summary.schemeCount == nil, "the summary reports schemes the unreadable archive refused")
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("An import keeps this machine's paused displays")
    func importKeepsLocalPausedDisplays() {
        let manager = SettingsManager.shared
        let previous = manager.loadGlobalSettings()
        defer { manager.saveGlobalSettings(previous) }
        var local = previous
        local.pausedDisplayKeys = ["A"]
        manager.saveGlobalSettings(local)
        var imported = previous
        imported.pausedDisplayKeys = ["X"]
        imported.pauseOnFullScreen = !previous.pauseOnFullScreen

        ConfigurationPorter.apply(ConfigurationBundle(globalSettings: imported))

        let restored = manager.loadGlobalSettings()
        #expect(restored.pausedDisplayKeys == ["A"], "the backup's paused displays replaced this machine's")
        #expect(restored.pauseOnFullScreen == imported.pauseOnFullScreen, "the other global settings were not restored")
    }

    @Test("A backup from before weather layers brings its displays' weather values in as layers")
    func legacyBackupWeatherBecomesLayers() {
        let manager = SettingsManager.shared
        let previousSettings = manager.loadGlobalSettings()
        let previousConfigurations = manager.loadConfigurations()
        defer {
            manager.saveGlobalSettings(previousSettings)
            manager.replaceAllConfigurations(previousConfigurations)
        }
        var legacy = ScreenConfiguration(screenID: 41, wallpaper: .video(bookmarkData: Data([0x41])))
        legacy.displayFingerprint = "fp-legacy"
        legacy.particleEffect = .fallingLeaves
        legacy.effectConfig.particleDensity = 0.4
        var imported = previousSettings
        imported.weatherOverlays = [:]

        ConfigurationPorter.apply(ConfigurationBundle(screenConfigurations: [legacy], globalSettings: imported))

        let layer = manager.loadWeatherOverlays()["fp-legacy"]
        #expect(layer == WeatherOverlayConfiguration(particleEffect: .fallingLeaves, particleDensity: 0.4))
        let leftOnConfiguration = manager.loadConfigurations().first?.legacyWeatherOverlay
        #expect(leftOnConfiguration == layer, "the import stripped the configuration's copy")
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default
            .temporaryDirectory
            .appendingPathComponent("ConfigurationPorterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

@Suite("ConfigurationPorter: bookmark import merge")
@MainActor
struct ConfigurationPorterBookmarkMergeTests {
    @Test("The import confirmation names every remote website the backup opens")
    func importConfirmationListsEveryRemoteHost() {
        let hosts = (1 ... 7).map { "site\($0).example.com" }
        let line = GeneralSettingsView.remoteWebsitesLine(hosts)
        for host in hosts {
            #expect(line.contains(host), "\(host) is missing from the confirmation")
        }
    }

    @Test("apply counts library marks only after merging them, and not when the unreadable archive refused them")
    func applySummaryLeavesOutRefusedLibraryMarks() throws {
        let source = try RepositoryRoot.source("LiveWallpaper/Infrastructure/Persistence/ConfigurationPorter+SettingsBridge.swift")
        let start = try #require(source.range(of: "manager: SettingsManager = .shared, runsScenes: Bool = ConfigurationPorter.runsScenes\n    ) -> ApplySummary {"))
        let end = try #require(source.range(of: "static func mergingWallpaperBookmarks(", range: start.upperBound ..< source.endIndex))
        let body = source[start.upperBound ..< end.lowerBound]
        let merge = try #require(body.range(of: "bundle.mergeLibraryBookmarks(into: .shared"))
        let summary = try #require(body.range(of: "let summary"))
        #expect(summary.lowerBound > merge.upperBound, "the summary is computed before the merge, so refused marks are counted")
        let tail = body[merge.upperBound...]
        #expect(tail.contains("LibraryBookmarkStore.shared.isArchiveUnreadable"), "the summary counts marks the unreadable archive refused")
        #expect(tail.contains("libraryBookmarks = nil"))
    }

    @Test("Merge dedupes imports against each other and keeps same-source HTML with a different config")
    func mergeSemanticsAcrossImports() throws {
        let site = try HTMLSource.url(#require(URL(string: "https://example.com/wall")))
        var tinted = HTMLConfig.default
        tinted.customCSS = "body { filter: hue-rotate(90deg); }"
        let existing = WallpaperBookmark(label: "Mine", content: .video(bookmarkData: Data([0x01])))
        let fresh = WallpaperBookmark(label: "Fresh", content: .video(bookmarkData: Data([0x02])))
        let freshAgain = WallpaperBookmark(label: "Fresh again", content: .video(bookmarkData: Data([0x02])))
        let freshSameID = WallpaperBookmark(label: "Fresh id", content: .video(bookmarkData: Data([0x03])), id: fresh.id)
        let plain = WallpaperBookmark(label: "Plain", content: .html(source: site, config: .default))
        let styled = WallpaperBookmark(label: "Styled", content: .html(source: site, config: tinted))

        let merged = ConfigurationPorter.mergingWallpaperBookmarks(
            existing: [existing],
            imported: [fresh, freshAgain, freshSameID, plain, styled]
        ).bookmarks

        #expect(merged.map(\.label) == ["Mine", "Fresh", "Plain", "Styled"])
    }

    @Test("A backup mark on an entry folded into an existing one lands on the kept entry")
    func libraryBookmarkFollowsDedupedEntry() {
        let manager = SettingsManager.shared
        let store = LibraryBookmarkStore.shared
        let previous = manager.loadWallpaperBookmarks()
        let content = WallpaperContent.video(bookmarkData: Data([0xC0]))
        let kept = WallpaperBookmark(label: "Mine", content: content)
        let backupCopy = WallpaperBookmark(label: "Backup copy", content: content)
        defer {
            manager.saveWallpaperBookmarks(previous)
            BookmarkStore.shared.reload()
            store.remove("bookmark:\(kept.id)")
            store.remove("bookmark:\(backupCopy.id)")
        }
        manager.saveWallpaperBookmarks([kept])

        ConfigurationPorter.apply(ConfigurationBundle(wallpaperBookmarks: [backupCopy], libraryBookmarks: ["bookmark:\(backupCopy.id)"]))

        #expect(store.contains("bookmark:\(kept.id)"), "the restored mark points at the dropped duplicate, not the kept entry")
        #expect(!store.contains("bookmark:\(backupCopy.id)"))
    }

    @Test("The import summary lists remote hosts carried by schemes, playlists, schedules, fallbacks, saved sources, and bookmarks")
    func importSummaryListsRemoteHostsOfEveryField() throws {
        let video = WallpaperContent.video(bookmarkData: Data([0xE0]))
        func display(_ edit: (inout ScreenConfiguration) -> Void) -> ScreenConfiguration {
            var configuration = ScreenConfiguration(screenID: 1, wallpaper: video)
            edit(&configuration)
            return configuration
        }
        let entry = try WallpaperQueueEntry(title: "Remote", content: Self.remote("https://field.example/"))
        let carriers: [(String, ConfigurationBundle)] = [
            ("scheme", ConfigurationBundle(screenSchemes: [
                ScreenScheme(name: "Scheme", configuration: display { $0.activeWallpaper = entry.content }, overlay: .default),
            ])),
            ("playlist", ConfigurationBundle(screenConfigurations: [display { $0.wallpaperQueue = [entry] }])),
            ("schedule slot", ConfigurationBundle(screenConfigurations: [
                display { $0.scheduleSlots = [ScheduleSlot(startHour: 8, endHour: 9, label: "Morning", wallpaper: entry)] },
            ])),
            ("schedule fallback", ConfigurationBundle(screenConfigurations: [display { $0.scheduleFallback = entry }])),
            ("saved web source", ConfigurationBundle(screenConfigurations: [display { $0.savedHTMLSource = entry.content.htmlSource }])),
            ("bookmark", ConfigurationBundle(wallpaperBookmarks: [WallpaperBookmark(label: "Remote", content: entry.content)])),
        ]

        for (field, bundle) in carriers {
            #expect(ConfigurationPorter.importSummary(for: bundle).remoteURLHosts == ["field.example"], "the \(field) remote host is missing")
        }
    }

    private static func remote(_ address: String) throws -> WallpaperContent {
        try .html(source: .url(#require(URL(string: address))), config: .default)
    }
}

#if !LITE_BUILD
@MainActor
extension ConfigurationPorterTests {
    @Test("Restoring a backup from before library bookmarks marks the installed rows its saved entries fold into")
    func legacyBackupMarksFoldedWorkshopRows() {
        let manager = SettingsManager.shared
        let store = LibraryBookmarkStore.shared
        let previousBookmarks = manager.loadWallpaperBookmarks()
        let previousGlobal = manager.loadGlobalSettings()
        let hadMark = store.contains("workshop:123")
        defer {
            manager.saveGlobalSettings(previousGlobal)
            manager.saveWallpaperBookmarks(previousBookmarks)
            BookmarkStore.shared.reload()
            if !hadMark {
                store.remove("workshop:123")
            }
        }
        store.remove("workshop:123")
        let origin = WPEOrigin(
            workshopID: "123", title: "Installed 123", originalType: .scene,
            sourceFolderBookmark: Data(), cacheRelativePath: nil, previewFileName: nil
        )
        var folded = WallpaperBookmark(
            label: "Folded",
            content: .scene(SceneDescriptor(workshopID: "123", cacheRelativePath: "scene-\(UUID())", entryFile: "scene.json", capabilityTier: .imageOnly))
        )
        folded.wpeOrigin = origin
        var global = previousGlobal
        global.recentWPEImports = [WPEHistoryEntry(origin: origin, importedAt: Date(timeIntervalSince1970: 1_750_000_000))]

        ConfigurationPorter.apply(ConfigurationBundle(globalSettings: global, wallpaperBookmarks: [folded]))

        #expect(store.contains("workshop:123"), "the saved entry folded into the installed row lost its bookmark")
    }
}
#endif
