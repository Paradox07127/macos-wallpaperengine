import AppKit
import Foundation
import ImageIO
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Metal
import os
import SwiftUI
import Testing
import WebKit

@Suite("AppRuntimeOptions")
struct AppRuntimeOptionsTests {
    @Test("A crash-recovery launch starts no automation")
    func crashRecoveryLaunchStartsNoAutomation() {
        let options = AppRuntimeOptions(arguments: ["LiveWallpaper"], environment: [:], isXCTestLoaded: false)

        #expect(AppStartupPlan(runtimeOptions: options).screenManagerOptions.startAutomation == true)
        let recovery = AppStartupPlan(runtimeOptions: options, skipsWallpaperRestore: true)
        #expect(recovery.screenManagerOptions.restoreSavedWallpapers == false)
        #expect(recovery.screenManagerOptions.startAutomation == false)
    }

    @Test("UI testing argument disables live wallpaper startup")
    func uiTestingArgumentDisablesLiveWallpaperStartup() {
        let options = AppRuntimeOptions(
            arguments: ["LiveWallpaper", "--ui-testing"],
            environment: [:],
            isXCTestLoaded: false
        )

        #expect(options.shouldRestoreSavedWallpapers == false)
        #expect(options.shouldStartAutomation == false)
        #expect(options.shouldShowOnboarding == false)
    }

    @Test("XCTest host environment disables live wallpaper startup")
    func xctestEnvironmentDisablesLiveWallpaperStartup() {
        let options = AppRuntimeOptions(
            arguments: ["LiveWallpaper"],
            environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"],
            isXCTestLoaded: false
        )

        #expect(options.shouldRestoreSavedWallpapers == false)
        #expect(options.shouldStartAutomation == false)
        #expect(options.shouldShowOnboarding == false)
    }
}

@Suite("Application lifecycle gate")
@MainActor
struct ApplicationLifecycleControllerTests {
    @Test("Queued work rechecks the lifecycle before entering")
    func queuedWorkRechecksLifecycle() async {
        let lifecycle = ApplicationLifecycleController()
        var executionCount = 0

        #expect(lifecycle.schedule(after: .milliseconds(50)) {
            executionCount += 1
        })
        #expect(lifecycle.beginTermination() == .begin)

        for _ in 0..<4 {
            await Task.yield()
        }
        #expect(executionCount == 0)
    }
}

@Suite("Menu bar playback controls")
@MainActor
struct MenuBarPlaybackControlTests {
    private func makeManager() -> ScreenManager {
        ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
    }

    private func makeScreen(installing playback: FakePlaybackController) -> Screen? {
        guard let nsScreen = NSScreen.screens.first else { return nil }
        let screen = Screen(nsScreen: nsScreen)
        screen.installRuntimeSession(playback)
        return screen
    }

    @Test("Tapping Pause during a policy suspend clears intent, and playback stays stopped when it lifts")
    func pauseTapDuringPolicySuspendStaysPaused() {
        let playback = FakePlaybackController(isPlaying: true)
        guard let screen = makeScreen(installing: playback) else {
            Issue.record("No NSScreen available for test")
            return
        }

        playback.applyPerformanceProfile(.suspended)
        #expect(!playback.isPlaying, "Policy suspend should stop visible playback")
        #expect(playback.userIntendsToPlay, "Policy suspend must not touch user intent")

        makeManager().togglePlayback(for: screen)
        #expect(!playback.userIntendsToPlay, "A tap on the Pause-labelled button kept the intent to play")
        #expect(playback.pauseCount == 1)

        playback.applyPerformanceProfile(.quality)
        #expect(!playback.isPlaying, "A wallpaper the user paused resumed when the policy suspend lifted")
    }

    /// Not two `Screen`s: `Screen.id` comes from the panel, so two on one `NSScreen`
    /// collide and a second physical display would make this vacuous on CI.
    @Test("Global toggle pauses only what is actually running")
    func globalTogglePreservesIntentOnSuspendedScreens() {
        let playing = FakePlaybackController(isPlaying: true)
        let suspended = FakePlaybackController(isPlaying: false, userIntendsToPlay: true)

        #expect(
            ScreenManager.globalToggleWantsPause([playing, suspended]),
            "One genuinely playing wallpaper makes the tap mean pause"
        )
        #expect(ScreenManager.shouldPauseOnToggle(playing))
        #expect(
            !ScreenManager.shouldPauseOnToggle(suspended),
            "A screen policy already holds down must keep its intent"
        )

        #expect(!ScreenManager.globalToggleWantsPause([suspended]))
    }
}

@Suite("WeatherReactivePolicy")
struct WeatherReactivePolicyTests {
    @Test("Global wallpaper disable suppresses both weather particle and widget demand")
    func disabledWallpapersNeverDemandWeather() {
        let overlay = WeatherOverlayConfiguration(particleEffect: .rain, weatherReactive: true)
        for widgetPlaced in [false, true] {
            #expect(!WeatherReactivePolicy.shouldMonitor(
                overlays: [overlay], weatherWidgetPlaced: widgetPlaced, wallpapersEnabled: false
            ))
            #expect(WeatherReactivePolicy.shouldMonitor(
                overlays: [overlay], weatherWidgetPlaced: widgetPlaced, wallpapersEnabled: true
            ))
        }
    }

    @Test("Turning the display's particles off beats Match local weather")
    func masterSwitchOffWinsOverWeather() {
        // `.none` is exactly what "Show on This Display" writes when it is switched off.
        #expect(WeatherReactivePolicy.resolvedParticleEffect(
            chosen: .none, weatherReactive: true, weatherEffect: .snow
        ) == .none)

        #expect(WeatherReactivePolicy.resolvedParticleEffect(
            chosen: .rain, weatherReactive: true, weatherEffect: .snow
        ) == .snow)

        #expect(WeatherReactivePolicy.resolvedParticleEffect(
            chosen: .rain, weatherReactive: false, weatherEffect: .snow
        ) == .rain)
        #expect(WeatherReactivePolicy.resolvedParticleEffect(
            chosen: .none, weatherReactive: false, weatherEffect: .snow
        ) == .none)
    }
}

@Suite("Monitoring reference counter")
struct MonitoringReferenceCounterTests {
    @Test("Monitoring stops only after every starter has stopped")
    func stopsAfterAllConsumersRelease() {
        var counter = MonitoringReferenceCounter()

        #expect(counter.start() == true)
        #expect(counter.start() == false)
        #expect(counter.stop() == false)
        #expect(counter.stop() == true)
        #expect(counter.stop() == false)
    }
}

@Suite("HTML wallpaper local file access")
@MainActor
struct HTMLWallpaperLocalFileAccessTests {
    @Test("Single HTML files grant WebKit read access to that file only")
    func singleFileReadAccessIsTheFileItself() {
        let fileURL = URL(fileURLWithPath: "/a/b/page.html")
        let root = HTMLWallpaperView.readAccessRoot(forFileURL: fileURL)

        #expect(root == fileURL)
        #expect(HTMLWallpaperView.fileURL(fileURL, isContainedIn: root))
        #expect(!HTMLWallpaperView.fileURL(URL(fileURLWithPath: "/a/b/other.html"), isContainedIn: root))
    }
}

@Suite("HTML folder URL scheme")
@MainActor
struct HTMLFolderURLSchemeTests {
    @Test("Folder scheme rejects traversal outside the granted folder")
    func rejectsTraversalOutsideGrantedFolder() throws {
        let fixture = try makeFolderFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let handler = FolderURLSchemeHandler()
        handler.folderURL = fixture.folder

        let task = CapturingURLSchemeTask(
            url: URL(string: "livewallpaper://wallpaper/%2e%2e/secret.txt")!,
            mainDocumentURL: makeTopLevelURL(handler: handler)
        )

        handler.webView(WKWebView(), start: task)

        #expect(task.failure != nil)
        #expect(task.receivedData.isEmpty)
    }

    @Test("Folder scheme rejects symlinks that resolve outside the granted folder")
    func rejectsSymlinkEscapes() throws {
        let fixture = try makeFolderFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let symlink = fixture.folder.appendingPathComponent("linked-secret.txt")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: fixture.secret)
        let handler = FolderURLSchemeHandler()
        handler.folderURL = fixture.folder

