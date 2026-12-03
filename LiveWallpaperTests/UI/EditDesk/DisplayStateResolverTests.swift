import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@MainActor
@Suite("Edit Desk display states", .serialized)
struct DisplayStateResolverTests {
    @Test("Retry after a candidate failed re-proposes that candidate, not the wallpaper on screen")
    func retryReproposesFailedCandidate() async throws {
        let harness = Harness(configured: true)
        defer { harness.close() }
        await harness.waitUntil { harness.state == .ok }
        let id = harness.screen.id
        // Unresolvable bookmark: the re-proposed candidate stops at bookmark resolution, before any player exists.
        let proposal = ScreenConfiguration(screenID: id, videoBookmarkData: Data([1]))
        harness.manager.setTransientRuntimeError(.networkOffline, for: id, failedProposal: proposal)
        harness.manager.retryRuntimeSession(for: harness.screen)
        try await Task.sleep(for: .milliseconds(200))
        #expect(harness.manager.failedProposals[id] == nil)
        #expect(harness.manager.runtimeError(for: harness.screen) == nil)
        #expect(harness.target.retryCount == 0, "Retry reloaded the wallpaper on screen instead of the candidate that failed")

        // Control: with no candidate recorded, the same wait lets retry reach the session on screen.
        let before = harness.target.retryCount
        harness.manager.setTransientRuntimeError(.networkOffline, for: id)
        harness.manager.retryRuntimeSession(for: harness.screen)
        try await Task.sleep(for: .milliseconds(200))
        #expect(harness.target.retryCount == before + 1)
    }

    @Test("Under a policy pause the stage's middle button offers Pause, and pressing it pauses")
    func policyPausedButtonPauses() async throws {
        let harness = Harness(configured: true)
        defer { harness.close() }
        await harness.waitUntil { harness.state == .ok }
        let stage = try #require(harness.stageView?.model)
        harness.session.applyPerformanceProfile(.suspended)
        harness.manager.suspendReasonsByScreen[harness.screen.id] = [.battery]
        let policy = try StageDisplay.State.paused(reasonText: #require(SuspendReasonText.localized(for: [.battery])))
        await harness.waitUntil { harness.state == policy }
        #expect(harness.display?.playbackGlyph == "pause.fill", "policy stopped the picture; the user still wants it playing")
        stage.emit(.playbackTapped(harness.screen.id, .toggle))
        await harness.waitUntil { !harness.session.userIntendsToPlay }
        await harness.waitUntil { harness.display?.playbackGlyph == "play.fill" }
        harness.session.applyPerformanceProfile(.quality)
        harness.manager.suspendReasonsByScreen.removeValue(forKey: harness.screen.id)
    }

    @Test("A Finder drop on the shelf reports the library import and leaves every display alone", .timeLimit(.minutes(1)))
    func shelfDropImportsWithoutTouchingDisplays() async throws {
        let harness = Harness(configured: true)
        defer { harness.close() }
        await harness.waitUntil { harness.state == .ok }
        let view = try #require(harness.stageView)
        let configuration = harness.manager.getConfiguration(for: harness.screen)
        let revision = harness.manager.configurationStore.revision(for: harness.screen.id)
        // Unsupported, so the import writes nothing to the shared bookmark store.
        let dropped = URL(fileURLWithPath: "/private/tmp/loomscreen-drop/notes.txt")
        var expected = LibraryImporter.Outcome()
        expected.fail(dropped, .unsupportedFormat)
        let summary = try #require(expected.summary) + "\n" + #require(expected.failureSummary)
        view.model.emit(.filesDroppedOnShelf([dropped]))
        await harness.waitUntil { harness.toasts.toasts.map(\.text) == [summary] }
        #expect(harness.toasts.toasts.map(\.style) == [.failure])
        #expect(view.debugShakenDisplays.isEmpty, "a drop meant for the library shook a display")
        #expect(harness.manager.getConfiguration(for: harness.screen) == configuration)
        #expect(harness.manager.configurationStore.revision(for: harness.screen.id) == revision)
    }

    private static func failed(_ cause: WallpaperFailureCause) -> StageDisplay.State {
        let classification = cause.failureClass
        return .failed(StageFailureChip(
            symbol: classification.symbol, text: classification.kickerText, failureClass: classification
        ))
    }

    @MainActor
    private final class Harness {
        let screen = Screen(nsScreen: DisplayStateTestScreen())
        let manager: ScreenManager
        let session: AmbientWallpaperSession
        let target = RetryTarget()
        let toasts = EditDeskToastCenter()
        let window: NSWindow
        let host: NSHostingView<AnyView>

        init(configured: Bool) {
            manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
                restoreSavedWallpapers: false, startAutomation: false,
                powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
                playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
                featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
            ))
            session = AmbientWallpaperSession(window: NSWindow(), wallpaperType: .html, performanceTarget: target)
            if configured {
                var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("Test"), config: .default))
                configuration.displayFingerprint = screen.displayFingerprint
                manager.configurationStore.save(configuration)
                screen.installRuntimeSession(session)
                manager.observeRuntimeErrors(for: session)
                manager.markWallpaperSessionStateChanged()
            }
            let router = EditDeskRouter(initialNavigation: nil, initialAddWallpaperRequest: nil, isWorkshopAvailable: { false })
            let library = SavedLibraryModel(screenManager: manager)
            host = NSHostingView(rootView: AnyView(HomePage(router: router, toasts: toasts, library: library).environment(manager)))
            host.sizingOptions = []
            window = NSWindow(
                contentRect: CGRect(origin: .zero, size: StageGeometry.designWindow),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
        }

        var stageView: EditDeskStageView? {
            func find(_ view: NSView) -> EditDeskStageView? {
                if let stage = view as? EditDeskStageView {
                    return stage
                }
                return view.subviews.lazy.compactMap(find).first
            }
            return find(host)
        }

        var display: StageDisplay? {
            stageView?.model.displays.first(where: { $0.id == screen.id })
        }

        var state: StageDisplay.State? {
            display?.state
        }

        func waitUntil(_ condition: () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(1)
            while !condition(), ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                await Task.yield()
            }
            #expect(condition(), "The mounted HomePage must update within one second")
        }

        func close() {
            window.close()
            window.contentView = nil
            manager.tearDownForTermination()
            session.cleanup()
            manager.configurationStore.remove(for: screen.id)
        }
    }

    @MainActor
    private final class RetryTarget: WallpaperPerformanceConfigurable, HTMLWallpaperRetrying {
        private(set) var retryCount = 0
        func applyPerformanceProfile(_: WallpaperPerformanceProfile) {}
        func retryCurrentSource(timeout _: Duration) async -> WallpaperPreparationResult {
            retryCount += 1
            return .ready
        }
    }
}

private final class DisplayStateTestScreen: NSScreen {
    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): UInt32(0xED01_0001)]
    }

    override var localizedName: String {
        "Display State Test"
    }

    /// `ScreenManager.getScreenRefreshRate` falls back to this for an id CoreGraphics does not know;
    /// AppKit traps when a screen built with `init()` is asked.
    override var maximumFramesPerSecond: Int {
        60
    }
}
