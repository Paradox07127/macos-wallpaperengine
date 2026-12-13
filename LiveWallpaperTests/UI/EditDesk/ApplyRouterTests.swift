import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Edit Desk apply routing", .serialized)
@MainActor
struct ApplyRouterTests {
    private let manager = ConfirmingWallpaperApplying()
    private let bookmarks = BookmarkStore(persistence: ApplyBookmarkPersistence())

    @Test("An installed Application or unknown-type item is refused before activation, whatever location it records")
    func installedExecutableIsNotActivated() async {
        let router = ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true, confirmationTimeout: .seconds(1))
        for type: WPEType in [.application, .unknown] {
            let origin = WPEOrigin(
                workshopID: "42", title: "Exe", originalType: type, sourceFolderBookmark: Data(),
                cacheRelativePath: "42", previewFileName: nil
            )
            let report = await router.apply(.installedWorkshop(WPEHistoryEntry(origin: origin, importedAt: Date())), to: manager.screen)
            #expect(report.outcome == .failed(.sceneProjectUnsupported), "\(type)")
        }
        #expect(manager.calls.isEmpty, "the router activated an executable")
    }

    private func router(sceneCapable: Bool = true) -> ApplyRouter {
        ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: sceneCapable)
    }

    @Test func unresolvableVideoBookmarkFailsBeforeDispatch() async {
        let bookmark = WallpaperBookmark(label: "Missing", content: .video(bookmarkData: Data()))
        let report = await router().apply(.bookmark(bookmark), to: manager.screen)
        #expect(report == ApplyReport(outcome: .failed(.videoBookmarkFailed), exitedSpanMode: false))
        #expect(manager.calls.isEmpty)
        #expect(bookmarks.bookmarks.isEmpty)
    }

    @Test("Only an apply that lands is reported as a manual pick", .timeLimit(.minutes(1)))
    func onlyLandedApplyIsReportedAsManualPick() async {
        let missing = WallpaperBookmark(label: "Missing", content: .video(bookmarkData: Data()))
        _ = await router().apply(.bookmark(missing), to: manager.screen)
        #expect(manager.manualApplies == 0, "a failed apply was reported as a manual pick")

        let report = await router().apply(.html(.inline("picked")), to: manager.screen)
        #expect(report.outcome == .applied)
        #expect(manager.manualApplies == 1, "a landed apply was not reported as a manual pick")
    }

    @Test("A crash-recovery launch resumes automation and screen-refresh restore after a manual pick, not after an automatic switch")
    func manualPickEndsCrashRecovery() async {
        let nsScreen = ApplyTestNSScreen()
        nsScreen.displayID = 0xC4A5_0001
        let screen = Screen(nsScreen: nsScreen)
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false, startsInCrashRecovery: true,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        defer {
            manager.tearDownForTermination()
            manager.configurationStore.remove(for: screen.id)
        }
        manager.wallpapersGloballyEnabled = true
        let entries = ["A", "B"].map { WallpaperQueueEntry(id: $0, title: $0, content: .html(source: .inline($0), config: .default)) }
        var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: entries[0].content)
        configuration.displayFingerprint = screen.displayFingerprint
        configuration.wallpaperMode = .playlist
        configuration.wallpaperQueue = entries
        configuration.playlistRotationMinutes = 30
        manager.configurationStore.save(configuration)

        _ = await manager.prepareAutomationWallpaper(
            ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([7]))),
            for: screen, source: .playlist, isStillIntended: { true }
        )
        let heldAfterAutomaticSwitch = manager.isInCrashRecovery
        let automationAfterAutomaticSwitch = manager.automationCoordinator.hasActiveTaskForTesting
        #expect(heldAfterAutomaticSwitch, "an automatic switch ended crash recovery")
        #expect(!automationAfterAutomaticSwitch)

        manager.noteManualWallpaperApplied()
        let heldAfterManualPick = manager.isInCrashRecovery
        let restoresOnRefresh = manager.restoresSavedWallpapersOnScreenRefresh
        let automationAfterManualPick = manager.automationCoordinator.hasActiveTaskForTesting
        #expect(!heldAfterManualPick)
        #expect(restoresOnRefresh, "screen refresh still skips saved wallpapers")
        #expect(automationAfterManualPick, "automation did not start")
    }

    @Test("A scheme repeating the content on screen reads as applied only once the scheme itself is committed", .timeLimit(.minutes(1)))
    func schemeWithShownContentWaitsForItsCommit() async {
        let manager = NeverConfirmingWallpaperApplying()
        var configuration = manager.configuration
        configuration.playbackSpeed = 2
        let scheme = ScreenScheme(name: "Faster", configuration: configuration, overlay: .default)
        let router = ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true)
        var report: ApplyReport?
        let task = Task { report = await router.apply(.scheme(scheme), to: manager.screen) }
        await waitUntil { manager.calls == [.scheme(scheme)] }
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(report == nil, "read as applied before the scheme was committed")
        manager.commit(configuration.activeWallpaper)
        await task.value
        #expect(report?.outcome == .applied)
    }

    @Test func droppedVideoSavesAndCapturesOnlyOnce() async throws {
        let folder = try fixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("video.mp4")
        try Data([0]).write(to: url)
        let router = router()
        let first = await router.apply(.droppedFile(url), to: manager.screen)
        let second = await router.apply(.droppedFile(url), to: manager.screen)
        #expect(first.outcome == .applied)
        #expect(second.outcome == .applied)
        let bookmark = try #require(bookmarks.bookmarks.first)
        #expect(bookmarks.bookmarks.count == 1)
        guard case let .video(receivedURL, data, entry) = try #require(manager.calls.first) else {
            Issue.record("Expected a video dispatch")
            return
        }
        #expect(receivedURL == url)
        #expect(entry == nil)
        #expect(bookmark.content == .video(bookmarkData: data))
        #expect(manager.calls.count == 2)
        #expect(manager.covers == [bookmark.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func droppedVideosQueueAllAndPlayTheFirst() async throws {
        let folder = try fixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("first.mp4")
        let second = folder.appendingPathComponent("second.mov")
        for url in [first, second] {
            try Data([0]).write(to: url)
        }
        let intent = try #require(ApplyIntent.drop([first, second]))
        let report = await router().apply(intent, to: manager.screen)
        #expect(report.outcome == .applied)
        #expect(report.queuedVideos == 2)
        guard manager.calls.count == 2, case let .video(played, data, nil) = manager.calls[0],
              case let .queue(entries) = manager.calls[1] else {
            Issue.record("Expected the first video, then the whole drop as the queue: \(manager.calls)")
            return
        }
        #expect(played == first)
        #expect(entries.map(\.title) == ["first.mp4", "second.mov"])
        #expect(entries.first?.content == .video(bookmarkData: data), "the queue starts on the bookmark that is playing")
        #expect(bookmarks.bookmarks.map(\.content) == [.video(bookmarkData: data)], "only the played video joins the library")
    }

    @Test(.timeLimit(.minutes(1)))
    func preparationFailureEndsTheWaitWithItsReason() async {
        let manager = NeverConfirmingWallpaperApplying()
        let router = ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true, confirmationTimeout: .seconds(2))
        let task = Task { await router.apply(.html(.inline("slow")), to: manager.screen) }
        await waitUntil { !manager.calls.isEmpty }
        manager.failPreparation(reason: "Fixture", on: manager.screen)
        #expect(await task.value.outcome == .prepareFailed(reason: "Fixture", attemptID: nil))
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingDropsTheCandidateAndRestoresSpan() async {
        let manager = NeverConfirmingWallpaperApplying()
        manager.configuration.videoDisplayMode = .spanAllDisplays
        let router = ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true, confirmationTimeout: .seconds(2))
        let cancellation = ApplyCancellation()
        let task = Task { await router.apply(.html(.inline("slow")), to: manager.screen, cancellation: cancellation) }
        await waitUntil { manager.calls.contains(.html(.inline("slow"))) }
        cancellation.cancel()
        #expect(await task.value == ApplyReport(outcome: .failed(.applyNotConfirmed), exitedSpanMode: false, cancelled: true))
        #expect(manager.cancelledPreparations == [manager.screen.id])
        #expect(manager.configuration.videoDisplayMode == .spanAllDisplays)
    }

    #if !LITE_BUILD

    @Test("Cancelling an older scene request does not cancel its replacement")
    func sceneCancellationOwnsOnlyItsWork() async throws {
        let manager = NeverConfirmingWallpaperApplying()
        let descriptor = try #require(manager.projectContent.sceneDescriptor)
        let cancellation = ApplyCancellation()
        let router = ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true)
        let first = Task { await router.apply(.scene(descriptor: descriptor, origin: nil), to: manager.screen, cancellation: cancellation) }
        await waitUntil { manager.sceneTasks.count == 1 }
        let updated = descriptor.withPropertyOverrides(["gain": .number(0.75)])
        let second = Task { await router.apply(.scene(descriptor: updated, origin: nil), to: manager.screen) }
        await waitUntil { manager.sceneTasks.count == 2 }
        cancellation.cancel()
        #expect(await first.value.cancelled)
        #expect(manager.sceneTasks[0].isCancelled)
        #expect(!manager.sceneTasks[1].isCancelled)
        #expect(manager.cancelledPreparations.isEmpty)
        manager.commit(.scene(updated))
        #expect(await second.value.outcome == .applied)
    }

    @Test("A timed-out scene never installs when its cancellation-ignoring preparation finishes later")
    func lateScenePreparationCannotInstallAfterDeadline() async throws {
        let manager = PreparingSceneWallpaperApplying()
        defer { manager.runtimeManager.tearDownForTermination() }
        let router = ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true, confirmationTimeout: .milliseconds(30))
        let descriptor = try #require(manager.projectContent.sceneDescriptor)
        let report = await router.apply(.scene(descriptor: descriptor, origin: nil), to: manager.screen)
        #expect(report.outcome == .failed(.applyNotConfirmed))
        #expect(manager.candidate.prepareCallCount == 1)
        manager.candidate.completePreparation(with: .ready)
        await waitUntil { manager.candidate.cleanupCount == 1 }
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(manager.screen.runtimeSession == nil)
        #expect(manager.commits == 0)
    }

    @Test("A replaced display cannot receive a scene selection")
    func staleSceneTargetIsRejected() async {
        let fixture = ApplySceneFixture(id: 0xEDA0_0004)
        defer { fixture.close() }
        let revision = fixture.manager.configurationRevision(for: fixture.screen)
        fixture.manager.screens = []
        let router = ApplyRouter(manager: fixture.manager, bookmarks: bookmarks, sceneCapable: true)
        let report = await router.apply(.scene(descriptor: fixture.descriptor, origin: nil), to: fixture.screen)
        #expect(report.outcome == .failed(.applyNotConfirmed))
        #expect(fixture.manager.configurationRevision(for: fixture.screen) == revision)
    }
    #endif

    @Test func awaitAppliedTimesOutIgnoringOtherScreens() async {
        let router = router()
        let content = WallpaperContent.video(bookmarkData: Data([42]))
        let task = Task { await router.awaitApplied(matching: content, on: manager.screen.id, timeout: .milliseconds(30)) }
        await waitUntil { manager.lookupCount > 0 }
        manager.configuration.activeWallpaper = content
        manager.notify(screenID: manager.screen.id &+ 1)
        #expect(await task.value == false)
    }

    @Test func newerContentPreventsCoverCapture() async throws {
        let manager = NeverConfirmingWallpaperApplying()
        let router = ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true)
        let folder = try fixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("video.mp4")
        try Data([0]).write(to: url)
        let task = Task { await router.apply(.droppedFile(url), to: manager.screen) }
        await waitUntil { !manager.calls.isEmpty }
        #expect(bookmarks.bookmarks.isEmpty)
        manager.commit(.html(source: .inline("replacement"), config: .default))
        #expect(await task.value == ApplyReport(outcome: .failed(.applyNotConfirmed), exitedSpanMode: false))
        #expect(manager.covers.isEmpty)
        #expect(bookmarks.bookmarks.isEmpty)
    }

    @Test func unconfirmedDropRestoresSpanWithoutSaving() async throws {
        let manager = NeverConfirmingWallpaperApplying()
        manager.configuration.videoDisplayMode = .spanAllDisplays
        let router = ApplyRouter(
            manager: manager, bookmarks: bookmarks, sceneCapable: true, confirmationTimeout: .milliseconds(200)
        )
        let folder = try fixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("video.mp4")
        try Data([0]).write(to: url)

        let report = await router.apply(.droppedFile(url), to: manager.screen)

        #expect(report == ApplyReport(outcome: .failed(.applyNotConfirmed), exitedSpanMode: false))
        #expect(bookmarks.bookmarks.isEmpty)
        #expect(manager.covers.isEmpty)
        #expect(manager.configuration.videoDisplayMode == .spanAllDisplays)
        #expect(manager.calls.first == .mode(.perDisplay))
        #expect(manager.calls.last == .mode(.spanAllDisplays))
    }

    @Test func slowConfirmationDoesNotBlockAnotherDisplay() async {
        let manager = NeverConfirmingWallpaperApplying()
        let router = ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true)
        let slowContent = WallpaperContent.html(source: .inline("slow"), config: .default)
        let fastContent = WallpaperContent.html(source: .inline("fast"), config: .default)
        var slowReport: ApplyReport?
        var fastReport: ApplyReport?
        let slow = Task {
            slowReport = await router.apply(.html(.inline("slow")), to: manager.screen)
        }
        await waitUntil { manager.calls.count == 1 }
        let fast = Task {
            fastReport = await router.apply(.html(.inline("fast")), to: manager.secondScreen)
        }
        await waitUntil { manager.calls.count == 2 }
        manager.commit(fastContent, on: manager.secondScreen)
        await waitUntil { fastReport != nil }
        #expect(fastReport?.outcome == .applied)
        #expect(slowReport == nil)
        manager.commit(slowContent)
        await slow.value
        await fast.value
        #expect(slowReport?.outcome == .applied)
    }

    private func fixtureFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ApplyRouterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(1)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(condition())
    }
}

