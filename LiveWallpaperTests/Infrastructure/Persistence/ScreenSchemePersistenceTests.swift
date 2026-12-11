import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Screen scheme persistence")
@MainActor
struct ScreenSchemePersistenceTests {
    private func sampleConfiguration() -> ScreenConfiguration {
        ScreenConfiguration(
            screenID: 91,
            wallpaper: .video(bookmarkData: Data([0xC0, 0xDE]))
        )
    }

    @Test("Saved schemes survive a fresh manager reading the same directory")
    func schemesRoundTripThroughSettingsManager() async throws {
        let scratch = try TestScratch.defaultsSuite("LiveWallpaperTests.screenSchemesRoundTrip")
        let defaults = scratch.defaults
        defer { scratch.discard() }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("screenSchemes-\(UUID().uuidString)", isDirectory: true)

        let manager = SettingsManager(
            directory: ConfigurationDirectory(root: root),
            defaults: defaults
        )
        let scheme = ScreenScheme(
            name: "Desk setup",
            configuration: sampleConfiguration(),
            overlay: MonitorOverlayConfiguration(enabled: true, level: .front),
            sourceDisplayName: "Studio Display"
        )
        manager.saveScreenSchemes([scheme])
        #expect(manager.loadScreenSchemes().count == 1)

        // The write is queued off the MainActor; draining it is what makes the
        // second manager read a file rather than an empty directory.
        await manager.flushPendingWrites()

        let reloaded = SettingsManager(
            directory: ConfigurationDirectory(root: root),
            defaults: defaults
        )
        let loaded = reloaded.loadScreenSchemes()
        #expect(loaded.count == 1)
        #expect(loaded.first?.id == scheme.id)
        #expect(loaded.first?.name == "Desk setup")
        #expect(loaded.first?.overlay.level == .front)
        #expect(
            FileManager.default.fileExists(
                atPath: root.appendingPathComponent("screen-schemes.json")
                    .path(percentEncoded: false)
            )
        )

        await TestScratch.discard(root, flushing: manager, reloaded)
    }

    @Test("An archive whose backup is also unreadable keeps its bytes through a quit flush and an added scheme")
    func unreadableArchiveKeepsItsBytes() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.UnreadableSchemes")
        defer { scratch.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UnreadableSchemes-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = ConfigurationDirectory(root: root).url(for: .screenSchemes)
        let backup = archive.appendingPathExtension("bak")
        let archiveBytes = Data("[{ not json".utf8)
        let backupBytes = Data("[{ not json either".utf8)
        try archiveBytes.write(to: archive)
        try backupBytes.write(to: backup)
        let manager = SettingsManager(directory: ConfigurationDirectory(root: root), defaults: scratch.defaults)
        let store = SchemeStore(persistence: SettingsManagerSchemePersistence(manager: manager))

        #expect(await manager.flushPendingWrites(), "nothing was edited, yet the flush reported unsaved changes")
        #expect(try Data(contentsOf: archive) == archiveBytes, "the quit flush wrote over the unreadable archive")
        store.add(name: "New", configuration: sampleConfiguration(), overlay: .default)
        await manager.waitForPendingWrites()

        #expect(try Data(contentsOf: archive) == archiveBytes, "the first write pushed the unreadable archive aside")
        #expect(try Data(contentsOf: backup) == backupBytes, "the first write replaced the unreadable backup")
        #expect(manager.persistenceStatus.phases[.schemes]?.error != nil, "the refused write reported no storage error")
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("Resetting settings clears saved schemes and the shared store")
    func resetClearsSchemes() {
        let store = SchemeStore.shared
        store.add(
            name: "Desk setup",
            configuration: sampleConfiguration(),
            overlay: .default,
            sourceDisplayName: "Studio Display"
        )
        #expect(!store.schemes.isEmpty)

        SettingsManager.shared.cleanAllSettings(applyLoginSetting: false)

        #expect(store.schemes.isEmpty)
        #expect(SettingsManager.shared.loadScreenSchemes().isEmpty)
    }
}