        let task = CapturingURLSchemeTask(
            url: URL(string: "livewallpaper://wallpaper/linked-secret.txt")!,
            mainDocumentURL: makeTopLevelURL(handler: handler)
        )

        handler.webView(WKWebView(), start: task)

        #expect(task.failure != nil)
        #expect(task.receivedData.isEmpty)
    }

    @Test("Folder scheme sends large assets in bounded chunks")
    func sendsLargeAssetsInBoundedChunks() async throws {
        let fixture = try makeFolderFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let largeFile = fixture.folder.appendingPathComponent("large.bin")
        let payload = Data(repeating: 0xA5, count: 200 * 1024)
        try payload.write(to: largeFile)
        let handler = FolderURLSchemeHandler()
        handler.folderURL = fixture.folder

        let task = CapturingURLSchemeTask(
            url: URL(string: "livewallpaper://wallpaper/large.bin")!,
            mainDocumentURL: makeTopLevelURL(handler: handler)
        )

        handler.webView(WKWebView(), start: task)

        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while task.didFinishCallCount == 0, task.failure == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(task.failure == nil)
        #expect(task.didFinishCallCount == 1)
        #expect(task.receivedData.count > 1)
        #expect(task.receivedData.allSatisfy { $0.count <= 64 * 1024 })
        #expect(task.receivedData.reduce(0) { $0 + $1.count } == payload.count)
    }

    private func makeTopLevelURL(handler: FolderURLSchemeHandler) -> URL {
        let nonce = handler.currentSessionNonce ?? ""
        return URL(string: "livewallpaper://wallpaper/index.html?n=\(nonce)")!
    }

    private func makeFolderFixture() throws -> (root: URL, folder: URL, secret: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveWallpaperSchemeTests-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let secret = root.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: secret)
        return (root, folder, secret)
    }
}

@Suite("HTML navigation policy")
struct HTMLNavigationPolicyTests {
    @Test("Only HTTP and HTTPS links may be opened externally")
    func externalOpeningIsRestrictedToHTTPAndHTTPS() {
        #expect(HTMLWallpaperView.isAllowedRemoteURL(URL(string: "https://example.com")!))
        #expect(HTMLWallpaperView.isAllowedRemoteURL(URL(string: "http://example.com")!))
        #expect(!HTMLWallpaperView.isAllowedRemoteURL(URL(string: "file:///etc/passwd")!))
        #expect(!HTMLWallpaperView.isAllowedRemoteURL(URL(string: "javascript:alert(1)")!))
        #expect(!HTMLWallpaperView.isAllowedRemoteURL(URL(string: "livewallpaper://wallpaper/index.html")!))
    }
}

@Suite("HTML wallpaper mouse interaction")
@MainActor
struct HTMLWallpaperMouseInteractionTests {
    @Test("Passive HTML wallpapers keep mouse events passing through")
    func passiveHTMLWallpapersKeepMouseEventsPassingThrough() {
        let session = AmbientWallpaperSessionBuilder().makeHTMLSession(
            source: .inline("<html><body></body></html>"),
            config: HTMLConfig(allowMouseInteraction: false),
            frame: CGRect(x: 0, y: 0, width: 16, height: 16)
        )
        defer { session.cleanup() }

        #expect(session.wallpaperWindow?.ignoresMouseEvents == true)
        #expect((session.wallpaperWindow?.level.rawValue ?? 0) == CGWindowLevelForKey(.desktopWindow) - 1)
    }
}

private final class CapturingURLSchemeTask: NSObject, WKURLSchemeTask, @unchecked Sendable {
    let request: URLRequest
    private(set) var responses: [URLResponse] = []
    private(set) var receivedData: [Data] = []
    private(set) var didFinishCallCount = 0
    private(set) var failure: Error?

    init(url: URL, mainDocumentURL: URL? = nil) {
        var request = URLRequest(url: url)
        request.mainDocumentURL = mainDocumentURL
        self.request = request
    }

    func didReceive(_ response: URLResponse) {
        responses.append(response)
    }

    func didReceive(_ data: Data) {
        receivedData.append(data)
    }

    func didFinish() {
        didFinishCallCount += 1
    }

    func didFailWithError(_ error: any Error) {
        failure = error
    }
}

