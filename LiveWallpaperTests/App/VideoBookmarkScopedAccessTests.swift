import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Re-applying a saved video holds security-scoped access for exactly the apply")
struct VideoBookmarkScopedAccessTests {
    private struct Outcome {
        let events: [String]
        let savedBookmark: Data?
        let refreshedBookmark: Data
    }

    private func reapplyRefreshedBookmark(grantsAccess: Bool) throws -> Outcome {
        let screen = try #require(NSScreen.screens.first.map(Screen.init(nsScreen:)))
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("scoped-access-\(UUID().uuidString).mov")
        try Data().write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let log = ScopeEventLog()
        let resolvedURL = ScopeSpyURL(path: fileURL.path, grantsAccess: grantsAccess, log: log) as URL
        let original = Data(UUID().uuidString.utf8)
        let refreshed = Data(UUID().uuidString.utf8)

        let player = WallpaperVideoPlayer(url: fileURL, frame: screen.frame, loadImmediately: false)
        screen.installRuntimeSession(VideoWallpaperSession(player: player))
        defer { screen.resetRuntimeSession() }

        let store = WallpaperConfigurationStore(persistence: ScreenManagerFixtureState())
        var configuration = ScreenConfiguration(screenID: screen.id, videoBookmarkData: original)
        configuration.displayFingerprint = screen.displayFingerprint
        store.save(configuration)
        let coordinator = PlaybackCoordinator(
            configurationStore: store,
            configurationCommands: DisplayConfigurationTestSupport.commands(for: store),
            playableVideoLoader: FakePlayableVideoLoader(),
            bookmarkResolver: SecurityScopedBookmarkResolver(
                resolveData: { _ in (resolvedURL, true) },
                refreshData: { _ in refreshed }
            ),
            applyPolicy: { _ in log.events.append("applyPolicy") },
            applyVideoEffects: { _, _ in },
            refreshRateLookup: { _ in 60 },
            screensProvider: { [screen] },
            markSessionStateChanged: {},
            releaseRuntimeSession: { _ in },
            notifyWallpaperSessionChanged: {},
            originReconciler: PreservingOriginReconciler()
        )
        defer { coordinator.transition.cancelAssetReadiness(for: screen.id) }

        coordinator.applyConfiguration(configuration, to: screen, beforeCommit: {
            log.events.append("beforeCommit")
            return true
        })
        return Outcome(
            events: log.events,
            savedBookmark: store.get(for: screen.id)?.videoBookmarkData,
            refreshedBookmark: refreshed
        )
    }

    @Test("A refreshed bookmark whose scope cannot be started still applies, saves, and never stops access")
    func refreshedBookmarkWithoutScopeAppliesWithoutStopping() throws {
        let outcome = try reapplyRefreshedBookmark(grantsAccess: false)

        // The first start is the resolver's own refresh, which stops only what it started.
        #expect(outcome.events == ["start", "start", "beforeCommit", "applyPolicy"])
        #expect(outcome.savedBookmark == outcome.refreshedBookmark, "the refreshed bookmark was not persisted")
    }

    @Test("A refreshed bookmark whose scope starts stops it once, after the apply has finished")
    func refreshedBookmarkWithScopeStopsAfterApply() throws {
        let outcome = try reapplyRefreshedBookmark(grantsAccess: true)

        #expect(outcome.events == ["start", "stop", "start", "beforeCommit", "applyPolicy", "stop"])
        #expect(outcome.savedBookmark == outcome.refreshedBookmark, "the refreshed bookmark was not persisted")
    }
}

@MainActor
private final class ScopeEventLog {
    var events: [String] = []
}

/// Immutable; every event lands in a MainActor-isolated log.
private final class ScopeSpyURL: NSURL, @unchecked Sendable {
    private let grantsAccess: Bool
    private let log: ScopeEventLog

    init(path: String, grantsAccess: Bool, log: ScopeEventLog) {
        self.grantsAccess = grantsAccess
        self.log = log
        super.init(fileURLWithPath: path, isDirectory: false, relativeTo: nil)
    }

    required init?(coder _: NSCoder) {
        nil
    }

    required init?(pasteboardPropertyList _: Any, ofType _: NSPasteboard.PasteboardType) {
        nil
    }

    override func startAccessingSecurityScopedResource() -> Bool {
        MainActor.assumeIsolated { log.events.append("start") }
        return grantsAccess
    }

    override func stopAccessingSecurityScopedResource() {
        MainActor.assumeIsolated { log.events.append("stop") }
    }
}