#if !LITE_BUILD
@MainActor
private final class ApplySceneFixture {
    let screen: Screen
    let manager: ScreenManager
    let descriptor = SceneDescriptor(
        workshopID: "missing-apply-fixture", cacheRelativePath: "missing-apply-fixture", entryFile: "scene.json", capabilityTier: .imageOnly
    )

    init(id: UInt32) {
        let nsScreen = ApplyTestNSScreen()
        nsScreen.displayID = id
        screen = Screen(nsScreen: nsScreen)
        manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro), originReconciler: PreservingOriginReconciler()
        ))
        manager.wallpapersGloballyEnabled = true
        var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .scene(descriptor))
        configuration.displayFingerprint = screen.displayFingerprint
        manager.saveConfiguration(configuration)
    }

    func close() {
        manager.tearDownForTermination()
        manager.configurationStore.remove(for: screen.id)
    }
}

@MainActor
private final class ApplySceneSession: WallpaperRuntimeSession {
    let wallpaperType: WallpaperType = .scene
    let summary: WallpaperSessionSummary = .notConfigured
    let videoPlayer: WallpaperVideoPlayer? = nil
    let wallpaperWindow: NSWindow? = nil
    func show() {}
    func applyPerformanceProfile(_: WallpaperPerformanceProfile) {}
    func updateFrame(to _: CGRect) {}
    var result: WallpaperPreparationResult? = .ready
    private var continuation: CheckedContinuation<WallpaperPreparationResult, Never>?
    private(set) var prepareCallCount = 0
    private(set) var cleanupCount = 0
    func cleanup() {
        cleanupCount += 1
    }

