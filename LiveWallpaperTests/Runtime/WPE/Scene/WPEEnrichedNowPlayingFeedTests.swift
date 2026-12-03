#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

/// Every test builds its own feed rather than touching `.shared`, and runs with
/// `startsRealSourceForTesting = false`: a real `NowPlayingSource` reads the user's library, which a headless shard must never do.
@MainActor
@Suite("Scene now-playing feed: fan-out, replay, demand")
struct WPEEnrichedNowPlayingFeedTests {
    /// The feed's handler is `@Sendable`, so a test cannot append to a local `var` from inside it;
    /// the lock — not the main-actor timing — is what makes this `@unchecked Sendable` sound.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(ordinal: UInt64, title: String)] = []

        var ordinals: [UInt64] {
            lock.withLock { entries.map(\.ordinal) }
        }

        var titles: [String] {
            lock.withLock { entries.map(\.title) }
        }

        func record(_ ordinal: UInt64, _ state: MonitorNowPlayingState) {
            lock.withLock { entries.append((ordinal, state.title)) }
        }
    }

    private static func makeFeed() -> WPEEnrichedNowPlayingFeed {
        let feed = WPEEnrichedNowPlayingFeed()
        feed.startsRealSourceForTesting = false
        return feed
    }

    private static func track(_ title: String) -> MonitorNowPlayingState {
        MonitorNowPlayingState(phase: .playing, title: title)
    }

    @Test("The source runs exactly while at least one subscriber wants it")
    func demandIsReferenceCounted() {
        let feed = Self.makeFeed()
        let first = UUID()
        let second = UUID()
        #expect(!feed.isSourceRunningForTesting)

        feed.subscribe(id: first) { _, _ in }
        #expect(feed.isSourceRunningForTesting)
        feed.subscribe(id: second) { _, _ in }
        #expect(feed.isSourceRunningForTesting)

        feed.unsubscribe(id: first)
        #expect(feed.isSourceRunningForTesting, "the source stopped while a subscriber still wanted it")
        feed.unsubscribe(id: second)
        #expect(!feed.isSourceRunningForTesting, "the last unsubscribe left the source running")
    }

    @Test("A stopped source cannot publish into a restarted feed")
    func lateSourceDeliveryCannotCrossRestart() {
        let feed = Self.makeFeed()
        let first = UUID()
        feed.subscribe(id: first) { _, _ in }
        let oldDelivery = feed.sourceDeliveryForTesting()
        feed.unsubscribe(id: first)

        let received = Recorder()
        feed.subscribe(id: UUID()) { received.record($0, $1) }
        let currentDelivery = feed.sourceDeliveryForTesting()
        currentDelivery(Self.track("current"))
        oldDelivery(Self.track("stale"))

        let replayed = Recorder()
        feed.subscribe(id: UUID()) { replayed.record($0, $1) }
        #expect(received.titles == ["current"])
        #expect(received.ordinals == [1])
        #expect(replayed.titles == ["current"])
    }
}
#endif
