import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("Persisted local HTML bookmark refresh")
@MainActor
struct HTMLBookmarkPersistenceTests {
    private let original = Data("stale-html-bookmark".utf8)
    private let refreshed = Data("refreshed-html-bookmark".utf8)

    @Test("Stale folder bookmark validates, CAS-saves, and survives manager restart")
    func staleFolderBookmarkPersistsAcrossRestart() async throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("site", isDirectory: true)
        let index = folder.appendingPathComponent("index%20one.html")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("<title>fixture</title>".utf8).write(to: index)

        let resolver = SecurityScopedBookmarkResolver(
            resolveData: { _ in (folder, true) },
            refreshData: { _ in refreshed }
        )
        let configurationRoot = root.appendingPathComponent("configuration", isDirectory: true)
        let manager = SettingsManager(
            directory: ConfigurationDirectory(root: configurationRoot),
            bookmarkResolver: resolver
        )
        let screenID: UInt32 = 980_001
        manager.replaceAllConfigurations([
            ScreenConfiguration(
                screenID: screenID,
                wallpaper: .html(
                    source: .folder(bookmarkData: original, indexFileName: "index%20one.html"),
                    config: .default
                )
            ),
        ])

        #expect(manager.validateConfiguration(for: screenID))
        let updated = try #require(manager.getConfiguration(for: screenID))
        #expect(updated.savedHTMLSource == .folder(bookmarkData: refreshed, indexFileName: "index%20one.html"))
        #expect(
            updated.activeWallpaper
                == .html(
                    source: .folder(bookmarkData: refreshed, indexFileName: "index%20one.html"),
                    config: .default
                )
        )

        await manager.flushPendingWrites()
        let freshResolver = SecurityScopedBookmarkResolver(
            resolveData: { data in
                #expect(data == refreshed)
                return (folder, false)
            },
            refreshData: { _ in
                Issue.record("A persisted refreshed bookmark must not refresh again")
                return Data()
            }
        )
        let reloaded = SettingsManager(
            directory: ConfigurationDirectory(root: configurationRoot),
            bookmarkResolver: freshResolver
        )

        #expect(reloaded.getConfiguration(for: screenID)?.savedHTMLSource == updated.savedHTMLSource)
        #expect(reloaded.validateConfiguration(for: screenID))
        await TestScratch.discard(root, flushing: manager, reloaded)
    }

    @Test("Runtime builder carries refreshed HTML Data into its effective source and owner")
    func runtimeBuilderPersistsHTMLRefresh() async throws {
        let root = try Self.makeTempDirectory()
        let manager = SettingsManager(directory: ConfigurationDirectory(root: root))
        let screenID: UInt32 = 980_004
        let source = HTMLSource.folder(bookmarkData: original, indexFileName: "index.html")
        manager.replaceAllConfigurations([
            ScreenConfiguration(
                screenID: screenID,
                wallpaper: .html(source: source, config: .default)
            ),
        ])
        let resolver = SecurityScopedBookmarkResolver(
            resolveData: { _ in (root, true) },
            refreshData: { _ in refreshed }
        )
        let builder = AmbientWallpaperSessionBuilder(bookmarkResolver: resolver)
        let screenManager = Self.makeScreenManager(
            configurationStore: WallpaperConfigurationStore(
                persistence: SettingsManagerScreenConfigurationPersistence(manager: manager)
            )
        )
        defer { screenManager.tearDownForTermination() }

        let effective = builder.refreshingHTMLSource(source) { original, refreshed in
            screenManager.persistRuntimeHTMLBookmarkRefresh(matching: original, with: refreshed)
        }

        #expect(effective == .folder(bookmarkData: refreshed, indexFileName: "index.html"))
        let persisted = try #require(manager.getConfiguration(for: screenID))
        #expect(persisted.savedHTMLSource == effective)
        #expect(persisted.activeWallpaper == .html(source: effective, config: .default))
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("A runtime WPE origin refresh rewrites the history, bookmark and scheme copies of the origin")
    func runtimeWPERefreshRewritesEveryOwnerCopy() throws {
        let origin = Self.makeWPEOrigin(bookmark: Data("stale-runtime-wpe-\(UUID())".utf8), workshopID: "runtime-wpe-\(UUID())")
        let copies = try WPEOriginOwnerCopies(history: .shared, origin: origin)
        defer { copies.remove() }
        let screenManager = Self.makeScreenManager()
        defer { screenManager.tearDownForTermination() }

        screenManager.persistRuntimeWPEBookmarkRefresh(origin: origin, with: refreshed)

        #expect(copies.ownersStillHoldingOriginal(refreshed: refreshed) == [])
    }

    @Test("A runtime HTML refresh owned by a WPE origin rewrites the history, bookmark and scheme copies of the origin")
    func runtimeOwnedHTMLRefreshRewritesEveryOwnerCopy() throws {
        let origin = Self.makeWPEOrigin(bookmark: Data("stale-runtime-html-\(UUID())".utf8), workshopID: "runtime-html-\(UUID())")
        let copies = try WPEOriginOwnerCopies(history: .shared, origin: origin)
        defer { copies.remove() }
        let screenManager = Self.makeScreenManager()
        defer { screenManager.tearDownForTermination() }

        screenManager.persistRuntimeHTMLBookmarkRefresh(
            matching: origin.sourceFolderBookmark,
            with: refreshed,
            ownerOrigin: origin
        )

        #expect(copies.ownersStillHoldingOriginal(refreshed: refreshed) == [])
    }

    @Test("Validating a WPE-owned web screen whose bookmark went stale rewrites the history, bookmark and scheme copies")
    func validationRefreshRewritesEveryOwnerCopy() async throws {
        let root = try Self.makeTempDirectory()
        let folder = root.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("<title>fixture</title>".utf8).write(to: folder.appendingPathComponent("index.html"))
        let resolver = SecurityScopedBookmarkResolver(
            resolveData: { _ in (folder, true) },
            refreshData: { _ in refreshed }
        )
        let manager = SettingsManager(
            directory: ConfigurationDirectory(root: root.appendingPathComponent("configuration", isDirectory: true)),
            bookmarkResolver: resolver
        )
        let origin = Self.makeWPEOrigin(bookmark: Data("stale-validation-\(UUID())".utf8), workshopID: "validation-\(UUID())")
        let copies = try WPEOriginOwnerCopies(history: manager, origin: origin)
        let screenID: UInt32 = 980_007
        var configuration = ScreenConfiguration(
            screenID: screenID,
            wallpaper: .html(
                source: .folder(bookmarkData: origin.sourceFolderBookmark, indexFileName: "index.html"),
                config: .default
            )
        )
        configuration.wpeOrigin = origin
        manager.replaceAllConfigurations([configuration])

        #expect(manager.validateConfiguration(for: screenID))

        #expect(manager.getConfiguration(for: screenID)?.wpeOrigin?.sourceFolderBookmark == refreshed)
        #expect(copies.ownersStillHoldingOriginal(refreshed: refreshed) == [])
        copies.remove()
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("WPE session resolution refreshes screen and history owners without losing effective Data")
    func wpeRuntimeRefreshPersistsScreenAndHistoryOwners() async throws {
        let root = try Self.makeTempDirectory()
        let configurationRoot = root.appendingPathComponent("configuration", isDirectory: true)
        let manager = SettingsManager(directory: ConfigurationDirectory(root: configurationRoot))
        let origin = Self.makeWPEOrigin(bookmark: original)
        let entry = WPEHistoryEntry(
            origin: origin,
            importedAt: Date(timeIntervalSince1970: 100),
            lastUsedAt: Date(timeIntervalSince1970: 200),
            sizeBytes: 4096
        )
        manager.recordWPEImport(entry)

        var configuration = ScreenConfiguration(
            screenID: 980_006,
            wallpaper: .html(
                source: .folder(bookmarkData: original, indexFileName: "index.html"),
                config: .default
            )
        )
        configuration.wpeOrigin = origin
        let resolver = SecurityScopedBookmarkResolver(
            resolveData: { _ in (root, true) },
            refreshData: { _ in refreshed }
        )
        let builder = AmbientWallpaperSessionBuilder(bookmarkResolver: resolver)

        let effective = try #require(builder.refreshingWPEOrigin(origin) { staleOrigin, refreshed in
            configuration = configuration.replacingWPEOriginBookmark(
                workshopID: staleOrigin.workshopID,
                matching: staleOrigin.sourceFolderBookmark,
                with: refreshed
            ) ?? configuration
            _ = manager.replaceWPEHistorySourceBookmark(
                workshopID: staleOrigin.workshopID,
                matching: staleOrigin.sourceFolderBookmark,
                with: refreshed
            )
        })

        #expect(effective.origin.sourceFolderBookmark == refreshed)
        #expect(effective.url == root)
        #expect(configuration.wpeOrigin?.sourceFolderBookmark == refreshed)
        #expect(configuration.savedHTMLSource == .folder(bookmarkData: refreshed, indexFileName: "index.html"))
        #expect(
            configuration.activeWallpaper
                == .html(
                    source: .folder(bookmarkData: refreshed, indexFileName: "index.html"),
                    config: .default
                )
        )
        let updatedHistory = try #require(manager.loadGlobalSettings().recentWPEImports.first)
        #expect(updatedHistory.origin.sourceFolderBookmark == refreshed)
        #expect(updatedHistory.importedAt == entry.importedAt)
        #expect(updatedHistory.lastUsedAt == entry.lastUsedAt)
        #expect(updatedHistory.sizeBytes == entry.sizeBytes)

        await manager.flushPendingWrites()
        let reloaded = SettingsManager(directory: ConfigurationDirectory(root: configurationRoot))
        #expect(reloaded.loadGlobalSettings().recentWPEImports.first?.origin.sourceFolderBookmark == refreshed)
        await TestScratch.discard(root, flushing: manager, reloaded)
    }

    @Test("A refreshed one-shot HTML bookmark survives the compatibility probe")
    func refreshedHTMLSourceSurvivesCompatibilityProbe() throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("{}".utf8).write(to: root.appendingPathComponent("project.json"))
        try Data("<canvas></canvas>".utf8).write(to: root.appendingPathComponent("index.html"))

        let state = OneShotHTMLBookmarkState(
            original: original,
            refreshed: refreshed,
            url: root
        )
        let resolver = state.makeResolver()
        let builder = AmbientWallpaperSessionBuilder(bookmarkResolver: resolver)
        let source = HTMLSource.folder(bookmarkData: original, indexFileName: "index.html")

        let effective = builder.refreshingHTMLSource(source)
        _ = HTMLWallpaperCompatibilityPolicy.shouldAutoEnablePhysicalPixelLayout(
            effective,
            bookmarkResolver: resolver
        )

        #expect(effective.localBookmarkData == refreshed)
        #expect(state.originalResolveCount == 1)
        #expect(state.refreshedResolveCount == 1)

    }

    private static func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("HTMLBookmarkPersistenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func makeScreenManager(configurationStore: WallpaperConfigurationStore? = nil) -> ScreenManager {
        ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(),
            configurationStore: configurationStore,
            featureCatalog: .unconfigured
        ))
    }

    private static func makeWPEOrigin(bookmark: Data, workshopID: String = "bookmark-refresh-fixture") -> WPEOrigin {
        WPEOrigin(
            workshopID: workshopID,
            title: "Bookmark Refresh Fixture",
            originalType: .web,
            sourceFolderBookmark: bookmark,
            cacheRelativePath: nil,
            previewFileName: "preview.png",
            entryFile: "index.html",
            resourceLocation: .sourceFolder,
            originKind: .workshopImport
        )
    }
}