    func prepareForDisplay(timeout _: Duration) async -> WallpaperPreparationResult {
        prepareCallCount += 1
        if let result {
            return result
        }
        return await withCheckedContinuation { continuation = $0 }
    }

    func completePreparation(with result: WallpaperPreparationResult) {
        self.result = result
        continuation?.resume(returning: result)
        continuation = nil
    }
}

@MainActor
private final class PreparingSceneWallpaperApplying: RecordingWallpaperApplying {
    let candidate: ApplySceneSession = {
        let session = ApplySceneSession()
        session.result = nil
        return session
    }()

    private(set) var commits = 0
    lazy var runtimeManager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
        restoreSavedWallpapers: false, startAutomation: false,
        powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
        playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
        featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
    ))

    override func beginSceneApply(
        descriptor: SceneDescriptor, origin _: WPEOrigin?, for screen: Screen,
        completion: @escaping @MainActor (ApplyOutcome) -> Void
    ) -> RuntimePreparationWork? {
        runtimeManager.wallpapersGloballyEnabled = true
        let generation = runtimeManager.beginExplicitWallpaperSelection(for: screen)
        return runtimeManager.beginPreparedAmbientSession(
            candidate, for: screen, replacing: nil, generation: generation,
            proposedConfiguration: ScreenConfiguration(screenID: screen.id, wallpaper: .scene(descriptor)),
            expectedConfigurationRevision: runtimeManager.configurationRevision(for: screen), timeout: .seconds(3),
            beforeCommit: { self.commits += 1; return true }, afterCommit: {},
            completion: { result, _ in completion(result == .ready ? .applied : .failed(.applyNotConfirmed)) }
        )
    }
}
#endif