@Suite("WallpaperAutomationCoordinator")
@MainActor
struct WallpaperAutomationCoordinatorTests {
    @Test("Universal queue navigation reaches the product restore path for every wallpaper type")
    func universalQueueRoutesAllTypes() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let entries = [
            WallpaperQueueEntry(title: "Video", content: .video(bookmarkData: Data([1]))),
            WallpaperQueueEntry(title: "Web", content: .html(source: .inline("hello"), config: .default)),
            WallpaperQueueEntry(title: "Scene", content: .scene(SceneDescriptor(workshopID: "42", cacheRelativePath: "wpe-cache/42", entryFile: "scene.json", capabilityTier: .imageOnly))),
        ]
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: entries[0].content, fitMode: .aspectFit)
        initial.wallpaperQueue = entries
        initial.playlistRotationMinutes = 1
        let persistence = AutomationTestConfigurationPersistence([initial])
        let store = WallpaperConfigurationStore(persistence: persistence)
        var restored: [WallpaperContent] = []
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) },
            restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, _, intended in
                guard intended() else { return .cancelled }
                restored.append(proposed.activeWallpaper)
                store.save(proposed)
                return .ready
            }, libraryEntryAvailable: { _ in true }
        )
        for forward in [true, true, true, false] {
            if forward {
                orchestrator.advancePlaylist(for: screen)
            } else {
                orchestrator.regressPlaylist(for: screen)
            }
            for _ in 0 ..< 50 {
                await Task.yield()
            }
        }
        #expect(restored == [entries[1].content, entries[2].content, entries[0].content, entries[2].content])
        #expect(store.get(for: screen.id)?.fitMode == .aspectFit)
        #expect(try WallpaperAutomationCoordinator.hasDemand(#require(store.get(for: screen.id))))
        orchestrator.replaceWallpaperQueue([entries[2], entries[0], entries[1]], for: screen)
        #expect(store.get(for: screen.id)?.playlistCursorIndex == 0)
        orchestrator.suspendForUserAbsence()
        orchestrator.advancePlaylist(for: screen)
        #expect(restored.count == 4)
    }

    @Test("Library shuffle follows live membership, skips missing sources and preserves the curated queue")
    func libraryShuffleUsesLiveMembership() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let first = WallpaperQueueEntry(id: "first", title: "First", content: .html(source: .inline("first"), config: .default))
        let second = WallpaperQueueEntry(id: "second", title: "Second", content: .html(source: .inline("second"), config: .default))
        let missing = WallpaperQueueEntry(id: "missing", title: "Missing", content: .video(bookmarkData: Data([99])))
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: first.content, fitMode: .aspectFit)
        initial.wallpaperMode = .libraryShuffle
        initial.wallpaperQueue = [first]
        initial.playlistRotationMinutes = 120
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([initial]))
        let entries = OSAllocatedUnfairLock<[WallpaperQueueEntry]>(initialState: [first, second, missing])
        let liveEntries: @MainActor () -> [LibraryShuffleCandidate] = { entries.withLock { $0 }.map(LibraryShuffleCandidate.init) }
        var restored: [WallpaperContent] = []
        var marks: [AutomaticSwitchMark.Source] = []
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) },
            restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, source, intended in
                guard intended() else { return .cancelled }
                restored.append(proposed.activeWallpaper)
                if let source {
                    marks.append(source)
                }
                store.save(proposed)
                return .ready
            },
            libraryEntries: liveEntries, libraryEntryAvailable: { $0.id != "missing" }
        )
        orchestrator.advanceLibraryShuffle(for: screen)
        for _ in 0 ..< 50 where restored.isEmpty {
            await Task.yield()
        }
        #expect(restored == [second.content])
        let third = WallpaperQueueEntry(id: "third", title: "Third", content: .html(source: .inline("third"), config: .default))
        entries.withLock { $0 = [second, third, missing] }
        orchestrator.advanceLibraryShuffle(for: screen)
        for _ in 0 ..< 50 where restored.count < 2 {
            await Task.yield()
        }
        #expect(restored == [second.content, third.content])
        #expect(marks == [.libraryShuffle, .libraryShuffle])
        let saved = try #require(store.get(for: screen.id))
        expectCuratedQueuePreserved(saved, first: first)
        entries.withLock { $0 = [third, missing] }
        orchestrator.advanceLibraryShuffle(for: screen)
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(restored.count == 2)
        entries.withLock { $0 = [first] }
        await expectSuspendedLibraryShuffleDoesNotRestore(orchestrator, screen: screen) { restored.count }
    }

    private func expectSuspendedLibraryShuffleDoesNotRestore(
        _ orchestrator: WallpaperAutomationOrchestrator, screen: Screen, restoredCount: () -> Int
    ) async {
        orchestrator.advanceLibraryShuffle(for: screen)
        orchestrator.suspendForUserAbsence()
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(restoredCount() == 2)
    }

    private func expectCuratedQueuePreserved(_ saved: ScreenConfiguration, first: WallpaperQueueEntry) {
        let expectedQueue: [WallpaperQueueEntry] = [first]
        #expect(saved.wallpaperQueue == expectedQueue)
        #expect(saved.playlistRotationMinutes == 120)
        #expect(saved.fitMode == .aspectFit)
    }

    @Test("A failed automation entry gets exactly one retry, is marked and is skipped on later rotations")
    func automationRetryAndSkip() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let entries = ["current", "bad", "good"].map {
            WallpaperQueueEntry(id: $0, title: $0, content: .html(source: .inline($0), config: .default))
        }
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: entries[0].content)
        initial.wallpaperQueue = entries
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([initial]))
        var attempts: [String] = []
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) }, restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, _, intended in
                guard intended() else { return .cancelled }
                let id = proposed.activeWallpaper.htmlSource == .inline("bad") ? "bad" : "good"
                attempts.append(id)
                if id == "bad" {
                    return .failed
                }
                store.save(proposed)
                return .ready
            }, libraryEntryAvailable: { _ in true }
        )
        orchestrator.advancePlaylist(for: screen)
        for _ in 0 ..< 100 where attempts.count < 3 {
            await Task.yield()
        }
        #expect(attempts == ["bad", "bad", "good"])
        let marked = try #require(store.get(for: screen.id))
        #expect(marked.automationFailures["bad"]?.entry == entries[1])
        #expect(marked.playlistCursorIndex == 2)
        var reset = marked
        reset.activeWallpaper = entries[0].content
        reset.playlistCursorIndex = 0
        store.save(reset)
        orchestrator.advancePlaylist(for: screen)
        for _ in 0 ..< 100 where attempts.count < 4 {
            await Task.yield()
        }
        #expect(attempts == ["bad", "bad", "good", "good"])
        reset.automationFailures = [:]
        store.save(reset)
        orchestrator.advancePlaylist(for: screen)
        for _ in 0 ..< 100 where attempts.count < 7 {
            await Task.yield()
        }
        #expect(attempts.suffix(3) == ["bad", "bad", "good"])
        orchestrator.stopMonitoring()
    }

    @Test("A missing source on an offline volume is skipped this round without being recorded", arguments: [true, false])
    func automationSkipsOfflineVolumeWithoutRecording(volumeUnavailable: Bool) async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let badBookmark = Data("bad".utf8)
        let entries = [
            WallpaperQueueEntry(id: "current", title: "current", content: .html(source: .inline("current"), config: .default)),
            WallpaperQueueEntry(id: "bad", title: "bad", content: .video(bookmarkData: badBookmark)),
            WallpaperQueueEntry(id: "good", title: "good", content: .html(source: .inline("good"), config: .default)),
        ]
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: entries[0].content)
        initial.wallpaperQueue = entries
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([initial]))
        var checkedBookmarks: [Data] = []
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) }, restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, _, intended in
                guard intended() else { return .cancelled }
                store.save(proposed)
                return .ready
            },
            libraryEntryAvailable: { $0.id != "bad" },
            bookmarkVolumeUnavailable: { data in
                checkedBookmarks.append(data)
                return volumeUnavailable
            }
        )
        orchestrator.advancePlaylist(for: screen)
        for _ in 0 ..< 200 where store.get(for: screen.id)?.activeWallpaper != entries[2].content {
            await Task.yield()
        }
        let result = try #require(store.get(for: screen.id))
        #expect(result.activeWallpaper == entries[2].content)
        #expect(checkedBookmarks == [badBookmark])
        #expect(result.automationFailures["bad"]?.reason == (volumeUnavailable ? nil : .sourceMissing))
        orchestrator.stopMonitoring()
    }

    @Test("A successful retry is not marked, and cancelling a pending load never marks or retries it")
    func automationRetrySuccessAndCancellation() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let entry = WallpaperQueueEntry(id: "next", title: "Next", content: .html(source: .inline("next"), config: .default))
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("current"), config: .default))
        initial.wallpaperMode = .libraryShuffle
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([initial]))
        var attempts = 0
        var pending: CheckedContinuation<WallpaperPreparationResult, Never>?
        let hold = OSAllocatedUnfairLock(initialState: false)
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) }, restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, _, intended in
                attempts += 1
                if hold.withLock({ $0 }) {
                    return await withCheckedContinuation { pending = $0 }
                }
                if attempts == 1 {
                    return .failed
                }
                guard intended() else { return .cancelled }
                store.save(proposed)
                return .ready
            }, libraryEntries: { [LibraryShuffleCandidate(entry)] }, libraryEntryAvailable: { _ in true }
        )
        orchestrator.advanceLibraryShuffle(for: screen)
        for _ in 0 ..< 100 where attempts < 2 {
            await Task.yield()
        }
        #expect(attempts == 2)
        #expect(store.get(for: screen.id)?.automationFailures.isEmpty == true)
        store.save(initial)
        hold.withLock { $0 = true }
        orchestrator.advanceLibraryShuffle(for: screen)
        for _ in 0 ..< 100 where pending == nil {
            await Task.yield()
        }
        #expect(pending != nil)
        orchestrator.suspendForUserAbsence()
        pending?.resume(returning: .cancelled)
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(attempts == 3)
        #expect(store.get(for: screen.id)?.automationFailures.isEmpty == true)
        #expect(store.get(for: screen.id)?.activeWallpaper == initial.activeWallpaper)
    }

    @Test("Monitoring stays dormant when no screen has automation demand")
    func noDemandDoesNotCreatePeriodicTask() {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }

        let screen = Screen(nsScreen: nsScreen)
        let coordinator = WallpaperAutomationCoordinator()

        coordinator.start(
            screenProvider: { [screen] },
            configurationProvider: { _ in nil },
            scheduleHandler: { _ in },
            playlistHandler: { _ in }
        )

        #expect(!coordinator.hasActiveTaskForTesting)
    }

    private static let dayPage = WallpaperQueueEntry(title: "Day", content: .html(source: .inline("day"), config: .default))
    private static let eveningPage = WallpaperQueueEntry(title: "Evening", content: .html(source: .inline("evening"), config: .default))
    private static let fallbackVideo = WallpaperQueueEntry(title: "Fallback", content: .video(bookmarkData: Data([9])))

    private static func plannedConfiguration(for screen: Screen) -> ScreenConfiguration {
        var config = ScreenConfiguration(screenID: screen.id, wallpaper: fallbackVideo.content)
        config.wallpaperMode = .schedule
        config.scheduleFallback = fallbackVideo
        config.scheduleSlots = [
            ScheduleSlot(startHour: 12, endHour: 18, label: "Day", wallpaper: dayPage),
            ScheduleSlot(startHour: 18, endHour: 22, label: "Evening", wallpaper: eveningPage),
        ]
        return config
    }

    private static func scheduleOrchestrator(
        store: WallpaperConfigurationStore,
        screen: Screen,
        clock: @escaping @MainActor () -> Date,
        bump: @escaping @MainActor (CGDirectDisplayID) -> Int = { _ in 0 },
        note: @escaping @MainActor (Screen, AutomaticSwitchMark.Source) -> Void = { _, _ in },
        restore: @escaping @MainActor (Screen, ScreenConfiguration) -> Void
    ) -> WallpaperAutomationOrchestrator {
        WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) }, restoreProposedConfiguration: restore,
            bumpTransition: bump, isCurrentTransition: { _, _ in true }, now: clock,
            prepareAutomation: { screen, proposed, source, intended in
                guard intended() else { return .cancelled }
                if let source {
                    note(screen, source)
                }
                restore(screen, proposed)
                return .ready
            }, libraryEntryAvailable: { _ in true }
        )
    }

    /// Automatic switches run on the orchestrator's selection task.
    private static func settle() async {
        for _ in 0 ..< 50 {
            await Task.yield()
        }
    }

    private static func pickByHand(on screen: Screen, in store: WallpaperConfigurationStore) throws {
        var picked = try #require(store.get(for: screen.id))
        picked.activeWallpaper = .html(source: .inline("picked"), config: .default)
        store.save(picked)
    }

    @Test("A hand-picked wallpaper holds until the next slot starts, and a failed apply is not retried within its slot")
    func manualPickHoldsUntilNextSlot() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([Self.plannedConfiguration(for: screen)]))
        var clock = automationTime(12, 0, 30)
        var restored: [WallpaperContent] = []
        let orchestrator = Self.scheduleOrchestrator(store: store, screen: screen, clock: { clock }, restore: { _, config in
            restored.append(config.activeWallpaper)
            store.save(config)
        })

        orchestrator.checkAndApplySchedule(for: screen)
        await Self.settle()
        #expect(restored == [Self.dayPage.content])
        try Self.pickByHand(on: screen, in: store)
        clock = automationTime(13, 5)
        orchestrator.checkAndApplySchedule(for: screen)
        await Self.settle()
        #expect(restored.count == 1)
        #expect(try SchedulePolicy.pausedUntil(for: #require(store.get(for: screen.id)), now: clock, calendar: .current) == automationTime(18))

        clock = automationTime(18, 0, 30)
        orchestrator.checkAndApplySchedule(for: screen)
        await Self.settle()
        #expect(restored.last == Self.eveningPage.content)
        #expect(try SchedulePolicy.pausedUntil(for: #require(store.get(for: screen.id)), now: clock, calendar: .current) == nil)

        let failing = Self.scheduleOrchestrator(store: store, screen: screen, clock: { clock }, restore: { _, config in
            restored.append(config.activeWallpaper)
        })
        clock = automationTime(22, 0, 30)
        failing.checkAndApplySchedule(for: screen)
        await Self.settle()
        clock = automationTime(22, 1, 30)
        failing.checkAndApplySchedule(for: screen)
        await Self.settle()
        #expect(restored.count == 3)
    }

    @Test("A hold survives a relaunch, and a check while the user is away leaves the slot unsettled")
    func pauseSurvivesRelaunchAndAbsence() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([Self.plannedConfiguration(for: screen)]))
        var clock = automationTime(12, 0, 30)
        let first = Self.scheduleOrchestrator(store: store, screen: screen, clock: { clock }, restore: { _, config in store.save(config) })
        first.checkAndApplySchedule(for: screen)
        await Self.settle()
        try Self.pickByHand(on: screen, in: store)

        clock = automationTime(14)
        var restored: [WallpaperContent] = []
        let relaunched = Self.scheduleOrchestrator(store: store, screen: screen, clock: { clock }, restore: { _, config in
            restored.append(config.activeWallpaper)
            store.save(config)
        })
        relaunched.startMonitoring()
        await Self.settle()
        #expect(restored.isEmpty)

        relaunched.suspendForUserAbsence()
        clock = automationTime(18, 0, 30)
        let settled = store.get(for: screen.id)?.scheduleSettledUntil
        relaunched.checkAndApplySchedule(for: screen)
        #expect(store.get(for: screen.id)?.scheduleSettledUntil == settled)
        relaunched.resumeAfterUserAbsence()
        await Self.settle()
        relaunched.stopMonitoring()
        #expect(restored == [Self.eveningPage.content])
    }

    @Test("A hand-picked page holds through an old video-only slot", .timeLimit(.minutes(1)))
    func legacyVideoSlotKeepsManualWeb() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("schedule-legacy-\(UUID().uuidString).mp4")
        try Data([0x00, 0x01]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        var config = ScreenConfiguration(screenID: screen.id, videoBookmarkData: Data([0x01]))
        config.wallpaperMode = .schedule
        config.scheduleSlots = [ScheduleSlot(startHour: 6, endHour: 12, videoBookmarkData: bookmark, label: "Morning")]
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([config]))
        var clock = automationTime(6, 0, 30)
        var transitions = 0
        var commits = 0
        let orchestrator = Self.scheduleOrchestrator(
            store: store, screen: screen, clock: { clock },
            bump: { _ in
                transitions += 1
                return transitions
            },
            restore: { _, proposed in
                store.save(proposed)
                commits += 1
            }
        )

        orchestrator.checkAndApplySchedule(for: screen)
        for _ in 0 ..< 50 where commits == 0 {
            await Task.yield()
        }
        #expect(commits == 1)
        try Self.pickByHand(on: screen, in: store)
        clock = automationTime(8)
        orchestrator.checkAndApplySchedule(for: screen)
        await Self.settle()
        #expect(transitions == 1)
    }

    @Test("Both save paths claim an unsettled slot for a hand-picked wallpaper")
    func bothSaveFunnelsClaimUnsettledSlot() throws {
        let screen = Screen(nsScreen: AutomationTestNSScreen(displayID: 0xA170_0001))
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        defer { manager.clearWallpaperForScreen(screen) }
        let planned = WallpaperQueueEntry(title: "Planned", content: .html(source: .inline("planned"), config: .default))
        var unsettled = ScreenConfiguration(screenID: screen.id, wallpaper: planned.content)
        unsettled.wallpaperMode = .schedule
        unsettled.scheduleSlots = [ScheduleSlot(startHour: 0, endHour: 24, label: "All day", wallpaper: planned)]
        unsettled.scheduleSettledUntil = Date(timeIntervalSinceNow: -3600)
        var picked = unsettled

        picked.activeWallpaper = .html(source: .inline("picked"), config: .default)
        manager.configurationStore.save(unsettled)
        manager.saveConfiguration(picked)
        let viaManager = try #require(manager.configurationStore.get(for: screen.id)?.scheduleSettledUntil)

        picked.activeWallpaper = .video(bookmarkData: Data([7]))
        manager.configurationStore.save(unsettled)
        manager.playbackCoordinator.save(picked)
        let viaPlayback = try #require(manager.configurationStore.get(for: screen.id)?.scheduleSettledUntil)

        for settled in [viaManager, viaPlayback] {
            #expect(settled > Date() && settled <= Date(timeIntervalSinceNow: 86400))
        }
    }

    @Test("A preview overtaken by an automatic switch is not put back on Cancel")
    func cancelAfterAutomaticSwitchKeepsTheSwitch() {
        let screen = Screen(nsScreen: AutomationTestNSScreen(displayID: 0xA170_0003))
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        manager.wallpapersGloballyEnabled = false
        defer { manager.clearWallpaperForScreen(screen) }
        manager.configurationStore.save(ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([7]))))
        let trial = WallpaperQueueEntry(title: "Q", content: .html(source: .inline("Q"), config: .default))
        var shownBeforeTrial: ScreenConfiguration?
        var preview: (entryID: WallpaperQueueEntry.ID, switchSerial: Int?)? = (trial.id, manager.automaticSwitchMark(for: screen.displayFingerprint)?.serial)
        WallpaperAutomationSheet.startTrial(trial, shownBeforeTrial: &shownBeforeTrial, manager: manager, screen: screen)

        let switched = ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([8])))
        manager.configurationStore.save(switched)
        manager.noteAutomaticSwitch(on: screen, source: .schedule)
        WallpaperAutomationSheet.endTrialIfSwitched(
            &preview, shownBeforeTrial: &shownBeforeTrial, currentSerial: manager.automaticSwitchMark(for: screen.displayFingerprint)?.serial
        )
        WallpaperAutomationSheet.cancelTrial(restoring: shownBeforeTrial, manager: manager, screen: screen)

        #expect(preview == nil)
        #expect(manager.getConfiguration(for: screen)?.activeWallpaper == switched.activeWallpaper, "Cancel put back what was showing before the automatic switch")
    }

    @Test("Removing the playing row plays the row that takes its place; removing another row leaves the display alone")
    func removingPlayingRowPlaysItsSuccessor() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let rows = ["A", "B", "C"].map { WallpaperQueueEntry(id: $0, title: $0, content: .html(source: .inline($0), config: .default)) }
        func run(saving queue: [WallpaperQueueEntry]) async -> (restored: [WallpaperContent], cursor: Int?) {
            var config = ScreenConfiguration(screenID: screen.id, wallpaper: rows[0].content)
            config.wallpaperQueue = rows
            config.playlistCursorIndex = 0
            let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([config]))
            var restored: [WallpaperContent] = []
            let orchestrator = Self.scheduleOrchestrator(store: store, screen: screen, clock: { automationTime(12) }, restore: { _, proposed in
                restored.append(proposed.activeWallpaper)
                store.save(proposed)
            })
            orchestrator.updateAutomation(queue: queue, slots: [], mode: .playlist, rotationMinutes: nil, shuffle: false, for: screen)
            await Self.settle()
            return (restored, store.get(for: screen.id)?.playlistCursorIndex)
        }

        let removedPlaying = await run(saving: [rows[1], rows[2]])
        #expect(removedPlaying.restored == [rows[1].content], "the removed row kept playing")
        #expect(removedPlaying.cursor == 0)
        let removedOther = await run(saving: [rows[0], rows[2]])
        #expect(removedOther.restored.isEmpty, "removing a row that was not playing changed the display")
        #expect(removedOther.cursor == 0)
    }

    @Test("Without a picked fallback, an old video-only plan still falls back to its primary video")
    func legacyPlanFallsBackToPrimaryVideo() throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let primary = Data([0x01])
        let slotVideo = Data([0x02])
        var config = ScreenConfiguration(screenID: screen.id, videoBookmarkData: primary)
        config.wallpaperMode = .schedule
        config.scheduleSlots = [ScheduleSlot(startHour: 6, endHour: 12, videoBookmarkData: slotVideo, label: "Morning")]
        config.activeWallpaper = .video(bookmarkData: slotVideo)
        let slots = try #require(config.scheduleSlots)
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([config]))
        let orchestrator = Self.scheduleOrchestrator(store: store, screen: screen, clock: { automationTime(10) }, restore: { _, proposed in
            store.save(proposed)
        })

        orchestrator.updateAutomation(queue: [], slots: slots, mode: .schedule, rotationMinutes: nil, shuffle: false, for: screen)

        #expect(store.get(for: screen.id)?.scheduleFallback?.content == .video(bookmarkData: primary))
    }

    private static let morningAndAfternoon = [
        ScheduleSlot(startHour: 6, endHour: 12, label: "Morning"), ScheduleSlot(startHour: 12, endHour: 18, label: "Afternoon"),
    ]

    @Test("A drag onto another slot's hours is dropped; a drag into free hours moves the slot")
    func retimingRejectsOverlaps() throws {
        let slots = Self.morningAndAfternoon
        #expect(WallpaperAutomationSheet.retimed(slots, id: slots[1].id, start: 600, end: 960) == nil, "an overlapping drag was kept")
        let moved = try #require(WallpaperAutomationSheet.retimed(slots, id: slots[1].id, start: 780, end: 1140))
        #expect(moved.map { [$0.startMinute, $0.endMinute] } == [[360, 720], [780, 1140]])
    }

    @Test("A slot starting on the half hour stays off until its start minute, then takes the display")
    func halfHourSlotSwitchesAtItsMinute() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        var config = ScreenConfiguration(screenID: screen.id, wallpaper: Self.fallbackVideo.content)
        config.wallpaperMode = .schedule
        config.scheduleFallback = Self.fallbackVideo
        config.scheduleSlots = [ScheduleSlot(startMinute: 450, endMinute: 720, label: "Day", wallpaper: Self.dayPage)]
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([config]))
        var clock = automationTime(7, 29)
        var restored: [WallpaperContent] = []
        let orchestrator = Self.scheduleOrchestrator(store: store, screen: screen, clock: { clock }, restore: { _, proposed in
            restored.append(proposed.activeWallpaper)
            store.save(proposed)
        })

        orchestrator.checkAndApplySchedule(for: screen, force: true)
        await Self.settle()
        #expect(restored.isEmpty, "the slot took the display a minute before it starts")
        clock = automationTime(7, 30)
        orchestrator.checkAndApplySchedule(for: screen, force: true)
        await Self.settle()
        #expect(restored == [Self.dayPage.content])
    }
}

