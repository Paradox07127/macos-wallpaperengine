import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing
import WebKit

@Suite("HTMLWallpaperView tracker rule attachment", .timeLimit(.minutes(1)))
@MainActor
struct HTMLTrackerBlockingTests {
    @Test("Enabling attaches the compiled tracker list; disabling detaches it; re-enabling reuses it")
    func enableDisableReenable() async throws {
        let view = HTMLWallpaperView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))

        view.applyTrackerBlocking(enabled: true)
        try await waitUntil { view.hasTrackerRulesAttached }
        let compiled = try #require(view.compiledTrackerRuleList)
        let shared = await HTMLWallpaperView.preparedTrackerRuleList()
        #expect(compiled.identifier == shared?.identifier)

        view.applyTrackerBlocking(enabled: false)
        #expect(!view.hasTrackerRulesAttached)

        view.applyTrackerBlocking(enabled: true)
        #expect(view.hasTrackerRulesAttached)
        #expect(view.compiledTrackerRuleList === compiled)
    }

    @Test("Disabling before the list arrives leaves nothing attached")
    func disableBeforeListArrives() async throws {
        let view = HTMLWallpaperView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))

        view.applyTrackerBlocking(enabled: true)
        view.applyTrackerBlocking(enabled: false)
        _ = await HTMLWallpaperView.preparedTrackerRuleList()
        try await Task.sleep(for: .milliseconds(300))

        #expect(!view.hasTrackerRulesAttached)
        #expect(view.compiledTrackerRuleList == nil)
    }

    @Test("A page that asks for tracker blocking is requested only after the rule list attaches")
    func firstLoadWaitsForTrackerRules() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lw-tracker-gate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("<!doctype html><meta charset=\"utf-8\"><body></body>".utf8)
            .write(to: folder.appendingPathComponent("index.html"))
        let view = HTMLWallpaperView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        defer { view.cleanup() }
        let (ready, readied) = AsyncStream<Void>.makeStream()
        view.onReady = { _ in readied.yield() }
        let config = HTMLConfig.default
        #expect(config.blockTrackers && !config.requiresNetworkIsolation)
        view.apply(config)
        let bookmark = try #require(ResourceUtilities.createBookmark(for: folder))

        view.loadSource(.folder(bookmarkData: bookmark, indexFileName: "index.html"))
        #expect(view.webView.url == nil, "the page was requested before its tracker rule list could attach")

        for await _ in ready {
            break
        }
        #expect(view.hasTrackerRulesAttached)
        #expect(view.webView.url?.scheme == FolderURLSchemeHandler.scheme)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline, !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
