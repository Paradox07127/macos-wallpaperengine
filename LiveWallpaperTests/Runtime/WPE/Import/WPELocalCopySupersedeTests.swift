#if !LITE_BUILD
import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("A local copy shadowed by its Steam item", .serialized) @MainActor
struct WPELocalCopySupersedeTests {
    private static let controlScreenID: CGDirectDisplayID = 0xEDA0_5E02

    @Test("Superseding moves every reference to the Steam item and drops only the local copy's history entry")
    func supersedeRepointsReferences() async throws {
        let fixture = try SupersedeFixture()
        defer { fixture.discard() }
        try await withHeadlessManager(fixture) { manager, screen in
            let localEntry = WallpaperQueueEntry(title: "Lunar Tear", content: fixture.localContent, origin: fixture.local.origin)
            var configuration = fixture.configuration(on: screen)
            configuration.wallpaperQueue = [localEntry]
            configuration.scheduleSlots = [ScheduleSlot(startHour: 0, endHour: 12, label: "Morning", wallpaper: localEntry)]
            manager.saveConfiguration(configuration)
            var control = ScreenConfiguration(screenID: Self.controlScreenID, videoBookmarkData: fixture.steamVideoBookmark)
            control.wpeOrigin = fixture.steam.origin
            manager.saveConfiguration(control)
            let controlRevision = manager.configurationStore.revision(for: Self.controlScreenID)
            let bookmark = BookmarkStore.shared.add(label: "Saved", content: fixture.localContent, wpeOrigin: fixture.local.origin)
            defer { BookmarkStore.shared.remove(bookmark.id) }

            let superseded = manager.supersedeLocalCopiesWithSteam()
            #expect(superseded == 1)

            let settings = SettingsManager.shared.loadGlobalSettings()
            #expect(settings.recentWPEImports.map(\.origin) == [fixture.steam.origin])
            #expect(settings.recentWPEImports.first?.lastUsedAt == fixture.local.lastUsedAt)
            #expect(settings.deletedWorkshopIDs.isEmpty)

            let stored = manager.configurationStore.get(for: screen.id)
            let after = try #require(stored)
            #expect(after.wpeOrigin == fixture.steam.origin)
            #expect(fixture.isSteamVideo(after.activeWallpaper))
            #expect(fixture.isSteamVideo(after.savedVideoBookmarkData.map { .video(bookmarkData: $0) }))
            #expect(after.wallpaperQueue?.map(\.id) == [localEntry.id])
            #expect(after.wallpaperQueue?.first?.origin == fixture.steam.origin)
            #expect(fixture.isSteamVideo(after.wallpaperQueue?.first?.content))
            #expect(after.scheduleSlots?.first?.wallpaper?.origin == fixture.steam.origin)
            #expect(fixture.isSteamVideo(after.scheduleSlots?.first?.wallpaper?.content))

            let savedBookmark = try #require(BookmarkStore.shared.bookmarks.first { $0.id == bookmark.id })
            #expect(savedBookmark.wpeOrigin == fixture.steam.origin)
            #expect(fixture.isSteamVideo(savedBookmark.content))

            // Control: a display already on the Steam item is not rewritten.
            let controlRevisionAfter = manager.configurationStore.revision(for: Self.controlScreenID)
            let controlWallpaperAfter = manager.configurationStore.get(for: Self.controlScreenID)?.activeWallpaper
            #expect(controlRevisionAfter == controlRevision)
            #expect(controlWallpaperAfter == control.activeWallpaper)
        }
    }

    @Test("A display in a scene span keeps its span group when its content moves to the Steam item")
    func spanGroupSurvives() async throws {
        let fixture = try SupersedeFixture()
        defer { fixture.discard() }
        try await withHeadlessManager(fixture) { manager, screen in
            let spanGroup = UUID()
            var configuration = fixture.configuration(on: screen)
            configuration.sceneSpanGroupID = spanGroup
            manager.saveConfiguration(configuration)

            let superseded = manager.supersedeLocalCopiesWithSteam()
            #expect(superseded == 1)

            let stored = manager.configurationStore.get(for: screen.id)
            let after = try #require(stored)
            #expect(after.wpeOrigin == fixture.steam.origin)
            #expect(after.sceneSpanGroupID == spanGroup)
        }
    }