@Suite("Wallpaper automation absence")
@MainActor
struct WallpaperAutomationAbsenceTests {
    @Test("User absence cancels suspended validation before preparation or commit")
    func absenceCancelsSuspendedValidation() async throws {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for automation absence test")
            return
        }

        let screen = Screen(nsScreen: nsScreen)
        let targetURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("automation-absence-\(UUID().uuidString).mp4")
        try Data([0x00, 0x01]).write(to: targetURL)
        defer { try? FileManager.default.removeItem(at: targetURL) }
        let targetBookmark = try targetURL.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        var configuration = ScreenConfiguration(
            screenID: screen.id,
            videoBookmarkData: Data([0x01])
        )
        configuration.wallpaperMode = .playlist
        configuration.playlistBookmarks = [targetBookmark]
        configuration.playlistRotationMinutes = 1
        let persistence = AutomationTestConfigurationPersistence([configuration])
        let store = WallpaperConfigurationStore(persistence: persistence)
        _ = store.loadAll()
        let loader = FakePlayableVideoLoader(suspendsValidation: true)

        var transitionGeneration = 0
        var preparationCount = 0
        var commitCount = 0
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store,
            automationCoordinator: WallpaperAutomationCoordinator(),
            screensProvider: { [screen] },
            saveConfiguration: { _ in },
            restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in
                transitionGeneration += 1
                return transitionGeneration
            },
            isCurrentTransition: { generation, _ in
                generation == transitionGeneration
            },
            prepareAutomation: { _, _, _, intended in
                preparationCount += 1
                guard intended() else { return .cancelled }
                commitCount += 1
                return .ready
            },
            libraryEntryAvailable: { _ in
                do {
                    try await loader.validatePlayableVideo(at: targetURL)
                    return true
                } catch {
                    return false
                }
            }
        )

        orchestrator.advancePlaylist(for: screen)
        for _ in 0..<50 where await loader.pendingValidationCount == 0 {
            await Task.yield()
        }
        #expect(await loader.pendingValidationCount == 1)

        orchestrator.suspendForUserAbsence()
        await loader.resumeAllValidations()
        for _ in 0..<20 {
            await Task.yield()
        }

        #expect(await loader.completedValidationCount == 0)
        #expect(preparationCount == 0)
        #expect(commitCount == 0)
        #expect(transitionGeneration == 2)
    }

    @Test("Rotation countdown freezes while the user is away and resumes from the remaining time", .timeLimit(.minutes(1)))
    func absenceFreezesRotationCountdown() async throws {
        let rotations = try await Self.rotationsAfterRestart(absent: true)
        #expect(rotations == [0, 1, 1], "absence time counted toward the countdown, or the elapsed time before absence was lost")
    }

    /// 30-minute playlist ticked at 0 and 18 min, then stopped and restarted 300 min later.
    /// Returns cumulative rotations at restart+9, restart+13 and restart+31 min.
    private static func rotationsAfterRestart(absent: Bool) async throws -> [Int] {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let entries = [
            WallpaperQueueEntry(title: "A", content: .video(bookmarkData: Data([1]))),
            WallpaperQueueEntry(title: "B", content: .video(bookmarkData: Data([2]))),
        ]
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: entries[0].content)
        initial.wallpaperQueue = entries
        initial.playlistRotationMinutes = 30
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([initial]))
        _ = store.loadAll()
        let streams = [AsyncStream<Date>.makeStream(), AsyncStream<Date>.makeStream()]
        var tasksStarted = 0
        let coordinator = WallpaperAutomationCoordinator(tickStreamFactory: {
            defer { tasksStarted += 1 }
            return streams[tasksStarted].stream
        })
        let t0 = Date(timeIntervalSince1970: 1000)
        var clock = t0
        var rotations = 0
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: coordinator, screensProvider: { [screen] },
            saveConfiguration: { store.save($0) }, restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true }, now: { clock },
            prepareAutomation: { _, proposed, _, intended in
                guard intended() else { return .cancelled }
                rotations += 1
                store.save(proposed)
                return .ready
            }, libraryEntryAvailable: { _ in true }
        )
        func tick(_ stream: Int, atMinute minute: Double) async {
            clock = t0.addingTimeInterval(minute * 60)
            streams[stream].continuation.yield(clock)
            while coordinator.currentTime != clock {
                await Task.yield()
            }
            for _ in 0 ..< 50 {
                await Task.yield()
            }
        }

        orchestrator.startMonitoring()
        defer { orchestrator.stopMonitoring() }
        await tick(0, atMinute: 0)
        await tick(0, atMinute: 18)
        #expect(rotations == 0)
        if absent {
            orchestrator.suspendForUserAbsence()
            // Wake refreshes screens before the absence ends.
            orchestrator.refreshMonitoringIfActive()
            orchestrator.resumeAfterUserAbsence()
        } else {
            orchestrator.stopMonitoring()
            orchestrator.startMonitoring()
        }
        var counts: [Int] = []
        await tick(1, atMinute: 318)
        for minute in [327.0, 331, 349] {
            await tick(1, atMinute: minute)
            counts.append(rotations)
        }
        return counts
    }
}

