import AppKit
import Foundation
import LiveWallpaperCore
import os
import Testing
@testable import LiveWallpaper

private actor SystemMediaFixture {
    enum Failure: Error { case unavailable }
    var state: MonitorNowPlayingState?
    var failing = false
    private(set) var reads = 0
    init(_ state: MonitorNowPlayingState?) {
        self.state = state
    }

    func set(_ state: MonitorNowPlayingState?, failing: Bool = false) {
        self.state = state
        self.failing = failing
    }

    func read() throws -> MonitorNowPlayingState? {
        reads += 1
        if failing {
            throw Failure.unavailable
        }
        return state
    }
}

@Suite("System media source and fallback", .timeLimit(.minutes(1)))
struct NowPlayingSystemSourceTests {
    @MainActor
    @Test("Stopping during subscription setup leaves no system polling behind")
    func stopDuringSubscriptionSetup() async throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let didEnter = OSAllocatedUnfairLock(initialState: false)
        let fixture = SystemMediaFixture(MonitorNowPlayingState(phase: .playing, title: "Fixture"))
        let monitor = NowPlayingMonitor(registersObservers: false, runningBundleIDs: {
            let first = didEnter.withLock { entered in
                let first = !entered
                entered = true
                return first
            }
            if first {
                entered.signal()
                _ = release.wait(timeout: .now() + 3)
            }
            return []
        }, systemProvider: { try await fixture.read() }, systemPollInterval: .milliseconds(10))
        let source = NowPlayingSource(monitor: monitor, artworkFetcher: offlineFetcher(), audioReactive: false, audioDemand: { _ in }, positionProvider: { _ in nil })
        let waitForSetup: @Sendable () -> Bool = { entered.wait(timeout: .now() + 3) == .success }
        let stopper = Task.detached {
            guard waitForSetup() else {
                release.signal()
                return false
            }
            await source.stop()
            release.signal()
            return true
        }
        await source.start(sink: RecordingNowPlayingSink())
        let stoppedDuringSetup = await stopper.value
        try #require(stoppedDuringSetup, "The subscription must reach the controlled setup boundary")
        let readsAfterStart = await fixture.reads
        try await Task.sleep(for: .milliseconds(80))
        let readsAfterSettling = await fixture.reads
        await source.stop()
        #expect(readsAfterSettling == readsAfterStart, "A source stopped during setup left its subscriber polling")
    }

    @MainActor
    @Test("System playback reaches the source sink, falls back on failure, and stops with its last subscriber")
    func systemPlaybackAndFallback() async throws {
        var external = MonitorNowPlayingState(phase: .playing, title: "Local test media")
        external.playerBundleID = "com.colliderli.iina"
        external.isSystemMedia = true
        let fixture = SystemMediaFixture(external)
        let monitor = NowPlayingMonitor(registersObservers: false, runningBundleIDs: { [] },
                                        systemProvider: { try await fixture.read() }, systemPollInterval: .milliseconds(10))
        let source = NowPlayingSource(monitor: monitor, artworkFetcher: offlineFetcher(), audioReactive: false, audioDemand: { _ in }, positionProvider: { _ in nil })
        let sink = RecordingNowPlayingSink()
        await source.start(sink: sink)
        let appeared = await waitUntil { sink.box.states.last?.title == external.title }
        try #require(appeared)
        #expect(sink.box.states.last?.isSystemMedia == true)
        monitor.ingest(name: Fixture.spotifyName, userInfo: Fixture.spotifyPlaying)
        #expect(monitor.currentState.playerBundleID == "com.colliderli.iina")

        await fixture.set(nil, failing: true)
        let fellBack = await waitUntil { sink.box.states.last?.playerBundleID == "com.spotify.client" }
        try #require(fellBack, "A failed system reader must release its stale track to the legacy source")
        external.phase = .paused
        await fixture.set(external)
        let recovered = await waitUntil { monitor.currentState.playerBundleID == "com.spotify.client" }
        #expect(recovered)
        monitor.ingest(name: Fixture.spotifyName, userInfo: Fixture.spotifyPaused)
        let paused = await waitUntil { sink.box.states.last?.playerBundleID == "com.colliderli.iina" }
        try #require(paused)
        await fixture.set(nil)
        let emptyFallback = await waitUntil { sink.box.states.last?.playerBundleID == "com.spotify.client" }
        try #require(emptyFallback)

        await source.stop()
        let reads = await fixture.reads
        try await Task.sleep(for: .milliseconds(80))
        #expect(await fixture.reads == reads, "Closing the last consumer must stop spawning system queries")
        external.phase = .playing
        external.title = "Restarted local media"
        await fixture.set(external)
        await source.start(sink: sink)
        let restarted = await waitUntil { sink.box.states.last?.title == external.title }
        #expect(restarted)
        await source.stop()
    }

    @MainActor
    @Test("A system request issued before player termination cannot restore the departed track")
    func playerTerminationRejectsInFlightSystemSnapshot() async throws {
        let gate = Gate()
        let reads = OSAllocatedUnfairLock(initialState: 0)
        var external = MonitorNowPlayingState(phase: .playing, title: "Departed Track")
        external.playerBundleID = "com.colliderli.iina"
        external.isSystemMedia = true
        let stale = external
        let monitor = NowPlayingMonitor(registersObservers: false, runningBundleIDs: { [] }, systemProvider: {
            let request = reads.withLock { $0 += 1; return $0 }
            if request == 1 {
                await gate.wait()
                return stale
            }
            return nil
        }, systemPollInterval: .milliseconds(10))
        let box = NowPlayingStateBox()
        let id = UUID()
        monitor.subscribe(id: id) { _, state in box.append(state) }
        defer { monitor.unsubscribe(id: id) }
        let requested = await waitUntil { reads.withLock { $0 } == 1 }
        try #require(requested)
        monitor.playerDidTerminate(bundleID: "com.colliderli.iina")
        await gate.open()
        let settled = await waitUntil { reads.withLock { $0 } >= 2 }
        try #require(settled)
        #expect(!box.states.contains { $0.title == "Departed Track" })
    }

}

