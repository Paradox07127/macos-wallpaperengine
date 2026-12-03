import os
import XCTest
@testable import LiveWallpaper

/// Never let a real Apple Event out of this file: it would raise an Automation
/// consent dialog and drive the user's player. Every case injects a fake executor.
@MainActor
final class NowPlayingControllerTests: XCTestCase {
    func testUncertainSystemFailureNeverRetriesAnAppleScriptToggle() async {
        let recorder = Recorder()
        let controller = NowPlayingController(executor: recorder.executor, systemExecutor: { _, _ in throw URLError(.timedOut) })
        var state = MonitorNowPlayingState(phase: .playing, title: "Fixture")
        state.playerBundleID = Self.spotify
        state.isSystemMedia = true
        state.systemPlayerID = "owned-player"
        state.systemCommands = [2]
        let uncertain = await controller.send(.playPause, for: state)
        XCTAssertEqual(failure(uncertain), .systemFailed)
        XCTAssertTrue(recorder.scripts.isEmpty)
        XCTAssertEqual(controller.authorization(for: Self.spotify), .notDetermined)
    }

    func testExplicitCommandRechecksDeniedAuthorization() async {
        let recorder = Recorder()
        let permission = Locked<OSStatus>(NowPlayingController.Status.notPermitted)
        let controller = makeController(recorder, probe: { _ in permission.value })
        recorder.fail(status: NowPlayingController.Status.notPermitted)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let denied = await controller.send(.playPause, to: Self.spotify, now: start)
        XCTAssertEqual(failure(denied), .notAuthorized)

        permission.mutate { $0 = noErr }
        recorder.succeed()
        let retried = await controller.send(.playPause, to: Self.spotify, now: start.addingTimeInterval(1))
        XCTAssertTrue(succeeded(retried))
        XCTAssertEqual(controller.authorization(for: Self.spotify), .authorized)
        XCTAssertEqual(recorder.scripts.count, 2)
    }

    private static let spotify = "com.spotify.client"
    private static let music = "com.apple.Music"

    private struct Locked<Value: Sendable>: Sendable {
        private let storage: OSAllocatedUnfairLock<Value>
        init(_ value: Value) { storage = OSAllocatedUnfairLock(initialState: value) }
        var value: Value { storage.withLock { $0 } }
        func mutate<Result: Sendable>(_ body: @Sendable (inout Value) -> Result) -> Result {
            storage.withLock(body)
        }
    }

    private struct Recorder: Sendable {
        struct State: Sendable {
            var scripts: [String] = []
            var outcome: Result<Void, NowPlayingScriptError> = .success(())
        }

        let state = Locked(State())

        var scripts: [String] { state.value.scripts }

        func fail(status: OSStatus, message: String? = nil) {
            state.mutate { $0.outcome = .failure(NowPlayingScriptError(status: status, message: message)) }
        }

        func succeed() {
            state.mutate { $0.outcome = .success(()) }
        }

        var executor: NowPlayingController.Executor {
            let state = self.state
            return { script in
                state.mutate { current in
                    current.scripts.append(script)
                    return current.outcome
                }
            }
        }
    }

    private struct QueryRecorder: Sendable {
        struct State: Sendable {
            var scripts: [String] = []
            var outcome: Result<NowPlayingScriptValue, NowPlayingScriptError> = .success(.number(0))
        }
        let state = Locked(State())
        var scripts: [String] { state.value.scripts }

        func answer(_ value: NowPlayingScriptValue) {
            state.mutate { $0.outcome = .success(value) }
        }
        func fail(status: OSStatus) {
            state.mutate { $0.outcome = .failure(NowPlayingScriptError(status: status, message: nil)) }
        }
        var executor: NowPlayingController.QueryExecutor {
            let state = self.state
            return { script in
                state.mutate { current in
                    current.scripts.append(script)
                    return current.outcome
                }
            }
        }
    }

    private func makeController(
        _ recorder: Recorder,
        queries: QueryRecorder = QueryRecorder(),
        probe: @escaping NowPlayingController.PermissionProbe = { _ in noErr }
    ) -> NowPlayingController {
        NowPlayingController(executor: recorder.executor, queryExecutor: queries.executor, probe: probe)
    }