private func automationTime(day: Int = 15, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
    Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute, second: second))!
}

private final class AutomationTestNSScreen: NSScreen {
    let displayID: UInt32

    init(displayID: UInt32) {
        self.displayID = displayID
        super.init()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        "Automation test"
    }
}

@MainActor
private final class AutomationTestConfigurationPersistence: ScreenConfigurationPersisting {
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

@Suite("WallpaperVideoPlayer startup policy")
@MainActor
struct WallpaperVideoPlayerStartupPolicyTests {
    @Test("Wallpaper playback does not keep the display awake")
    func wallpaperPlaybackDisablesDisplaySleepPrevention() throws {
        let source = try RepositoryRoot.source("LiveWallpaper/Runtime/Video/WallpaperVideoPlayer.swift")

        #expect(source.contains("preventsDisplaySleepDuringVideoPlayback = false"))
    }

    @Test("Pause before AVPlayer readiness suppresses ready-time autoplay")
    func pauseBeforeReadinessSuppressesAutoplay() {
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/missing.mov"),
            frame: CGRect(x: 0, y: 0, width: 16, height: 16),
            loadImmediately: false
        )

        #expect(player.shouldAutoplayWhenReady)

        player.pause()
        #expect(!player.shouldAutoplayWhenReady)

        player.play()
        #expect(player.shouldAutoplayWhenReady)
    }