// MARK: - Playback notification fixtures

private enum Fixture {
    static let spotifyName = "com.spotify.client.PlaybackStateChanged"
    static let musicName = "com.apple.Music.playerInfo"
    static let itunesAlias = "com.apple.iTunes.playerInfo"

    static var spotifyPlaying: [AnyHashable: Any] { [
        "Album": "機動戦士ガンダム 閃光のハサウェイ オリジナル・サウンドトラック",
        "Album Artist": "Sawano Hiroyuki",
        "Artist": "Sawano Hiroyuki",
        "Disc Number": 1,
        "Duration": 311093,
        "Has Artwork": true,
        "Name": "CC···12yl",
        "Play Count": 0,
        "Playback Position": 66.038,
        "Player State": "Playing",
        "Popularity": 29,
        "Track ID": "spotify:track:22ALg0cH8ADNGb9eK3RFCo",
        "Track Number": 4,
    ] }

    /// Paused frame re-sends all 13 keys; only state + position move.
    static var spotifyPaused: [AnyHashable: Any] {
        var frame = spotifyPlaying
        frame["Player State"] = "Paused"
        frame["Playback Position"] = 68.145
        return frame
    }

    static var musicPlaying: [AnyHashable: Any] { [
        "Album": "ENDROLL",
        "Artist": "Yoohei Kawakami",
        "Genre": "Music",
        "Library PersistentID": 375053631865832198,
        "Name": "ENDROLL",
        "PersistentID": -7452835085963532966,
        "Player State": "Playing",
        "Total Time": 182000,
    ] }

    /// Single-key frames: bare `Player State`, no metadata.
    static var musicPausedSingleKey: [AnyHashable: Any] { ["Player State": "Paused"] }
    static var musicStoppedSingleKey: [AnyHashable: Any] { ["Player State": "Stopped"] }
}