@MainActor
private struct WPEOriginOwnerCopies {
    let history: SettingsManager
    let entry: WPEHistoryEntry
    let bookmarkID: UUID
    let schemeID: UUID

    init(history: SettingsManager, origin: WPEOrigin) throws {
        self.history = history
        entry = WPEHistoryEntry(origin: origin, importedAt: Date(timeIntervalSince1970: 100), lastUsedAt: nil, sizeBytes: nil)
        history.recordWPEImport(entry)
        let content = WallpaperContent.html(
            source: .folder(bookmarkData: origin.sourceFolderBookmark, indexFileName: "index.html"),
            config: .default
        )
        bookmarkID = try #require(BookmarkStore.shared.add(label: "Owner copy", content: content, wpeOrigin: origin)).id
        var configuration = ScreenConfiguration(screenID: 0, wallpaper: content)
        configuration.wpeOrigin = origin
        schemeID = SchemeStore.shared.add(
            name: "Owner copy",
            configuration: configuration,
            overlay: MonitorOverlayConfiguration(enabled: true, level: .front)
        ).id
    }

    func ownersStillHoldingOriginal(refreshed: Data) -> [String] {
        let workshopID = entry.origin.workshopID
        var stale: [String] = []
        if history.loadGlobalSettings().recentWPEImports
            .first(where: { $0.origin.workshopID == workshopID })?.origin.sourceFolderBookmark != refreshed {
            stale.append("history")
        }
        if BookmarkStore.shared.bookmarks.first(where: { $0.id == bookmarkID })?.wpeOrigin?.sourceFolderBookmark != refreshed {
            stale.append("bookmark")
        }
        if SchemeStore.shared.schemes.first(where: { $0.id == schemeID })?.configuration.wpeOrigin?.sourceFolderBookmark != refreshed {
            stale.append("scheme")
        }
        return stale
    }