@MainActor
private final class ApplyBookmarkPersistence: BookmarkPersisting {
    func load() -> [WallpaperBookmark] {
        []
    }

    func save(_: [WallpaperBookmark]) -> Bool { true }
}

private final class ApplyTestNSScreen: NSScreen {
    var displayID: UInt32 = 1

    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        "Apply Router Test"
    }
}

@MainActor
private class RecordingWallpaperApplying: WallpaperApplying {
    enum Call: Equatable {
        case bookmark(WallpaperBookmark)
        case video(URL, Data, String?)
        case html(HTMLSource)
        case scheme(ScreenScheme)
        case mode(VideoDisplayMode)
        case queue([WallpaperQueueEntry])
        #if !LITE_BUILD
        case scene(SceneDescriptor, WPEOrigin?)
        case project(URL)
        case workshop(WPEHistoryEntry)
        #endif
    }

    let screen = Screen(nsScreen: ApplyTestNSScreen())
    let secondScreen: Screen = {
        let nsScreen = ApplyTestNSScreen()
        nsScreen.displayID = 2
        return Screen(nsScreen: nsScreen)
    }()

    private lazy var configurations = [
        screen.id: ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([0]))),
        secondScreen.id: ScreenConfiguration(screenID: secondScreen.id, wallpaper: .video(bookmarkData: Data([0]))),
    ]
    var configuration: ScreenConfiguration {
        get { configurations[screen.id]! }
        set { configurations[screen.id] = newValue }
    }

    var calls: [Call] = []
    var covers: [UUID] = []
    var cancelledPreparations: [CGDirectDisplayID] = []
    var screenAvailable = true
    var lookupCount = 0
    /// Bumped by every call on a display, the way a real selection bumps its transition.
    private var generations: [CGDirectDisplayID: Int] = [:]
    private var revisions: [CGDirectDisplayID: UInt64] = [:]

    var screens: [Screen] {
        screenAvailable ? [screen, secondScreen] : []
    }

    func screen(withID id: CGDirectDisplayID) -> Screen? {
        lookupCount += 1
        guard screenAvailable else { return nil }
        return [screen, secondScreen].first { $0.id == id }
    }

    func getConfiguration(for screen: Screen) -> ScreenConfiguration? {
        configurations[screen.id]
    }

    func applyBookmark(_ bookmark: WallpaperBookmark, to screen: Screen) {
        record(.bookmark(bookmark), for: screen)
        didDispatch(bookmark.content, origin: bookmark.wpeOrigin, for: screen)
    }

    func setVideo(url: URL, bookmarkData: Data, packageEntryName: String?, for screen: Screen) {
        record(.video(url, bookmarkData, packageEntryName), for: screen)
        didDispatch(.video(bookmarkData: bookmarkData, packageEntryName: packageEntryName), for: screen)
    }

    func setHTMLWallpaperPreservingConfig(source: HTMLSource, for screen: Screen) {
        record(.html(source), for: screen)
        didDispatch(.html(source: source, config: configurations[screen.id]?.htmlConfig ?? .default), for: screen)
    }

    func applyScheme(_ scheme: ScreenScheme, to screen: Screen) {
        record(.scheme(scheme), for: screen)
        didDispatch(scheme.configuration.activeWallpaper, origin: scheme.configuration.wpeOrigin, for: screen)
    }

    func updateVideoDisplayMode(_ mode: VideoDisplayMode, for screen: Screen) {
        record(.mode(mode), for: screen)
        configurations[screen.id]?.videoDisplayMode = mode
    }

    func captureCover(forBookmark id: UUID, from screen: Screen) {
        #expect(screen === self.screen)
        covers.append(id)
    }

    func replaceWallpaperQueue(_ entries: [WallpaperQueueEntry], for screen: Screen) {
        record(.queue(entries), for: screen)
    }

    func cancelPreparation(for screen: Screen) {
        cancelledPreparations.append(screen.id)
    }

    func isCurrentPreparation(generation: Int?, attemptID _: UUID?, on screen: Screen) -> Bool {
        generation == generations[screen.id]
    }

    func generation(of screen: Screen) -> Int {
        generations[screen.id] ?? 0
    }

    #if !LITE_BUILD
    let origin = WPEOrigin(workshopID: "42", title: "Scene", originalType: .scene, sourceFolderBookmark: Data(), cacheRelativePath: nil, previewFileName: nil)
    var projectOutcome: ScreenManager.WPEProjectApplyOutcome?
    let projectContent = WallpaperContent.scene(SceneDescriptor(
        workshopID: "42", cacheRelativePath: "42", entryFile: "scene.json", capabilityTier: .imageOnly
    ))

    var sceneTasks: [Task<Void, Never>] = []
    private var sceneCompletions: [CGDirectDisplayID: @MainActor (ApplyOutcome) -> Void] = [:]

    func beginSceneApply(
        descriptor: SceneDescriptor, origin: WPEOrigin?, for screen: Screen,
        completion: @escaping @MainActor (ApplyOutcome) -> Void
    ) -> RuntimePreparationWork? {
        record(.scene(descriptor, origin), for: screen)
        sceneCompletions[screen.id] = completion
        let work = RuntimePreparationWork()
        let task = Task { do { try await Task.sleep(for: .seconds(60)) } catch {} }
        work.task = task
        sceneTasks.append(task)
        didDispatch(.scene(descriptor), origin: origin, for: screen)
        return work
    }

    func importWallpaperEngineProject(at url: URL, for screen: Screen) async -> ScreenManager.WPEProjectApplyOutcome {
        record(.project(url), for: screen)
        let outcome = projectOutcome ?? .applied(origin: origin)
        if case let .applied(origin) = outcome {
            didDispatch(projectContent, origin: origin, for: screen)
        }
        return outcome
    }

    func activateWPEHistoryEntry(_ entry: WPEHistoryEntry, for screen: Screen) async -> WallpaperFailureSnapshot? {
        record(.workshop(entry), for: screen)
        didDispatch(projectContent, origin: entry.origin, for: screen)
        return nil
    }

    var rotationResets: [CGDirectDisplayID] = []

    func resetRotationClock(for screen: Screen) {
        rotationResets.append(screen.id)
    }
    #endif

    func didDispatch(_: WallpaperContent, origin _: WPEOrigin? = nil, for _: Screen) {}

    func commit(_ content: WallpaperContent, origin: WPEOrigin? = nil, on target: Screen? = nil) {
        let target = target ?? screen
        configurations[target.id]?.activeWallpaper = content
        configurations[target.id]?.wpeOrigin = origin
        revisions[target.id, default: 0] += 1
        notify(screenID: target.id)
        #if !LITE_BUILD
        sceneCompletions.removeValue(forKey: target.id)?(.applied)
        #endif
    }

    func configurationRevision(for screen: Screen) -> UInt64 {
        revisions[screen.id] ?? 0
    }

    var manualApplies = 0

    func noteManualWallpaperApplied() {
        manualApplies += 1
    }

    func notify(screenID: CGDirectDisplayID) {
        NotificationCenter.default.post(name: .wallpaperConfigurationDidChange, object: nil, userInfo: ["screenID": screenID])
    }

    func failPreparation(reason: String, on target: Screen, generation: Int? = nil) {
        NotificationCenter.default.post(name: .wallpaperPreparationDidFail, object: nil, userInfo: [
            "screenID": target.id, "reason": reason, "generation": generation ?? self.generation(of: target),
        ])
    }

    private func record(_ call: Call, for screen: Screen) {
        #expect(screen === self.screen || screen === secondScreen)
        calls.append(call)
        generations[screen.id, default: 0] += 1
    }
}