// MARK: - Recording plumbing

private final class NowPlayingStateBox: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [MonitorNowPlayingState]())

    func append(_ state: MonitorNowPlayingState?) {
        guard let state else { return }
        lock.withLock { $0.append(state) }
    }

    var states: [MonitorNowPlayingState] { lock.withLock { $0 } }
    var titles: [String] { states.map(\.title) }
    var count: Int { states.count }
}

private actor RecordingNowPlayingSink: MonitorSnapshotSink {
    let box = NowPlayingStateBox()
    func updateSystem(_ snapshot: MonitorSystemSnapshot) async {}
    func updateAgents(sourceID: String, sessions: [MonitorAgentSessionState]) async {}
    func updateHealth(_ health: MonitorSourceHealth) async {}
    func updateNowPlaying(_ state: MonitorNowPlayingState?) async { box.append(state) }
}

private actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private actor GatedNowPlayingSink: MonitorSnapshotSink {
    let box = NowPlayingStateBox()
    private let gate: Gate
    private let blockingTitle: String

    init(gate: Gate, blockingTitle: String) {
        self.gate = gate
        self.blockingTitle = blockingTitle
    }

    func updateSystem(_ snapshot: MonitorSystemSnapshot) async {}
    func updateAgents(sourceID: String, sessions: [MonitorAgentSessionState]) async {}
    func updateHealth(_ health: MonitorSourceHealth) async {}
    func updateNowPlaying(_ state: MonitorNowPlayingState?) async {
        box.append(state)
        if state?.title == blockingTitle { await gate.wait() }
    }
}

@MainActor
private func makeMonitor(running: Set<String> = []) -> NowPlayingMonitor {
    NowPlayingMonitor(registersObservers: false, runningBundleIDs: { running })
}

/// Fixtures carry real track IDs; an offline fetcher keeps these tests off
/// the network (and off the shared fetcher's caches).
private func offlineFetcher() -> NowPlayingArtworkFetcher {
    NowPlayingArtworkFetcher(transport: { _ in throw URLError(.notConnectedToInternet) }, artworkURLProvider: { _ in nil })
}

/// Suspending the main actor lets the host app's main run loop spin, which is
/// what delivers DNC notifications.
@MainActor
private func waitUntil(
    timeout: TimeInterval = 5,
    _ condition: () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { return false }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return true
}

// MARK: - userInfo → state mapping

@Suite("Now Playing userInfo mapping")
struct NowPlayingMappingTests {
    @MainActor
    @Test("Wrongly-typed values degrade to absent fields")
    func typeAnomaliesDegradeGracefully() {
        let monitor = makeMonitor(running: [])
        // Numeric Name == no usable title == no publish.
        monitor.ingest(
            name: Fixture.spotifyName,
            userInfo: ["Name": 42, "Player State": "Playing"]
        )
        #expect(monitor.currentState.phase == .noPlayer)

        monitor.ingest(
            name: Fixture.spotifyName,
            userInfo: [
                "Name": "Odd Types",
                "Player State": "Playing",
                "Duration": "311093",
                "Playback Position": "66.038",
            ]
        )
        let state = monitor.currentState
        #expect(state.title == "Odd Types")
        #expect(state.duration == nil)
        #expect(state.position == nil)
    }
}

// MARK: - Multi-player arbitration (invariant 3)

@Suite("Now Playing arbitration")
struct NowPlayingArbitrationTests {
    @MainActor
    @Test("Current pausing hands over to the still-playing player")
    func pauseHandsOverToPlayingPlayer() {
        let monitor = makeMonitor()
        monitor.ingest(name: Fixture.musicName, userInfo: Fixture.musicPlaying)
        monitor.ingest(name: Fixture.spotifyName, userInfo: Fixture.spotifyPlaying)
        #expect(monitor.currentState.playerBundleID == "com.spotify.client")

        monitor.ingest(name: Fixture.spotifyName, userInfo: Fixture.spotifyPaused)
        #expect(monitor.currentState.playerBundleID == "com.apple.Music")
        #expect(monitor.currentState.phase == .playing)
    }