    @Test("Frame-rate limit requested before AVPlayer item exists is retained")
    func frameRateLimitBeforeItemReadinessIsRetained() {
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/missing.mov"),
            frame: CGRect(x: 0, y: 0, width: 16, height: 16),
            loadImmediately: false
        )

        player.setFrameRateLimit(30)

        #expect(player.requestedFrameRateLimit == 30)
    }

    @Test("The current scene detail consumes a bounded first-frame image without retaining an animated preview")
    func sceneDetailPreviewFallbackDoesNotRetainAnimatedPreviewState() async throws {
        #if !LITE_BUILD
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scene-static-consumer-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = NSMutableData()
        let gif = try #require(CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, 2, nil))
        for color in [CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 0, blue: 1, alpha: 1)] {
            let context = try #require(CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
            try CGImageDestinationAddImage(gif, #require(context.makeImage()),
                                           [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]] as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(gif))
        let previewURL = directory.appendingPathComponent("preview.gif")
        try (data as Data).write(to: previewURL)
        let input = try #require(CGImageSourceCreateWithData(data, nil))
        #expect(CGImageSourceGetCount(input) == 2)
        let origin = try WPEOrigin(workshopID: "static-fixture", title: "Static fixture", originalType: .scene,
                                   sourceFolderBookmark: directory.bookmarkData(options: .withSecurityScope),
                                   cacheRelativePath: nil, previewFileName: "preview.gif")
        let image = try #require(await ShelfThumbnailCache.Sources().scene(origin, CGSize(width: 32, height: 32)))
        #expect(image.width == 32 && image.height == 16)
        let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        pixel.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(pixel.data).assumingMemoryBound(to: UInt8.self)
        #expect(bytes[0] > 240 && bytes[2] < 10, "The static consumer returned an animated later frame instead of the red first frame")
        #endif
    }

}

@MainActor
private final class FakePlaybackController: WallpaperPlaybackControllable {
    var isPlaying: Bool
    private(set) var userIntendsToPlay: Bool
    var playCount = 0
    var pauseCount = 0

    private var policyAllowsPlayback: Bool

    init(isPlaying: Bool, userIntendsToPlay: Bool? = nil, policyAllowsPlayback: Bool? = nil) {
        self.isPlaying = isPlaying
        self.userIntendsToPlay = userIntendsToPlay ?? isPlaying
        // Default: policy is not suppressing — `isPlaying: false` alone means the user
        // paused; only intends-to-play-but-not-playing is a policy suspend.
        self.policyAllowsPlayback = policyAllowsPlayback ?? (isPlaying || !(userIntendsToPlay ?? isPlaying))
    }

    var wallpaperType: WallpaperType { .video }
    /// Mirrors `VideoWallpaperSession`'s own three-way: wanting to play without
    /// playing is policy holding it down, never a user pause. Reporting
    /// `.notConfigured` here made `hasControllableWallpaperSessions` false, so
    /// the global toggle returned before doing anything and any test of it
    /// passed vacuously.
    var summary: WallpaperSessionSummary {
        WallpaperSessionSummary(
            wallpaperType: .video,
            activity: isPlaying ? .active : (userIntendsToPlay ? .policySuspended : .paused),
            supportsPlaybackControl: true,
            subtitle: "Fake"
        )
    }
    var videoPlayer: WallpaperVideoPlayer? { nil }
    var wallpaperWindow: NSWindow? { nil }

    func show() {}
    func applyPerformanceProfile(_ profile: WallpaperPerformanceProfile) {
        policyAllowsPlayback = profile == .quality
        isPlaying = userIntendsToPlay && policyAllowsPlayback
    }
    func updateFrame(to frame: CGRect) {}
    func cleanup() {}

    func prepareForDisplay(timeout: Duration) async -> WallpaperPreparationResult {
        await WallpaperPreparationWaiter.wait(timeout: timeout) { nil }
    }

    func play() {
        playCount += 1
        userIntendsToPlay = true
        isPlaying = policyAllowsPlayback
    }

    func pause() {
        pauseCount += 1
        userIntendsToPlay = false
        isPlaying = false
    }
}

@Suite("WallpaperPolicyEngine")
struct WallpaperPolicyEngineTests {
    @Test("Global pause on battery pauses video playback")
    func globalPauseOnBatteryDecision() {
        let settings = GlobalSettings(globalPauseOnBattery: true)

        #expect(WallpaperPolicyEngine.shouldPauseForPower(
            globalSettings: settings,
            powerSource: .battery(level: 90)
        ))
    }
}

@Suite("SchedulePolicy")
struct SchedulePolicyTests {
    @Test("Universal schedules cover midnight, restore the fallback and avoid redundant reloads")
    @MainActor
    func universalDailyCycle() throws {
        let web = WallpaperQueueEntry(title: "Web", content: .html(source: .inline("hello"), config: .default))
        let video = WallpaperQueueEntry(title: "Video", content: .video(bookmarkData: Data([1])))
        var config = ScreenConfiguration(screenID: 1, wallpaper: video.content)
        config.wallpaperMode = .schedule
        config.scheduleFallback = video
        config.scheduleSlots = [ScheduleSlot(startHour: 22, endHour: 6, label: "Night", wallpaper: web)]
        #expect(SchedulePolicy.decision(for: config, minute: 23 * 60) == .applyWallpaper(web))
        #expect(SchedulePolicy.decision(for: config, minute: 0) == .applyWallpaper(web))
        config = config.applyingAutomationEntry(web)
        #expect(SchedulePolicy.decision(for: config, minute: 3 * 60) == .none)
        #expect(SchedulePolicy.decision(for: config, minute: 6 * 60) == .applyWallpaper(video))
        let allDay = ScheduleSlot(startHour: 0, endHour: 24, label: "All day", wallpaper: web)
        #expect(SchedulePolicy.minuteRanges(for: allDay) == [0 ..< 1440])
        #expect(try !SchedulePolicy.conflicts(slot: allDay, against: #require(config.scheduleSlots)).isEmpty)
        config.scheduleSlots = [allDay]
        #expect(WallpaperAutomationCoordinator.hasDemand(config))
    }