    /// `-1744` is macOS saying "I would have to ask": nothing may be sent while
    /// that is the answer.
    func testQueryStaysSilentWhileConsentWouldHaveToBeAsked() async {
        let queries = QueryRecorder()
        let controller = makeController(
            Recorder(), queries: queries,
            probe: { _ in NowPlayingController.Status.wouldRequireUserConsent }
        )
        queries.answer(.number(12.5))

        let value = await controller.value(for: .playerPosition, from: Self.music)
        XCTAssertNil(value)
        XCTAssertTrue(queries.scripts.isEmpty)
        XCTAssertEqual(controller.authorization(for: Self.music), .notDetermined)
    }

    /// `Result<Void, _>` is not Equatable (Void is not), so outcomes are read
    /// out rather than compared whole.
    private func failure(
        _ result: Result<Void, NowPlayingControlFailure>
    ) -> NowPlayingControlFailure? {
        guard case let .failure(failure) = result else { return nil }
        return failure
    }

    private func succeeded(_ result: Result<Void, NowPlayingControlFailure>) -> Bool {
        guard case .success = result else { return false }
        return true
    }

    func testUnknownAndMissingBundleIDsNeverReachTheExecutor() async {
        let recorder = Recorder()
        let controller = makeController(recorder)

        let noPlayer = await controller.send(.playPause, to: nil)
        XCTAssertEqual(failure(noPlayer), .noPlayer)

        let unknown = await controller.send(.next, to: "com.example.NotAPlayer")
        XCTAssertEqual(failure(unknown), .unsupportedPlayer)

        XCTAssertTrue(recorder.scripts.isEmpty, "a command escaped for an uncontrollable player")
    }

    // MARK: Authorization

    func testDenialIsRememberedAndStopsFurtherSendsToThatTarget() async {
        let recorder = Recorder()
        recorder.fail(status: NowPlayingController.Status.notPermitted, message: "Not authorized")
        let controller = makeController(recorder, probe: { _ in NowPlayingController.Status.notPermitted })
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        let first = await controller.send(.playPause, to: Self.spotify, now: start)
        XCTAssertEqual(failure(first), .notAuthorized)
        XCTAssertEqual(controller.authorization(for: Self.spotify), .denied)
        XCTAssertEqual(recorder.scripts.count, 1, "the first attempt is what surfaces the denial")

        // Well outside the throttle window, a different command, same player:
        // only the remembered denial can keep this from being sent.
        let second = await controller.send(.next, to: Self.spotify, now: start.addingTimeInterval(60))
        XCTAssertEqual(failure(second), .notAuthorized)
        XCTAssertEqual(recorder.scripts.count, 1, "a denied target kept sending Apple Events")
    }

    func testDenialForOnePlayerDoesNotMuteTheOther() async {
        let recorder = Recorder()
        recorder.fail(status: NowPlayingController.Status.notPermitted, message: "Not authorized")
        let controller = makeController(recorder, probe: { _ in NowPlayingController.Status.notPermitted })
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        _ = await controller.send(.playPause, to: Self.spotify, now: start)
        XCTAssertEqual(controller.authorization(for: Self.spotify), .denied)
        XCTAssertEqual(controller.authorization(for: Self.music), .notDetermined)

        recorder.succeed()
        let toMusic = await controller.send(.next, to: Self.music, now: start.addingTimeInterval(60))
        XCTAssertNil(failure(toMusic), "Music was never denied and must still be sent to")
        XCTAssertEqual(recorder.scripts.count, 2)
        XCTAssertTrue(recorder.scripts[1].contains("Music"), "\(recorder.scripts)")
        XCTAssertEqual(controller.authorization(for: Self.music), .authorized)

        let toSpotify = await controller.send(
            .previous, to: Self.spotify, now: start.addingTimeInterval(120)
        )
        XCTAssertEqual(failure(toSpotify), .notAuthorized)
        XCTAssertEqual(recorder.scripts.count, 2, "\(recorder.scripts)")
    }
}