    @Test("An HTML page keeps its settings when its content moves to the Steam item")
    func htmlSettingsSurvive() async throws {
        let fixture = try SupersedeFixture(type: .web)
        defer { fixture.discard() }
        try await withHeadlessManager(fixture) { manager, screen in
            let edited = HTMLConfig(
                allowJavaScript: false, allowMouseInteraction: true, customCSS: "body { opacity: 0.5 }",
                muteAudio: true, audioVolume: 0.25, refreshIntervalSeconds: 60, transformScale: 1.5,
                cspEnforcementEnabled: true,
                wallpaperEngineProjectProperties: ["schemecolor": .string("0 0 1")]
            )
            let localContent = WallpaperContent.html(source: fixture.localHTMLSource, config: edited)
            let localEntry = WallpaperQueueEntry(title: "Lunar Tear", content: localContent, origin: fixture.local.origin)
            var configuration = fixture.configuration(on: screen, content: localContent)
            configuration.wallpaperQueue = [localEntry]
            manager.saveConfiguration(configuration)
            let bookmark = BookmarkStore.shared.add(label: "Saved", content: localContent, wpeOrigin: fixture.local.origin)
            defer { BookmarkStore.shared.remove(bookmark.id) }

            let superseded = manager.supersedeLocalCopiesWithSteam()
            #expect(superseded == 1)

            let stored = manager.configurationStore.get(for: screen.id)
            let after = try #require(stored)
            let savedBookmark = try #require(BookmarkStore.shared.bookmarks.first { $0.id == bookmark.id })
            for content in [after.activeWallpaper, after.wallpaperQueue?.first?.content, savedBookmark.content] {
                let (source, config) = try #require(fixture.steamHTML(content))
                #expect(config.allowJavaScript == false)
                #expect(config.cspEnforcementEnabled == true)
                #expect(config.allowMouseInteraction == true)
                #expect(config.customCSS == edited.customCSS)
                #expect(config.muteAudio == true)
                #expect(config.audioVolume == edited.audioVolume)
                #expect(config.refreshIntervalSeconds == edited.refreshIntervalSeconds)
                #expect(config.transformScale == edited.transformScale)
                let projectKey = WallpaperEngineProjectIdentity.key(source: source)
                #expect(config.projectWallpaperEngineProperties(forProjectKey: projectKey) == ["schemecolor": .string("0 0 1")])
            }
        }
    }

    @Test("An unplayable Steam item leaves a referenced local copy and its references alone")
    func unplayableSteamKeepsReferencedCopy() async throws {
        let fixture = try SupersedeFixture(steamEntryFile: "missing.mp4")
        defer { fixture.discard() }
        try await withHeadlessManager(fixture) { manager, screen in
            let configuration = fixture.configuration(on: screen)
            manager.saveConfiguration(configuration)
            let before = SettingsManager.shared.loadGlobalSettings().recentWPEImports

            let superseded = manager.supersedeLocalCopiesWithSteam()
            #expect(superseded == 0)

            let history = SettingsManager.shared.loadGlobalSettings().recentWPEImports
            #expect(history == before)
            let stored = manager.configurationStore.get(for: screen.id)
            let after = try #require(stored)
            #expect(after.wpeOrigin == fixture.local.origin)
            #expect(after.activeWallpaper == configuration.activeWallpaper)
        }
    }

    private func withHeadlessManager(_ fixture: SupersedeFixture, _ body: (ScreenManager, Screen) async throws -> Void) async throws {
        let defaults = UserDefaults.standard
        let keys = ["screenConfigurations", "globalSettings"]
        let previousValues = keys.reduce(into: [String: Any]()) { result, key in
            result[key] = defaults.object(forKey: key)
        }
        SettingsManager.shared.cleanAllSettings(applyLoginSetting: false)
        defer {
            SettingsManager.shared.cleanAllSettings(applyLoginSetting: false)
            for key in keys {
                if let value = previousValues[key] {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }
        SettingsManager.shared.recordWPEImport(fixture.steam)
        SettingsManager.shared.recordWPEImport(fixture.local)

        let screen = Screen(nsScreen: SupersedeTestNSScreen())
        try #require(screen.displayFingerprint.isUnknownDisplayFingerprint)
        try #require(screen.legacyDisplayFingerprint == nil)
        try #require(!NSScreen.screens.contains { host in
            let hostID = host.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            return hostID == screen.id || host.displayFingerprint == screen.displayFingerprint
        }, "The synthetic display must not share a host display's identity")
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro), originReconciler: PreservingOriginReconciler()
        ))
        defer {
            manager.tearDownForTermination()
            manager.configurationStore.remove(for: screen.id)
            manager.configurationStore.remove(for: Self.controlScreenID)
        }
        try await body(manager, screen)
    }
}