    // MARK: - conflicts

    @Test("conflicts returns the overlapping slot IDs across hour boundaries", arguments: [
        (6, 12, "Morning", 10, 14, "Late Morning", true),
        (6, 12, "A", 12, 18, "B", false),
        (22, 6, "Night", 4, 9, "Morning", true),
        (8, 8, "Empty", 0, 24, "Wrap-disguise", false),
    ])
    func conflicts(start: Int, end: Int, label: String,
                   otherStart: Int, otherEnd: Int, otherLabel: String, overlaps: Bool) {
        let slot = ScheduleSlot(startHour: start, endHour: end, label: label)
        let other = ScheduleSlot(startHour: otherStart, endHour: otherEnd, label: otherLabel)
        let expected: Set<UUID> = overlaps ? [other.id] : []
        #expect(SchedulePolicy.conflicts(slot: slot, against: [other]) == expected)
    }
}

@Suite("Screen runtime ownership")
@MainActor
struct ScreenRuntimeOwnershipTests {
    @Test("Failure diagnostics are captured before candidate cleanup while A stays installed")
    func captureFailureBeforeCleanup() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let active = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        let candidate = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .scene, preparationResult: .failed)
        screen.installRuntimeSession(active)
        var captured = false
        let result = await WallpaperSessionTransaction.prepareAndCommit(
            candidate, to: screen, replacing: active, timeout: .seconds(1), isStillCurrent: { true },
            beforeDiscard: { result in
                #expect(result == .failed)
                #expect(candidate.cleanupCallCount == 0)
                #expect(screen.runtimeSession === active)
                captured = true
            }
        )
        #expect(captured)
        #expect(result == .failed)
        #expect(candidate.cleanupCallCount == 1)
        #expect(active.cleanupCallCount == 0)
        #expect(screen.runtimeSession === active)
    }

    @Test("Failed or stale prepared session cannot replace the current runtime")
    func failedOrStalePreparedSessionDoesNotReplaceCurrentRuntime() async {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }

        let screen = Screen(nsScreen: nsScreen)
        let old = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .html)
        screen.installRuntimeSession(old)

        let failed = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video,
            preparationResult: .failed
        )
        #expect(
            await WallpaperSessionTransaction.prepareAndCommit(
                failed,
                to: screen,
                replacing: old,
                timeout: .seconds(1),
                isStillCurrent: { true }
            ) == .failed
        )
        #expect((screen.runtimeSession as AnyObject?) === old)
        #expect(failed.cleanupCallCount == 1)

        let stale = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video,
            preparationResult: .ready
        )
        #expect(
            await WallpaperSessionTransaction.prepareAndCommit(
                stale,
                to: screen,
                replacing: old,
                timeout: .seconds(1),
                isStillCurrent: { false }
            ) == .cancelled
        )
        #expect((screen.runtimeSession as AnyObject?) === old)
        #expect(stale.cleanupCallCount == 1)
        #expect(old.cleanupCallCount == 0)
    }

    @Test("Stale CAS never executes configuration commit")
    func staleCASDoesNotPersistProposal() async {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let screen = Screen(nsScreen: nsScreen)
        let expected = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        let winner = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .html)
        let candidate = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        screen.installRuntimeSession(expected)
        screen.installRuntimeSession(winner)
        var commitCalls = 0

        let result = await WallpaperSessionTransaction.prepareAndCommit(
            candidate,
            to: screen,
            replacing: expected,
            timeout: .seconds(1),
            isStillCurrent: { true },
            beforeCommit: {
                commitCalls += 1
                return true
            }
        )

        #expect(result == .cancelled)
        #expect(commitCalls == 0)
        #expect((screen.runtimeSession as AnyObject?) === winner)
        #expect(candidate.cleanupCallCount == 1)
    }

    @Test("Async explicit edits reject newer transition, configuration, and session identities")
    func asyncExplicitEditUsesFullIntentCAS() {
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        guard let screen = manager.screens.first else {
            Issue.record("No NSScreen available for explicit-intent CAS test")
            return
        }
        let originalConfiguration = manager.configurationStore.get(
            for: screen.id,
            fingerprint: screen.displayFingerprint
        )
        defer {
            if let originalConfiguration {
                manager.configurationStore.save(originalConfiguration)
            } else {
                manager.configurationStore.remove(for: screen.id)
            }
            screen.resetRuntimeSession()
        }

        let firstSession = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .scene
        )
        screen.installRuntimeSession(firstSession)
        let firstRevision = manager.configurationStore.revision(for: screen.id)
        let firstGeneration = manager.beginExplicitWallpaperSelection(for: screen)
        #expect(manager.isCurrentExplicitWallpaperSelection(
            firstGeneration,
            expectedConfigurationRevision: firstRevision,
            expectedSession: firstSession,
            for: screen
        ))

        _ = manager.bumpTransition(for: screen.id)
        #expect(!manager.isCurrentExplicitWallpaperSelection(
            firstGeneration,
            expectedConfigurationRevision: firstRevision,
            expectedSession: firstSession,
            for: screen
        ))

        let secondGeneration = manager.beginExplicitWallpaperSelection(for: screen)
        let secondRevision = manager.configurationStore.revision(for: screen.id)
        manager.configurationStore.save(ScreenConfiguration(
            screenID: screen.id,
            wallpaper: .html(source: .inline("<p>x</p>"), config: .default)
        ))
        #expect(!manager.isCurrentExplicitWallpaperSelection(
            secondGeneration,
            expectedConfigurationRevision: secondRevision,
            expectedSession: firstSession,
            for: screen
        ))

        let thirdGeneration = manager.beginExplicitWallpaperSelection(for: screen)
        let thirdRevision = manager.configurationStore.revision(for: screen.id)
        let replacementSession = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video
        )
        screen.installRuntimeSession(replacementSession)
        #expect(!manager.isCurrentExplicitWallpaperSelection(
            thirdGeneration,
            expectedConfigurationRevision: thirdRevision,
            expectedSession: firstSession,
            for: screen
        ))
    }

    @Test("A pre-refresh ambient proposal cannot overwrite its normalized bookmark")
    func ambientCommitKeepsRefreshedBookmark() throws {
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        let screenID: CGDirectDisplayID = 77
        let original = Data([0x01, 0x02])
        let refreshed = Data([0x03, 0x04])
        let proposed = ScreenConfiguration(
            screenID: screenID,
            wallpaper: .html(
                source: .folder(
                    bookmarkData: original,
                    indexFileName: "index.html"
                ),
                config: .default
            )
        )
        let effective = try #require(
            proposed.replacingHTMLBookmark(
                matching: original,
                with: refreshed
            )
        )

        manager.configurationStore.save(effective)
        let committed = manager.commitPreparedAmbientConfiguration(
            proposed: proposed,
            effective: effective,
            screenID: screenID,
            ownerCommit: {
                manager.saveConfiguration(proposed)
                return true
            }
        )

        #expect(committed)
        #expect(manager.configurationStore.get(for: screenID) == effective)
    }

    @Test("Rejected configuration commit keeps the old runtime")
    func rejectedCommitKeepsOldRuntime() async {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let screen = Screen(nsScreen: nsScreen)
        let old = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        let candidate = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .html)
        screen.installRuntimeSession(old)

        let result = await WallpaperSessionTransaction.prepareAndCommit(
            candidate,
            to: screen,
            replacing: old,
            timeout: .seconds(1),
            isStillCurrent: { true },
            beforeCommit: { false }
        )

        #expect(result == .failed)
        #expect((screen.runtimeSession as AnyObject?) === old)
        #expect(old.cleanupCallCount == 0)
        #expect(candidate.cleanupCallCount == 1)
    }

    @Test("Hard deadline cleans a candidate before cancellation-insensitive preparation drains")
    func hardDeadlineCleansCandidateBeforePreparationDrains() async {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let screen = Screen(nsScreen: nsScreen)
        let old = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        let candidate = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .html,
            preparationResult: nil
        )
        screen.installRuntimeSession(old)

        let result = await WallpaperSessionTransaction.prepareAndCommit(
            candidate,
            to: screen,
            replacing: old,
            timeout: .milliseconds(30),
            isStillCurrent: { true }
        )

        #expect(result == .timedOut)
        #expect(candidate.cleanupCallCount == 1)
        #expect((screen.runtimeSession as AnyObject?) === old)
        #expect(old.cleanupCallCount == 0)

        // The fake ignores cancellation: resume it after the assertions, or its
        // continuation leaks into the rest of the run.
        candidate.completePreparation(with: .ready)
        await Task.yield()
        #expect((screen.runtimeSession as AnyObject?) === old)
    }

    @Test("Screen refresh during preparation cannot commit into the retired instance")
    func screenRefreshDuringPreparationKeepsAdoptedSessionAlive() async {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let original = Screen(nsScreen: nsScreen)
        let old = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        let candidate = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video,
            preparationResult: nil
        )
        original.installRuntimeSession(old)
        var currentScreen = original

        let transaction = Task { @MainActor in
            await WallpaperSessionTransaction.prepareAndCommit(
                candidate,
                to: original,
                replacing: old,
                timeout: .seconds(1),
                isStillCurrent: { currentScreen === original }
            )
        }
        for _ in 0..<20 where candidate.prepareCallCount == 0 {
            await Task.yield()
        }

        let refreshed = Screen(nsScreen: nsScreen)
        refreshed.adoptRuntimeSession(from: original)
        currentScreen = refreshed
        candidate.completePreparation(with: .ready)

        #expect(await transaction.value == .cancelled)
        #expect((refreshed.runtimeSession as AnyObject?) === old)
        #expect(old.cleanupCallCount == 0)
        #expect(candidate.cleanupCallCount == 1)
    }

    @Test(
        "Screen refresh mid-crossfade closes the session that was still fading out",
        .enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                 "Reduce Motion takes the immediate-cleanup path; there is no fade to orphan")
    )
    func screenRefreshMidCrossfadeCleansUpRetiringSession() {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 8, height: 8),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        // AppKit releases a closed window by default; the fade animation and
        // ARC would then both let go of it.
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let original = Screen(nsScreen: nsScreen)
        let fading = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video,
            wallpaperWindow: window
        )
        let current = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        original.installRuntimeSession(fading)
        original.installRuntimeSession(current)
        // Control: with a window to fade, replacement retires rather than cleans up.
        #expect(fading.cleanupCallCount == 0)

        let refreshed = Screen(nsScreen: nsScreen)
        refreshed.adoptRuntimeSession(from: original)

        #expect(fading.cleanupCallCount == 1)
        #expect(current.cleanupCallCount == 0)
        #expect((refreshed.runtimeSession as AnyObject?) === current)
    }

    @Test("Invalid proposal keeps the current runtime and skips configuration commit")
    func invalidProposalKeepsCurrentRuntimeAndConfiguration() {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        manager.wallpapersGloballyEnabled = true
        let screen = Screen(nsScreen: nsScreen)
        let current = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video
        )
        screen.installRuntimeSession(current)
        let invalidProposal = ScreenConfiguration(
            screenID: screen.id,
            wallpaper: .html(source: .inline(""), config: .default)
        )
        var commitCalls = 0

        manager.restoreWallpaperSession(
            for: screen,
            configuration: invalidProposal,
            preservingState: false,
            intent: .proposal,
            beforeCommit: {
                commitCalls += 1
                return true
            }
        )

        #expect((screen.runtimeSession as AnyObject?) === current)
        #expect(current.cleanupCallCount == 0)
        #expect(commitCalls == 0)
    }

    @Test("Invalid persisted restore preserves the existing cleanup policy")
    func invalidPersistedRestoreCleansCurrentRuntime() {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        manager.wallpapersGloballyEnabled = true
        let screen = Screen(nsScreen: nsScreen)
        let current = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video
        )
        screen.installRuntimeSession(current)
        let invalidPersistedConfiguration = ScreenConfiguration(
            screenID: screen.id,
            wallpaper: .html(source: .inline(""), config: .default)
        )

        manager.restoreWallpaperSession(
            for: screen,
            configuration: invalidPersistedConfiguration,
            preservingState: false
        )

        #expect(screen.runtimeSession == nil)
        #expect(current.cleanupCallCount == 1)
    }
}

