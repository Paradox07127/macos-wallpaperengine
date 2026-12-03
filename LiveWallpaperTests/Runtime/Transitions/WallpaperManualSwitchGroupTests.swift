import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

private final class ManualSwitchGroupTestNSScreen: NSScreen {
    var displayID: UInt32 = 1
    override var frame: NSRect {
        NSRect(x: CGFloat(displayID) * 800, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        "Manual Switch Group Test"
    }
}

private enum TestAttempt {}
private let attempt = ObjectIdentifier(TestAttempt.self)

@MainActor
private final class Arrivals {
    private(set) var finished: Set<CGDirectDisplayID> = []
    private(set) var starts: [CGDirectDisplayID: WallpaperSpanStart] = [:]

    func record(_ display: CGDirectDisplayID, _ start: WallpaperSpanStart?) {
        finished.insert(display)
        starts[display] = start
    }

    /// Joins the current group's barrier and waits for release, as a display reaching commit would.
    func joinAndArrive(_ screen: Screen) async {
        guard let barrier = WallpaperSwitchGroup.current?.barrier else {
            Issue.record("The work must run inside a switch group")
            return
        }
        barrier.join(screen.id, attempt: attempt)
        let start = await barrier.arrive(screen.id, attempt: attempt, frame: screen.frame)
        record(screen.id, start)
    }

    func waitUntilFinished(_ displays: Set<CGDirectDisplayID>, within limit: Duration) async throws {
        let deadline = ContinuousClock.now + limit
        while !displays.isSubset(of: finished), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
private func settle() async {
    for _ in 0 ..< 50 {
        await Task.yield()
    }
}

@Suite("Wallpaper manual switch group")
@MainActor
struct WallpaperManualSwitchGroupTests {
    private func makeScreen(id: UInt32) -> Screen {
        let nsScreen = ManualSwitchGroupTestNSScreen()
        nsScreen.displayID = id
        return Screen(nsScreen: nsScreen)
    }

    private func slowGroup(_ pace: WallpaperTransitionPace) -> WallpaperSwitchGroup {
        WallpaperSwitchGroup(pace: pace, barrier: WallpaperStartBarrier(timeout: .seconds(30)))
    }

    @Test("runEach releases an arrived display once the other display's work ends without joining", .timeLimit(.minutes(1)))
    func runEachAbandonsDisplaysThatNeverJoin() async throws {
        let a = makeScreen(id: 65)
        let b = makeScreen(id: 66)
        let arrivals = Arrivals()
        let queue = HomePage.ApplyQueue()
        WallpaperSwitchGroup.$current.withValue(slowGroup(.manual)) {
            queue.runEach([a, b]) { screen, _ in
                if screen.id == a.id {
                    await arrivals.joinAndArrive(screen)
                }
            }
        }
        try await arrivals.waitUntilFinished([a.id], within: .seconds(5))
        #expect(arrivals.finished.contains(a.id), "A waited for B, which never joined")
        #expect(arrivals.starts[a.id] == nil)
    }

    // MARK: - Looping

    private static let loopEntries = (0 ..< 3).map {
        WallpaperQueueEntry(id: "loop-\($0)", title: "Entry \($0)", content: .html(source: .inline("loop-\($0)"), config: .default))
    }

    /// The display sits on the last entry; `landed` collects the content each switch puts on screen.
    private func makeOrchestratorOnLastEntry(
        _ screen: Screen, loops: Bool, landed: Landed
    ) -> WallpaperAutomationOrchestrator {
        let entries = Self.loopEntries
        var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: entries[2].content)
        configuration.wallpaperQueue = entries
        configuration.playlistCursorIndex = 2
        configuration.playlistLoops = loops
        let store = WallpaperConfigurationStore(persistence: ManualSwitchGroupTestPersistence([configuration]))
        return WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) },
            restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, _, intended in
                guard intended() else { return .cancelled }
                landed.contents.append(proposed.activeWallpaper)
                store.save(proposed)
                return .ready
            }, libraryEntryAvailable: { _ in true }
        )
    }

    @Test("With looping off, an automatic advance from the last entry stays put", .timeLimit(.minutes(1)))
    func automaticAdvanceStopsAtEndWithoutLooping() async {
        let screen = makeScreen(id: 71)
        let landed = Landed()
        let orchestrator = makeOrchestratorOnLastEntry(screen, loops: false, landed: landed)
        orchestrator.advancePlaylist(for: screen, automatic: true)
        await settle()
        #expect(landed.contents.isEmpty, "the automatic advance wrapped past the end with looping off")
    }

    @Test("With looping off, a manual Next from the last entry still wraps to the first", .timeLimit(.minutes(1)))
    func manualNextWrapsWithoutLooping() async {
        let screen = makeScreen(id: 72)
        let landed = Landed()
        let orchestrator = makeOrchestratorOnLastEntry(screen, loops: false, landed: landed)
        orchestrator.advancePlaylist(for: screen)
        await settle()
        #expect(landed.contents == [Self.loopEntries[0].content])
    }
}

@MainActor
private final class Landed {
    var contents: [WallpaperContent] = []
}

@MainActor
private final class ManualSwitchGroupTestPersistence: ScreenConfigurationPersisting {
    private var configurations: [ScreenConfiguration]

    init(_ configurations: [ScreenConfiguration]) {
        self.configurations = configurations
    }

    func getConfiguration(for screenID: CGDirectDisplayID) -> ScreenConfiguration? {
        configurations.first { $0.screenID == screenID }
    }

    func saveConfiguration(_ configuration: ScreenConfiguration) {
        configurations.removeAll { $0.screenID == configuration.screenID }
        configurations.append(configuration)
    }

    func cleanSettingsForScreen(_ screenID: CGDirectDisplayID) {
        configurations.removeAll { $0.screenID == screenID }
    }

    func loadConfigurations() -> [ScreenConfiguration] {
        configurations
    }

    func replaceAllConfigurations(_ configurations: [ScreenConfiguration]) {
        self.configurations = configurations
    }
}
