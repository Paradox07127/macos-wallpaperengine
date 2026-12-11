import AppKit
@testable import LiveWallpaper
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

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline, !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