/// A Steam item and a local copy of its folder that still carries the Steam item's id, both recorded in history.
@MainActor
private struct SupersedeFixture {
    let workshopID = "2585024298"
    let root: URL
    let steamFolder: URL
    let steam: WPEHistoryEntry
    let local: WPEHistoryEntry
    let localContent: WallpaperContent
    let localHTMLSource: HTMLSource
    let steamVideoBookmark: Data

    /// `steamEntryFile` names a file the Steam folder lacks, so the Steam item's content can't be rebuilt.
    init(type: WPEType = .video, steamEntryFile: String? = nil) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPELocalCopySupersede-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        let entryFile = type == .web ? "index.html" : "video.mp4"
        func folder(_ relativePath: String) throws -> URL {
            let folder = root.appendingPathComponent(relativePath, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("<html></html>".utf8).write(to: folder.appendingPathComponent(entryFile))
            return folder
        }
        func entry(_ folder: URL, entryFile: String, importedAt: Double, lastUsedAt: Double?) throws -> WPEHistoryEntry {
            try WPEHistoryEntry(
                origin: WPEOrigin(
                    workshopID: "2585024298", title: "Lunar Tear [4K]", originalType: type,
                    sourceFolderBookmark: #require(ResourceUtilities.createBookmark(for: folder)),
                    cacheRelativePath: "wpe-cache/2585024298", previewFileName: nil,
                    entryFile: entryFile, resourceLocation: .sourceFolder
                ),
                importedAt: Date(timeIntervalSince1970: importedAt),
                lastUsedAt: lastUsedAt.map { Date(timeIntervalSince1970: $0) }
            )
        }
        steamFolder = try folder("steamapps/workshop/content/431960/\(workshopID)")
        let localFolder = try folder("Wallpapers/edit")
        steam = try entry(steamFolder, entryFile: steamEntryFile ?? entryFile, importedAt: 1, lastUsedAt: nil)
        local = try entry(localFolder, entryFile: entryFile, importedAt: 2, lastUsedAt: 100)
        localContent = try .video(bookmarkData: #require(
            ResourceUtilities.createBookmark(for: localFolder.appendingPathComponent(entryFile))
        ))
        localHTMLSource = try .folder(bookmarkData: #require(ResourceUtilities.createBookmark(for: localFolder)), indexFileName: entryFile)
        steamVideoBookmark = try #require(ResourceUtilities.createBookmark(for: steamFolder.appendingPathComponent(entryFile)))
    }

    func configuration(on screen: Screen, content: WallpaperContent? = nil) -> ScreenConfiguration {
        var configuration = content.map { ScreenConfiguration(screenID: screen.id, wallpaper: $0) }
            ?? ScreenConfiguration(screenID: screen.id, videoBookmarkData: localContent.activeVideoBookmarkData ?? Data())
        configuration.displayFingerprint = screen.displayFingerprint
        configuration.wpeOrigin = local.origin
        return configuration
    }

    /// The page's source and settings when `content` is a page served from the Steam folder.
    func steamHTML(_ content: WallpaperContent?) -> (HTMLSource, HTMLConfig)? {
        guard case let .html(source, config)? = content, case let .folder(data, _) = source,
              let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data)?.path,
              URL(fileURLWithPath: path).resolvingSymlinksInPath().path == steamFolder.resolvingSymlinksInPath().path
        else { return nil }
        return (source, config)
    }

    func isSteamVideo(_ content: WallpaperContent?) -> Bool {
        guard let data = content?.activeVideoBookmarkData,
              let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data)?.path else { return false }
        let expected = steamFolder.appendingPathComponent("video.mp4")
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path
    }

    func discard() {
        try? FileManager.default.removeItem(at: root)
    }
}

private final class SupersedeTestNSScreen: NSScreen {
    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        // An invented CGDisplayID can resolve to a host fingerprint. Omit it so
        // Screen uses its fallback ID and this fixture keeps an unknown identity.
        [:]
    }

    override var localizedName: String {
        "Local Copy Supersede Test"
    }

    /// AppKit traps reading this from a screen with no real display behind it; a page session asks for it.
    override var maximumFramesPerSecond: Int {
        60
    }
}
#endif
