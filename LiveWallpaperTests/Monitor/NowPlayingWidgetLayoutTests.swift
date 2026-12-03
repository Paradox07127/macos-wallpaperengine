import XCTest
@testable import LiveWallpaper
import LiveWallpaperCore

final class NowPlayingWidgetLayoutTests: XCTestCase {
    private typealias Layout = NowPlayingWidgetLayout
    private typealias Component = NowPlayingWidgetLayout.Component
    private typealias Style = NowPlayingWidgetView.Style

    // MARK: Fixtures (the three acceptance shapes from the plan)

    /// Spotify while playing: every field present.
    private func fullState() -> MonitorNowPlayingState {
        var state = MonitorNowPlayingState(phase: .playing, title: "ENDROLL")
        state.artist = "Yoohei Kawakami"
        state.album = "Q&A"
        state.duration = 245
        state.position = 61.5
        state.positionSampledAt = 1_700_000_000
        state.trackID = "player:track:abc123"
        state.artwork = Data([0xFF, 0xD8, 0xFF])
        return state
    }

    /// Apple Music shape: duration but no position, no track ID, no artwork.
    private func durationOnlyState() -> MonitorNowPlayingState {
        var state = MonitorNowPlayingState(phase: .playing, title: "ENDROLL")
        state.artist = "Yoohei Kawakami"
        state.album = "Q&A"
        state.duration = 245
        return state
    }

    /// Options default to "user wants everything".
    private func resolve(
        _ state: MonitorNowPlayingState?,
        _ size: MusicOverlaySize,
        _ style: Style,
        isEditing: Bool = false,
        reduceMotion: Bool = false,
        options: NowPlayingOptions = NowPlayingOptions(),
        canControl: Bool = false,
        hovering: Bool = false,
        hasLyrics: Bool = false
    ) -> Layout {
        var options = options
        options.style = style
        return Layout.resolve(
            state: state, size: size, options: options, isEditing: isEditing,
            reduceMotion: reduceMotion, canControl: canControl, hovering: hovering,
            hasLyrics: hasLyrics
        )
    }

    func testReduceMotionFreezesMotionWhilePlaying() {
        let layout = resolve(fullState(), .medium, .vinyl, reduceMotion: true)
        XCTAssertTrue(layout.renders)
        XCTAssertFalse(layout.motion)
        XCTAssertFalse(layout.dimmed)
    }

    // MARK: Scrub

    func testSeekableNeedsProgressIntentControlAndDuration() {
        XCTAssertTrue(resolve(fullState(), .large, .poster, canControl: true).seekable)

        var noSeek = NowPlayingOptions()
        noSeek.seekOnProgressDrag = false
        XCTAssertFalse(resolve(fullState(), .large, .poster, options: noSeek, canControl: true).seekable)

        var noProgress = NowPlayingOptions()
        noProgress.showProgress = false
        XCTAssertFalse(
            resolve(fullState(), .large, .poster, options: noProgress, canControl: true).seekable
        )

        XCTAssertFalse(
            resolve(fullState(), .large, .poster, canControl: false).seekable,
            "a player we cannot drive offered a scrub"
        )

        XCTAssertFalse(resolve(durationOnlyState(), .large, .poster, canControl: true).seekable)

        var noDuration = fullState()
        noDuration.duration = nil
        XCTAssertFalse(
            resolve(noDuration, .large, .poster, canControl: true).seekable,
            "a scrub without a duration has no scale"
        )
    }

    // MARK: Seek outcome

    private static let landedAt = Date(timeIntervalSince1970: 1_700_000_000)

    private func outcome(
        _ failure: NowPlayingControlFailure?,
        committed: String = "track-a",
        current: String = "track-a"
    ) -> NowPlayingWidgetLayout.SeekOutcome {
        NowPlayingWidgetLayout.seekOutcome(
            failure: failure, committedKey: committed, currentKey: current,
            seconds: 42, landedAt: Self.landedAt
        )
    }

    func testSeekLandingOnAnotherTrackIsIgnored() {
        XCTAssertEqual(outcome(nil, current: "track-b"), .ignore)
        XCTAssertEqual(outcome(.throttled, current: "track-b"), .ignore)
        XCTAssertEqual(outcome(.notAuthorized, current: "track-b"), .ignore)
    }
}