@MainActor
private final class NeverConfirmingWallpaperApplying: RecordingWallpaperApplying {}

@MainActor
private final class ConfirmingWallpaperApplying: RecordingWallpaperApplying {
    override func didDispatch(_ content: WallpaperContent, origin: WPEOrigin? = nil, for screen: Screen) {
        Task {
            await Task.yield()
            commit(content, origin: origin, on: screen)
        }
    }
}

@MainActor
@Suite("Edit Desk apply queue")
struct EditDeskApplyQueueTests {
    @MainActor
    private final class Log {
        var entries: [String] = []
    }

    @MainActor
    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var opened = false

        func wait() async {
            guard !opened else { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func open() {
            opened = true
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    private final class TokenBox {
        var token: ApplyCancellation?
    }

    /// Lets queued work run up to its next suspension without tying the test to wall-clock time.
    private func settle(_ isDone: () -> Bool) async {
        for _ in 0 ..< 200 where !isDone() {
            await Task.yield()
        }
    }

    @Test("A newer request for the same display cancels the one in flight")
    func newestWinsPerDisplay() async {
        let queue = HomePage.ApplyQueue()
        let gate = Gate()
        let log = Log()
        queue.run(for: 1) { _ in
            await gate.wait()
            log.entries.append(Task.isCancelled ? "superseded" : "first")
        }
        queue.run(for: 1) { _ in log.entries.append("second") }
        await settle { log.entries.contains("second") }
        #expect(log.entries == ["second"], "the newer request waited behind the one it supersedes")
        gate.open()
        // The superseded task still runs to completion; it just knows it lost.
        await settle { log.entries.count == 2 }
        #expect(log.entries == ["second", "superseded"])
        #expect(queue.inFlight.isEmpty)
    }

    @Test("A display stays in flight until its apply returns, and cancel reaches that apply's token")
    func inFlightUntilFinishedAndCancelReachesTheWork() async {
        let queue = HomePage.ApplyQueue()
        let gate = Gate()
        let box = TokenBox()
        queue.run(for: 1) { cancellation in
            box.token = cancellation
            await gate.wait()
        }
        await settle { box.token != nil }
        #expect(queue.inFlight == [1])
        queue.cancel(1)
        #expect(box.token?.isCancelled == true)
        gate.open()
        await settle { queue.inFlight.isEmpty }
        #expect(queue.inFlight.isEmpty)
    }
}
