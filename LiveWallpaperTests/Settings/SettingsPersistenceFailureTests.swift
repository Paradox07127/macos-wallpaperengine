import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Latest settings snapshots survive write failures", .serialized)
@MainActor
struct SettingsPersistenceFailureTests {
    @Test("All four domains retain failed edits through upper-store reload, then retry durably")
    func failureKeepsLatestAcrossOwners() async throws {
        let defaults = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.SM01")
        defer { defaults.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SM01-\(UUID())")
        let directory = ConfigurationDirectory(root: root)
        let files = PromotionFailureFileManager()
        let manager = SettingsManager(directory: directory, defaults: defaults.defaults, fileManager: files)
        let configurations = WallpaperConfigurationStore(
            persistence: SettingsManagerScreenConfigurationPersistence(manager: manager)
        )
        let bookmarks = BookmarkStore(persistence: SettingsManagerBookmarkPersistence(manager: manager))
        let schemes = SchemeStore(persistence: SettingsManagerSchemePersistence(manager: manager))
        var config = ScreenConfiguration(screenID: 91, wallpaper: .video(bookmarkData: Data([1])))
        configurations.save(config)
        let bookmark = try #require(bookmarks.add(label: "Before", content: .video(bookmarkData: Data([2]))))
        let scheme = schemes.add(name: "Before", configuration: config,
                                 overlay: MonitorOverlayConfiguration(enabled: true, level: .front))
        var global = manager.loadGlobalSettings()
        global.globalPauseOnBattery = false
        manager.saveGlobalSettings(global)
        #expect(await manager.flushPendingWrites())

        let diskConfigBefore = AtomicFileStore<[ScreenConfiguration]>(fileURL: directory.url(for: .screenConfigurations)).read()
        let diskBookmarksBefore = AtomicFileStore<[WallpaperBookmark]>(fileURL: directory.url(for: .wallpaperBookmarks)).read()
        let diskSchemesBefore = AtomicFileStore<[ScreenScheme]>(fileURL: directory.url(for: .screenSchemes)).read()
        files.failPromotions(to: [directory.url(for: .screenConfigurations), directory.url(for: .globalSettings),
                                  directory.url(for: .wallpaperBookmarks), directory.url(for: .screenSchemes)])
        config.playbackSpeed = 1.25
        configurations.save(config)
        bookmarks.rename(bookmark.id, to: "After")
        schemes.rename(scheme.id, to: "After")
        global.globalPauseOnBattery = true
        manager.saveGlobalSettings(global)
        let expectedBookmarks = bookmarks.bookmarks
        let expectedSchemes = schemes.schemes
        await manager.waitForPendingWrites() // Waits for actual completion, never a timer.

        #expect(manager.persistenceStatus.hasFailure)
        #expect(manager.persistenceStatus.hasUnsavedChanges)
        #expect(!manager.persistenceStatus.isSaving)
        for domain in SettingsPersistenceDomain.allCases {
            guard case .some(.failed) = manager.persistenceStatus.phases[domain] else {
                Issue.record("Missing failure status for \(domain)")
                continue
            }
        }
        for name in ["screen-configurations.json", "global-settings.json", "wallpaper-bookmarks.json", "screen-schemes.json"] {
            #expect(files.refusedPromotions(to: name) > 0, "Fault injector never reached \(name)")
        }
        #expect(configurations.get(for: 91) == config)
        #expect(configurations.loadAll() == [config]) // Previously repopulated its cache from old disk.
        let beforeRefresh = configurations.revision(for: 91)
        config = config.withUpdatedActiveBookmark(Data([4]))
        manager.saveConfiguration(config) // Out-of-band refresh must also retain failed latest memory.
        await manager.waitForPendingWrites()
        #expect(configurations.get(for: 91) == config)
        #expect(configurations.revision(for: 91) == beforeRefresh + 1)
        #expect(configurations.loadAll() == [config])
        bookmarks.reload()
        schemes.reload()
        #expect(bookmarks.bookmarks == expectedBookmarks)
        #expect(schemes.schemes == expectedSchemes)
        #expect(manager.loadGlobalSettings().globalPauseOnBattery)
        // The old disk copy survives; retaining desired memory does not pretend the disk write succeeded.
        expectDiskUnchanged(directory: directory, diskConfigBefore: diskConfigBefore,
                            diskBookmarksBefore: diskBookmarksBefore, diskSchemesBefore: diskSchemesBefore)
        #expect(await !(manager.flushPendingWrites())) // Persistent fault must not yield a successful flush.

        files.allowPromotions()
        #expect(await manager.flushPendingWrites()) // No additional edit is needed to recover.
        #expect(!manager.persistenceStatus.hasFailure)
        #expect(!manager.persistenceStatus.hasUnsavedChanges)
        let restarted = SettingsManager(directory: directory, defaults: defaults.defaults)
        #expect(restarted.loadConfigurations() == [config])
        #expect(restarted.loadWallpaperBookmarks() == expectedBookmarks)
        #expect(restarted.loadScreenSchemes() == expectedSchemes)
        #expect(restarted.loadGlobalSettings().globalPauseOnBattery)
        await TestScratch.discard(root, flushing: manager, restarted)
    }

    private func expectDiskUnchanged(
        directory: ConfigurationDirectory, diskConfigBefore: [ScreenConfiguration]?,
        diskBookmarksBefore: [WallpaperBookmark]?, diskSchemesBefore: [ScreenScheme]?
    ) {
        #expect(AtomicFileStore<[ScreenConfiguration]>(fileURL: directory.url(for: .screenConfigurations)).read() == diskConfigBefore)
        #expect(AtomicFileStore<[WallpaperBookmark]>(fileURL: directory.url(for: .wallpaperBookmarks)).read() == diskBookmarksBefore)
        #expect(AtomicFileStore<[ScreenScheme]>(fileURL: directory.url(for: .screenSchemes)).read() == diskSchemesBefore)
        #expect(AtomicFileStore<GlobalSettings>(fileURL: directory.url(for: .globalSettings)).read()?.globalPauseOnBattery == false)
    }

    @Test("Termination reports a failed final disk promotion instead of a successful save")
    func terminationPreservesFlushFailure() async throws {
        let defaults = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.ExitFlush")
        defer { defaults.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ExitFlush-\(UUID())")
        let directory = ConfigurationDirectory(root: root)
        let files = PromotionFailureFileManager()
        let manager = SettingsManager(directory: directory, defaults: defaults.defaults, fileManager: files)
        var settings = manager.loadGlobalSettings()
        settings.globalPauseOnBattery = false
        manager.saveGlobalSettings(settings)
        #expect(await manager.flushPendingWrites())
        files.failPromotions(to: [directory.url(for: .globalSettings)])
        settings.globalPauseOnBattery = true
        manager.saveGlobalSettings(settings)

        let saved = await AppTerminationCoordinator.run(
            stopMonitorProducers: {},
            flushSettings: { await manager.flushPendingWrites() }
        )
        #expect(!saved)
        #expect(files.refusedPromotions(to: "global-settings.json") > 0)
        #expect(manager.persistenceStatus.hasFailure)
        #expect(AtomicFileStore<GlobalSettings>(fileURL: directory.url(for: .globalSettings)).read()?.globalPauseOnBattery == false)
        files.allowPromotions()
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("A failing global domain does not make a successful screen snapshot dirty; newer edits win on retry")
    func independentDomainsAndNewestRetry() async throws {
        let defaults = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.SM01")
        defer { defaults.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SM01-\(UUID())")
        let directory = ConfigurationDirectory(root: root)
        let files = PromotionFailureFileManager()
        let manager = SettingsManager(directory: directory, defaults: defaults.defaults, fileManager: files)
        var global = manager.loadGlobalSettings()
        global.globalPauseOnBattery = false
        manager.saveGlobalSettings(global)
        #expect(await manager.flushPendingWrites())
        files.failPromotions(to: [directory.url(for: .globalSettings)])
        global.globalPauseOnBattery = true
        manager.saveGlobalSettings(global)
        let config = ScreenConfiguration(screenID: 92, wallpaper: .video(bookmarkData: Data([3])))
        manager.saveConfiguration(config)
        await manager.waitForPendingWrites()
        #expect(manager.persistenceStatus.phases[.configurations] == .saved)
        #expect(manager.persistenceStatus.phases[.globalSettings]?.error != nil)

        files.allowPromotions()
        global.globalPauseOnBattery = false
        manager.saveGlobalSettings(global)
        // Failure remains visible while the user-triggered replacement is still in flight.
        #expect(manager.persistenceStatus.hasFailure)
        #expect(manager.persistenceStatus.isSaving)
        global.globalPauseOnBattery = true
        manager.saveGlobalSettings(global)
        await manager.waitForPendingWrites()
        #expect(!manager.persistenceStatus.hasFailure)
        #expect(manager.loadGlobalSettings().globalPauseOnBattery)
        #expect(AtomicFileStore<GlobalSettings>(fileURL: directory.url(for: .globalSettings)).read()?.globalPauseOnBattery == true)
        #expect(AtomicFileStore<[ScreenConfiguration]>(fileURL: directory.url(for: .screenConfigurations)).read() == [config])
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("Failed generations fence older writes; same-generation retry works; reset fences resurrection")
    func actorGenerationFenceSurvivesFailureAndReset() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SM01-actor-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = ConfigurationDirectory(root: root)
        let files = PromotionFailureFileManager()
        let configs = AtomicFileStore<[ScreenConfiguration]>(fileURL: directory.url(for: .screenConfigurations), fileManager: files)
        let actor = WallpaperPersistenceActor(
            store: configs,
            globalSettingsStore: AtomicFileStore(fileURL: directory.url(for: .globalSettings)),
            bookmarksStore: AtomicFileStore(fileURL: directory.url(for: .wallpaperBookmarks)),
            schemesStore: AtomicFileStore(fileURL: directory.url(for: .screenSchemes))
        )
        let old = ScreenConfiguration(screenID: 93, wallpaper: .video(bookmarkData: Data([4])))
        var newest = old
        newest.playbackSpeed = 1.5
        try await actor.write([old], generation: 1)
        files.failPromotions(to: [directory.url(for: .screenConfigurations)])
        do {
            try await actor.write([newest], generation: 2)
            Issue.record("Injected write unexpectedly succeeded")
        } catch {
            #expect(files.refusedPromotions(to: "screen-configurations.json") == 1)
        }
        // Deterministically submit an older value AFTER generation 2 has failed.
        try await actor.write([], generation: 1)
        #expect(files.refusedPromotions(to: "screen-configurations.json") == 1, "Stale write reached disk")
        #expect(configs.read() == [old])
        files.allowPromotions()
        try await actor.write([newest], generation: 2)
        #expect(configs.read() == [newest])
        try await actor.delete(generation: 3)
        try await actor.write([old], generation: 2)
        #expect(configs.read() == nil)
        // Intentionally do not call cleanAllSettings: it also reaches shared cover/bookmark owners.
    }

    @Test("A reset whose file deletes fail stays visibly unsaved until a retry writes the defaults")
    func failedResetDeleteIsVisibleAndRetryable() async throws {
        let defaults = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.ResetDelete")
        defer { defaults.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ResetDelete-\(UUID())")
        let directory = ConfigurationDirectory(root: root)
        let files = PromotionFailureFileManager()
        let manager = SettingsManager(directory: directory, defaults: defaults.defaults, fileManager: files)
        let config = ScreenConfiguration(screenID: 94, wallpaper: .video(bookmarkData: Data([5])))
        manager.saveConfiguration(config)
        _ = BookmarkStore(persistence: SettingsManagerBookmarkPersistence(manager: manager))
            .add(label: "Before", content: .video(bookmarkData: Data([6])))
        _ = SchemeStore(persistence: SettingsManagerSchemePersistence(manager: manager))
            .add(name: "Before", configuration: config, overlay: MonitorOverlayConfiguration(enabled: true, level: .front))
        var global = manager.loadGlobalSettings()
        global.globalPauseOnBattery = !GlobalSettings().globalPauseOnBattery
        manager.saveGlobalSettings(global)
        manager.saveLastUsedDirectory(root)
        #expect(await manager.flushPendingWrites())

        let names = ["screen-configurations.json", "global-settings.json", "wallpaper-bookmarks.json", "screen-schemes.json"]
        files.failRemovals(of: [directory.url(for: .screenConfigurations), directory.url(for: .globalSettings),
                                directory.url(for: .wallpaperBookmarks), directory.url(for: .screenSchemes)])
        manager.cleanAllSettings(applyLoginSetting: false)
        await manager.waitForPendingWrites()

        for domain in SettingsPersistenceDomain.allCases {
            guard case .some(.failed) = manager.persistenceStatus.phases[domain] else {
                Issue.record("Reset of \(domain) failed on disk but status is \(String(describing: manager.persistenceStatus.phases[domain]))")
                continue
            }
        }
        #expect(manager.persistenceStatus.hasUnsavedChanges)
        #expect(manager.getLastUsedDirectory() == nil, "the reset kept the last folder the file picker opened")
        for name in names {
            #expect(files.refusedRemovals(of: name) > 0, "Fault injector never reached \(name)")
        }

        #expect(await manager.flushPendingWrites()) // Retrying writes the reset defaults over the stale files.
        #expect(!manager.persistenceStatus.hasFailure)
        #expect(!manager.persistenceStatus.hasUnsavedChanges)
        files.allowRemovals()
        let restarted = SettingsManager(directory: directory, defaults: defaults.defaults)
        #expect(restarted.loadConfigurations().isEmpty)
        #expect(restarted.loadWallpaperBookmarks().isEmpty)
        #expect(restarted.loadScreenSchemes().isEmpty)
        #expect(restarted.loadGlobalSettings().globalPauseOnBattery == GlobalSettings().globalPauseOnBattery)
        await TestScratch.discard(root, flushing: manager, restarted)
    }

    @Test("Resetting all settings clears every app preference but keeps the crash count and Steam binding")
    func resetClearsAppPreferencesButKeepsData() async throws {
        let suite = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.ResetAll")
        defer { suite.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ResetAll-\(UUID())")
        let manager = SettingsManager(directory: ConfigurationDirectory(root: root), defaults: suite.defaults)
        suite.defaults.set("FF0000", forKey: MonitorPanelAppearance.tintKey)
        suite.defaults.set(true, forKey: "Music.LyricsExpanded")
        suite.defaults.set(2, forKey: StartupCrashGuard.unfinishedLaunchCount)
        suite.defaults.set("steam-user", forKey: "loomscreen.workshop.doctor.username")
        let originalPicture = URL(fileURLWithPath: "/tmp/original.png")
        suite.defaults.set(originalPicture, forKey: "desktopPictureOriginal.reset-display")
        suite.defaults.set(Data([1]), forKey: "desktopPictureOriginal.reset-display.options")
        suite.defaults.set(["reset-display"], forKey: DisplaySettingsCoordinator.disabledDisplaysDefaultsKey)
        suite.defaults.set(false, forKey: ScreenManager.globallyEnabledDefaultsKey)

        manager.cleanAllSettings(applyLoginSetting: false)

        #expect(suite.defaults.object(forKey: MonitorPanelAppearance.tintKey) == nil, "the widget tint survived the reset")
        #expect(suite.defaults.object(forKey: "Music.LyricsExpanded") == nil, "a panel disclosure survived the reset")
        #expect(suite.defaults.integer(forKey: StartupCrashGuard.unfinishedLaunchCount) == 2, "the reset dropped the crash count")
        #expect(suite.defaults.string(forKey: "loomscreen.workshop.doctor.username") == "steam-user",
                "the reset dropped the Steam account binding")
        #expect(suite.defaults.url(forKey: "desktopPictureOriginal.reset-display") == originalPicture,
                "the reset dropped the user's own desktop picture")
        #expect(suite.defaults.data(forKey: "desktopPictureOriginal.reset-display.options") == Data([1]),
                "the reset dropped the user's desktop picture options")
        #expect(suite.defaults.stringArray(forKey: DisplaySettingsCoordinator.disabledDisplaysDefaultsKey) == ["reset-display"],
                "the reset dropped the displays the app was turned off on")
        #expect(suite.defaults.object(forKey: ScreenManager.globallyEnabledDefaultsKey) as? Bool == false,
                "the reset dropped the wallpapers-off switch while the running app still has it off")
        await TestScratch.discard(root, flushing: manager)
    }

    private func corrupt(_ file: ConfigurationDirectory.File, in directory: ConfigurationDirectory) throws -> Data {
        let archive = directory.url(for: file)
        try FileManager.default.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data("[{ not json \(file)".utf8)
        try bytes.write(to: archive)
        try Data("[{ not json either".utf8).write(to: archive.appendingPathExtension("bak"))
        return bytes
    }

    @Test("Unreadable display and settings archives keep their bytes through a quit flush and later edits")
    func unreadableConfigurationsAndSettingsKeepTheirBytes() async throws {
        let defaults = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.UnreadableSettings")
        defer { defaults.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UnreadableSettings-\(UUID())")
        let directory = ConfigurationDirectory(root: root)
        let configBytes = try corrupt(.screenConfigurations, in: directory)
        let globalBytes = try corrupt(.globalSettings, in: directory)
        let manager = SettingsManager(directory: directory, defaults: defaults.defaults)

        #expect(await manager.flushPendingWrites(), "nothing was edited, yet the flush reported unsaved changes")
        #expect(try Data(contentsOf: directory.url(for: .screenConfigurations)) == configBytes, "the quit flush wrote an empty display list over the unreadable archive")
        #expect(try Data(contentsOf: directory.url(for: .globalSettings)) == globalBytes, "the quit flush wrote default settings over the unreadable archive")

        manager.saveConfiguration(ScreenConfiguration(screenID: 95, wallpaper: .video(bookmarkData: Data([7]))))
        var global = manager.loadGlobalSettings()
        global.globalPauseOnBattery.toggle()
        manager.saveGlobalSettings(global)
        await manager.waitForPendingWrites()

        #expect(try Data(contentsOf: directory.url(for: .screenConfigurations)) == configBytes, "a display edit replaced the unreadable archive")
        #expect(try Data(contentsOf: directory.url(for: .globalSettings)) == globalBytes, "a settings edit replaced the unreadable archive")
        #expect(manager.persistenceStatus.phases[.configurations]?.error != nil, "the refused display write reported no storage error")
        #expect(manager.persistenceStatus.phases[.globalSettings]?.error != nil, "the refused settings write reported no storage error")
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("A bookmark or scheme save refused by an unreadable archive leaves the archive and the cache as they were")
    func refusedSavesLeaveArchiveAndCache() async throws {
        let defaults = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.RefusedSaves")
        defer { defaults.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RefusedSaves-\(UUID())")
        let directory = ConfigurationDirectory(root: root)
        let bookmarkBytes = try corrupt(.wallpaperBookmarks, in: directory)
        let schemeBytes = try corrupt(.screenSchemes, in: directory)
        let manager = SettingsManager(directory: directory, defaults: defaults.defaults)
        let config = ScreenConfiguration(screenID: 96, wallpaper: .video(bookmarkData: Data([8])))

        manager.saveWallpaperBookmarks([WallpaperBookmark(label: "Refused", content: .video(bookmarkData: Data([9])))])
        manager.saveScreenSchemes([ScreenScheme(name: "Refused", configuration: config, overlay: MonitorOverlayConfiguration(enabled: true, level: .front))])
        await manager.waitForPendingWrites()

        #expect(try Data(contentsOf: directory.url(for: .wallpaperBookmarks)) == bookmarkBytes, "a save before the first load replaced the unreadable archive")
        #expect(try Data(contentsOf: directory.url(for: .screenSchemes)) == schemeBytes, "a save before the first load replaced the unreadable archive")
        #expect(manager.loadWallpaperBookmarks().isEmpty, "the refused bookmarks read back as saved")
        #expect(manager.loadScreenSchemes().isEmpty, "the refused schemes read back as saved")
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("Retrying after an unreadable archive becomes readable again clears the error and exports the section")
    func retryAfterArchiveRecoversClearsTheError() async throws {
        let defaults = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.RecoveredArchive")
        defer { defaults.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecoveredArchive-\(UUID())")
        let directory = ConfigurationDirectory(root: root)
        _ = try corrupt(.wallpaperBookmarks, in: directory)
        let manager = SettingsManager(directory: directory, defaults: defaults.defaults)
        let bookmarks = BookmarkStore(persistence: SettingsManagerBookmarkPersistence(manager: manager))
        bookmarks.add(label: "Refused", content: .video(bookmarkData: Data([10])))
        await manager.waitForPendingWrites()
        #expect(manager.persistenceStatus.hasFailure)

        let recovered = [WallpaperBookmark(label: "Recovered", content: .video(bookmarkData: Data([11])))]
        try AtomicFileStore<[WallpaperBookmark]>(fileURL: directory.url(for: .wallpaperBookmarks)).write(recovered)

        #expect(await manager.flushPendingWrites(), "the retry still failed after the archive became readable")
        #expect(!manager.persistenceStatus.hasFailure)
        #expect(manager.loadWallpaperBookmarks() == recovered)
        #expect(ConfigurationPorter.currentBundle(from: manager).wallpaperBookmarks == recovered, "the export still leaves out the recovered section")
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("Retry Save is offered unless every failed section is an unreadable display or settings archive")
    func retrySaveOfferedOnlyWhenItCanWrite() {
        let unreadable: Set<SettingsPersistenceDomain> = [.configurations, .globalSettings, .bookmarks]

        #expect(!EditDeskRoot.offersRetrySave(failed: [.configurations, .globalSettings], isArchiveUnreadable: unreadable.contains), "the banner offers a retry that skips every failed section")
        #expect(!EditDeskRoot.offersRetrySave(failed: [.globalSettings], isArchiveUnreadable: unreadable.contains), "the banner offers a retry that skips every failed section")
        #expect(EditDeskRoot.offersRetrySave(failed: [.configurations, .schemes], isArchiveUnreadable: unreadable.contains), "a retryable section lost its retry")
        #expect(EditDeskRoot.offersRetrySave(failed: [.bookmarks], isArchiveUnreadable: unreadable.contains), "a retry that re-reads the bookmarks archive was hidden")
        #expect(EditDeskRoot.offersRetrySave(failed: [.configurations], isArchiveUnreadable: { _ in false }), "a readable display archive lost its retry")
    }
}

/// Only fails the actual tmp → primary promotion, allowing backup rotation and rollback.
/// Every mutation of the injector is protected: FileManager is called on the persistence actor.
private final class PromotionFailureFileManager: FileManager, @unchecked Sendable {
    private let gate = NSLock()
    private var blocked: Set<String> = []
    private var receipts: [String: Int] = [:]
    private var undeletable: Set<String> = []
    private var removalReceipts: [String: Int] = [:]

    func failRemovals(of urls: [URL]) {
        gate.lock()
        undeletable = Set(urls.map(\.standardizedFileURL.path))
        removalReceipts = [:]
        gate.unlock()
    }

    func allowRemovals() {
        gate.lock()
        undeletable = []
        gate.unlock()
    }

    func refusedRemovals(of name: String) -> Int {
        gate.lock()
        defer { gate.unlock() }
        return removalReceipts[name, default: 0]
    }

    override func removeItem(at url: URL) throws {
        gate.lock()
        let shouldFail = undeletable.contains(url.standardizedFileURL.path)
        if shouldFail {
            removalReceipts[url.lastPathComponent, default: 0] += 1
        }
        gate.unlock()
        if shouldFail {
            throw CocoaError(.fileWriteNoPermission)
        }
        try super.removeItem(at: url)
    }

    func failPromotions(to urls: [URL]) {
        gate.lock()
        blocked = Set(urls.map(\.standardizedFileURL.path))
        receipts = [:]
        gate.unlock()
    }

    func allowPromotions() {
        gate.lock()
        blocked = []
        gate.unlock()
    }

    func refusedPromotions(to name: String) -> Int {
        gate.lock()
        defer { gate.unlock() }
        return receipts[name, default: 0]
    }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        gate.lock()
        let shouldFail = srcURL.pathExtension == "tmp" && blocked.contains(dstURL.standardizedFileURL.path)
        if shouldFail {
            receipts[dstURL.lastPathComponent, default: 0] += 1
        }
        gate.unlock()
        if shouldFail {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }
}