@MainActor
private final class TestWallpaperRuntimeSession: WallpaperRuntimeSession {
    let wallpaperType: WallpaperType
    let summary: WallpaperSessionSummary
    let videoPlayer: WallpaperVideoPlayer? = nil
    let wallpaperWindow: NSWindow?
    private(set) var cleanupCallCount = 0
    private(set) var prepareCallCount = 0
    private var preparationResult: WallpaperPreparationResult?
    private var preparationContinuation: CheckedContinuation<WallpaperPreparationResult, Never>?

    init(
        summary: WallpaperSessionSummary,
        wallpaperType: WallpaperType,
        preparationResult: WallpaperPreparationResult? = .ready,
        wallpaperWindow: NSWindow? = nil
    ) {
        self.summary = summary
        self.wallpaperType = wallpaperType
        self.preparationResult = preparationResult
        self.wallpaperWindow = wallpaperWindow
    }

    func updateFrame(to frame: CGRect) {}

    func show() {}

    func applyPerformanceProfile(_ profile: WallpaperPerformanceProfile) {}

    func prepareForDisplay(timeout: Duration) async -> WallpaperPreparationResult {
        prepareCallCount += 1
        if let preparationResult {
            return preparationResult
        }
        return await withCheckedContinuation { continuation in
            preparationContinuation = continuation
        }
    }

    func completePreparation(with result: WallpaperPreparationResult) {
        preparationResult = result
        preparationContinuation?.resume(returning: result)
        preparationContinuation = nil
    }

    func cleanup() {
        cleanupCallCount += 1
    }
}

// MARK: - Infrastructure ↔ Runtime boundary

@Suite("Per-display app window pause")
@MainActor
struct AppWindowPauseTests {
    private let displays: [(id: CGDirectDisplayID, frame: CGRect)] = [
        (1, CGRect(x: 0, y: 0, width: 1000, height: 1000)),
        (2, CGRect(x: 1000, y: 0, width: 1000, height: 1000)),
    ]

    private func window(_ frame: CGRect, owner: String = "WhatsApp", layer: Int = 0, alpha: Double = 1) -> [String: Any] {
        [
            kCGWindowBounds as String: ["X": frame.minX, "Y": frame.minY, "Width": frame.width, "Height": frame.height],
            kCGWindowOwnerName as String: owner,
            kCGWindowLayer as String: layer,
            kCGWindowAlpha as String: alpha,
        ]
    }

    @Test("Small windows pause only their display; moving and removal restore the previous display")
    func windowMovesAndDisappears() {
        let detector = FullScreenDetector()
        let settings = GlobalSettings(pauseOnFullScreen: false, pauseOnWindowOcclusion: false, pauseOnAppWindow: true)
        for (rect, affected) in [
            (CGRect(x: 20, y: 20, width: 20, height: 20), Set<CGDirectDisplayID>([1])),
            (CGRect(x: 1200, y: 20, width: 300, height: 400), Set<CGDirectDisplayID>([2])),
            (CGRect(x: 900, y: 20, width: 300, height: 400), Set<CGDirectDisplayID>([1, 2])),
            (CGRect(x: 3000, y: 20, width: 300, height: 400), Set<CGDirectDisplayID>()),
        ] {
            detector.scanWindows([window(rect)], screenFrames: displays)
            for (id, _) in displays {
                var inputs = WallpaperPolicyInputs.test()
                inputs.hasAppWindow = detector.appWindowScreens[id] ?? false
                let decision = WallpaperPolicyEngine.decision(inputs: inputs, settings: settings)
                #expect((decision.profile == .suspended) == affected.contains(id))
                #expect(decision.suspendReasons == (affected.contains(id) ? [.appWindow] : []))
            }
        }
        detector.scanWindows([], screenFrames: displays)
        #expect(detector.appWindowScreens.values.allSatisfy { !$0 })
    }
}