    @MainActor
    @Test("A force-killed player is cleared like a Stopped frame")
    func terminationClearsPlayer() {
        let monitor = makeMonitor(running: [])
        monitor.ingest(name: Fixture.spotifyName, userInfo: Fixture.spotifyPlaying)
        monitor.ingest(name: Fixture.musicName, userInfo: Fixture.musicPlaying)

        monitor.playerDidTerminate(bundleID: "com.spotify.client")
        #expect(monitor.currentState.playerBundleID == "com.apple.Music")

        monitor.playerDidTerminate(bundleID: "com.apple.Music")
        #expect(monitor.currentState.phase == .noPlayer)

        monitor.playerDidTerminate(bundleID: "com.example.other")
        #expect(monitor.currentState.phase == .noPlayer)
    }
}

// MARK: - Source lifecycle + observer residency

@Suite("Now Playing source")
struct NowPlayingSourceTests {
    @MainActor
    @Test("a new track does not inherit the previous track's playhead")
    func newTrackDoesNotInheritPosition() async {
        let monitor = makeMonitor()
        monitor.ingest(name: Fixture.musicName, userInfo: Fixture.musicPlaying)

        let sink = RecordingNowPlayingSink()
        let source = NowPlayingSource(
            monitor: monitor,
            artworkFetcher: offlineFetcher(),
            audioReactive: false,
            positionProvider: { _ in 42 },
            positionPollInterval: .seconds(30)
        )
        await source.start(sink: sink)
        #expect(await waitUntil { sink.box.states.contains { $0.position == 42 } })

        var second = Fixture.musicPlaying
        second["Artist"] = "Someone else entirely"
        monitor.ingest(name: Fixture.musicName, userInfo: second)

        #expect(await waitUntil { sink.box.states.last?.artist == "Someone else entirely" })
        let firstNewTrack = sink.box.states.first(where: { $0.artist == "Someone else entirely" })
        // The first publication precedes the new poll; a later reply may legitimately be 42 again.
        #expect(firstNewTrack?.position == nil)
        await source.stop()
    }

    @MainActor
    @Test("a frame that resumes after a newer one published writes nothing")
    func staleFrameDoesNotOverwriteNewerState() async {
        let counter = DemandCounter()
        let gate = Gate()
        let sink = GatedNowPlayingSink(gate: gate, blockingTitle: "Stale A")
        let monitor = makeMonitor()
        let source = NowPlayingSource(
            monitor: monitor,
            artworkFetcher: offlineFetcher(),
            audioDemand: { counter.apply($0) },
            positionProvider: { _ in nil }
        )
        await source.start(sink: sink)

        monitor.ingest(
            name: Fixture.spotifyName,
            userInfo: ["Name": "Stale A", "Player State": "Paused"]
        )
        #expect(await waitUntil { sink.box.titles.contains("Stale A") })

        monitor.ingest(
            name: Fixture.spotifyName,
            userInfo: ["Name": "Fresh B", "Player State": "Playing"]
        )
        #expect(await waitUntil { counter.held == 1 })

        await gate.open()
        // Settle, then assert A's resume left B's demand alone.
        _ = await waitUntil(timeout: 0.5) { false }
        #expect(counter.held == 1, "a stale frame released the newer frame's capture retain")
        #expect(sink.box.titles.last == "Fresh B")

        await source.stop()
    }

}

// MARK: - Demand graph through the production path