    func remove() {
        history.removeWPEImport(
            workshopID: entry.origin.workshopID,
            matchingImportedAt: entry.importedAt,
            recordingDeleteTombstone: false
        )
        BookmarkStore.shared.remove(bookmarkID)
        SchemeStore.shared.remove(schemeID)
    }
}

private final class OneShotHTMLBookmarkState: @unchecked Sendable {
    private let lock = NSLock()
    private let original: Data
    private let refreshed: Data
    private let url: URL
    private var originalCount = 0
    private var refreshedCount = 0

    init(original: Data, refreshed: Data, url: URL) {
        self.original = original
        self.refreshed = refreshed
        self.url = url
    }

    var originalResolveCount: Int { lock.withLock { originalCount } }
    var refreshedResolveCount: Int { lock.withLock { refreshedCount } }

    func makeResolver() -> SecurityScopedBookmarkResolver {
        SecurityScopedBookmarkResolver(
            resolveData: { [self] data in
                try lock.withLock {
                    if data == original {
                        originalCount += 1
                        guard originalCount == 1 else {
                            throw NSError(domain: "OneShotHTMLBookmarkState", code: 1)
                        }
                        return (url, true)
                    }
                    guard data == refreshed else {
                        throw NSError(domain: "OneShotHTMLBookmarkState", code: 2)
                    }
                    refreshedCount += 1
                    return (url, false)
                }
            },
            refreshData: { [refreshed] _ in refreshed }
        )
    }
}
