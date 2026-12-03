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

        let effective = builder.refreshingHTMLSource(source) { original, refreshed in
            _ = manager.persistRefreshedHTMLBookmark(
                matching: original,
                with: refreshed,
                for: screenID
            )
        }

        #expect(effective == .folder(bookmarkData: refreshed, indexFileName: "index.html"))
        let persisted = try #require(manager.getConfiguration(for: screenID))
        #expect(persisted.savedHTMLSource == effective)
        #expect(persisted.activeWallpaper == .html(source: effective, config: .default))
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

    private static func makeWPEOrigin(bookmark: Data) -> WPEOrigin {
        WPEOrigin(
            workshopID: "bookmark-refresh-fixture",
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