@Suite("Now Playing demand graph")
struct NowPlayingDemandGraphTests {
    @MainActor
    @Test("Reduce Motion withholds audio capture and keeps the saved preference", .timeLimit(.minutes(1)))
    func reduceMotionWithholdsAudioCapture() async {
        let runtime = makeRuntime()
        let controller = OverlayController(runtime: runtime)
        controller.debugReduceMotionOverride = true
        let music = MusicOverlayConfiguration(enabled: true, level: .front)
        #expect(NowPlayingOptions(music.options).audioReactive, "precondition: the layer asks for reactive effects")
        controller.apply(
            overlay: MonitorOverlayConfiguration(enabled: false, level: .front, music: music),
            screenID: 93,
            screenFrame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )
        await controller.waitUntilRuntimeSettled()

        #expect(await runtime.debugActiveOptions?.music == true)
        #expect(await runtime.debugActiveOptions?.musicAudioReactive == false, "capture runs with no layer drawing it")
        #expect(controller.music(screenID: 93).map { NowPlayingOptions($0.options).audioReactive } == true)

        controller.debugReduceMotionOverride = false
        await controller.waitUntilRuntimeSettled()
        #expect(await runtime.debugActiveOptions?.musicAudioReactive == true, "turning Reduce Motion off must bring capture back")

        controller.teardownAll()
        await controller.waitUntilRuntimeSettled()
        await runtime.shutdown()
    }

    /// nil factory override → the runtime reads the real MainActor registry
    /// that `OverlayController.apply` populates via `registerDefaultFactories`.
    private func makeRuntime() -> Runtime {
        Runtime(
            grants: MonitorGrantAccess(
                resolveRoots: { (claude: nil, codex: nil) },
                release: {}
            ),
            sourceFactories: nil
        )
    }
}

@MainActor
private final class DemandCounter {
    private(set) var held = 0
    private(set) var transitions = 0
    func apply(_ wanted: Bool) {
        held += wanted ? 1 : -1
        transitions += 1
    }
}

// MARK: - Cold-launch AppleScript seed

@Suite("Now Playing launch seed")
struct NowPlayingLaunchSeedTests {
    @MainActor
    @Test("A notification that raced in beats the seed")
    func realNotificationWinsOverSeed() {
        let monitor = makeMonitor(running: ["com.spotify.client"])
        monitor.ingest(name: Fixture.spotifyName, userInfo: Fixture.spotifyPlaying)
        let before = monitor.currentState
        monitor.applyLaunchSeed(
            NowPlayingMonitor.LaunchSeed(phase: .paused, title: "Stale Seed"),
            bundleID: "com.spotify.client"
        )
        #expect(monitor.currentState.title == before.title, "the seed must never rewind a live record")
    }

    @MainActor
    @Test(
        "A snapshot answered after its player quit or stopped does not bring the track back",
        .timeLimit(.minutes(1)),
        arguments: [true, false]
    )
    func lateSeedAfterDepartureIsDropped(terminates: Bool) async {
        let gate = Gate()
        let spotifyAsked = OSAllocatedUnfairLock(initialState: false)
        let monitor = NowPlayingMonitor(
            registersObservers: false,
            runningBundleIDs: { ["com.spotify.client", "com.apple.Music"] },
            launchSnapshotProvider: { bundleID in
                guard bundleID == "com.spotify.client" else { return "playing\nMusic Track\n" }
                spotifyAsked.withLock { $0 = true }
                await gate.wait()
                return "playing\nRedbone\nChildish Gambino\n"
            }
        )
        let box = NowPlayingStateBox()
        monitor.subscribe(id: UUID()) { _, state in box.append(state) }
        #expect(await waitUntil { spotifyAsked.withLock { $0 } })

        if terminates {
            monitor.playerDidTerminate(bundleID: "com.spotify.client")
        } else {
            monitor.ingest(name: Fixture.spotifyName, userInfo: ["Player State": "Stopped"])
        }
        await gate.open()
        // Music is asked after Spotify, so its seed landing means Spotify's answer was already handled.
        #expect(await waitUntil { box.states.last?.playerBundleID == "com.apple.Music" })
        monitor.playerDidTerminate(bundleID: "com.apple.Music")

        #expect(monitor.currentState.phase == .awaitingFirstEvent, "the departed player's Playing seed would be restored")
    }
}
