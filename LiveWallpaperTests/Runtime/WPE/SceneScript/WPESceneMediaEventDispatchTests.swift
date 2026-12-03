import CoreGraphics
import Foundation
import ImageIO
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Testing
import UniformTypeIdentifiers

/// Nothing in this file may reach `NowPlayingMonitor.shared`, which observes the user's real Spotify/Music via DistributedNotificationCenter.
@MainActor
final class FakeNowPlayingSource: WPENowPlayingEventSource {
    private var handlers: [UUID: @Sendable (UInt64, MonitorNowPlayingState) -> Void] = [:]
    private var ordinal: UInt64 = 0

    var subscriberCount: Int {
        handlers.count
    }
    private(set) var replayedState = MonitorNowPlayingState(phase: .noPlayer, title: "")

    func subscribe(id: UUID, handler: @escaping @Sendable (UInt64, MonitorNowPlayingState) -> Void) {
        handlers[id] = handler
        // Mirrors NowPlayingMonitor: subscribing replays current state at once.
        handler(ordinal, replayedState)
    }

    func unsubscribe(id: UUID) {
        handlers.removeValue(forKey: id)
    }

    func push(_ state: MonitorNowPlayingState) {
        replayedState = state
        ordinal += 1
        for handler in handlers.values { handler(ordinal, state) }
    }

    /// Same state, next ordinal — the diff gate must swallow this.
    func repush() {
        push(replayedState)
    }
}

@Suite("WPE shared media events", .serialized)
@MainActor
struct WPESceneMediaEventDispatchTests {
    @Test("An unchanged snapshot delivered twice calls each handler once")
    func unchangedSnapshotIsNotRedelivered() {
        var gate = WPESceneMediaDiffGate()
        let playing = WPESceneMediaSnapshot(
            state: .playing,
            properties: WPESceneMediaProperties(title: "Redbone", artist: "Gambino")
        )
        // First delivery after load forces all three events.
        #expect(gate.events(for: playing).count == 3)
        #expect(gate.events(for: playing).isEmpty)

        var paused = playing
        paused.state = .paused
        #expect(gate.events(for: paused) == [.playbackChanged(.paused)])

        var nextTrack = paused
        nextTrack.properties?.title = "Sober"
        #expect(
            gate.events(for: nextTrack)
                == [.propertiesChanged(nextTrack.properties)]
        )
        #expect(gate.events(for: nextTrack).isEmpty)
    }

    @Test("A cold launch withholds every event until the source actually reports")
    func awaitingFirstEventWithholdsEverything() {
        var gate = WPESceneMediaDiffGate()

        // Cold launch: nothing has been reported yet — that is the ABSENCE of an observation, not a "stopped" one.
        let awaiting = WPESceneMediaSnapshot(
            MonitorNowPlayingState(phase: .awaitingFirstEvent, title: "")
        )
        #expect(gate.events(for: awaiting).isEmpty)
        #expect(gate.events(for: awaiting).isEmpty, "replays of the unknown state stay silent")

        let playing = WPESceneMediaSnapshot(
            MonitorNowPlayingState(phase: .playing, title: "Into the Sky")
        )
        let first = gate.events(for: playing)
        #expect(first.contains(.playbackChanged(.playing)))
        #expect(first.contains { if case .propertiesChanged = $0 { return true }; return false })
        #expect(first.contains { if case .thumbnailChanged = $0 { return true }; return false })

        // Control: a genuine "no player is running" IS a real state, and still
        // reaches the scene on first delivery.
        var noPlayerGate = WPESceneMediaDiffGate()
        let noPlayer = WPESceneMediaSnapshot(
            MonitorNowPlayingState(phase: .noPlayer, title: "")
        )
        #expect(noPlayerGate.events(for: noPlayer).contains(.playbackChanged(.stopped)))
    }

    // MARK: - 9. Colour extraction on synthetic images

    /// sRGB PNG bytes, built here so the corpus is not involved.
    private static func image(
        width: Int,
        height: Int,
        pixel: (Int, Int) -> SIMD3<Double>
    ) throws -> Data {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let color = pixel(x, y)
                let index = (y * width + x) * 4
                bytes[index] = UInt8((color.x * 255).rounded())
                bytes[index + 1] = UInt8((color.y * 255).rounded())
                bytes[index + 2] = UInt8((color.z * 255).rounded())
                bytes[index + 3] = 255
            }
        }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private static func solidImage(_ color: SIMD3<Double>) throws -> Data {
        try image(width: 64, height: 64) { _, _ in color }
    }

    @Test("highContrastColor is white on a dark primary and black on a light one")
    func highContrastFollowsTheContrastRatio() throws {
        let dark = SIMD3<Double>(0.05, 0.05, 0.12)
        let light = SIMD3<Double>(0.95, 0.93, 0.80)
        #expect(WPEMediaArtworkPalette.highContrastColor(against: dark) == SIMD3<Double>(1, 1, 1))
        #expect(WPEMediaArtworkPalette.highContrastColor(against: light) == SIMD3<Double>(0, 0, 0))

        let darkPalette = try #require(WPEMediaArtworkPalette.palette(from: Self.solidImage(dark)))
        #expect(darkPalette.highContrastColor == SIMD3<Double>(1, 1, 1))
        #expect(darkPalette.textColor == darkPalette.highContrastColor)
        let lightPalette = try #require(WPEMediaArtworkPalette.palette(from: Self.solidImage(light)))
        #expect(lightPalette.highContrastColor == SIMD3<Double>(0, 0, 0))
        #expect(lightPalette.textColor == lightPalette.highContrastColor)
    }

    /// The delivery clock, injected so an interpolated position is deterministic.
    /// Nothing here may consult the wall clock: the assertion is an exact number.
    @MainActor
    private final class FakeClock {
        var now: Double
        init(now: Double) { self.now = now }
    }

    private func timelineEvents(in events: [WPESceneMediaEvent]) -> [WPESceneMediaTimeline] {
        events.compactMap { event in
            if case let .timelineChanged(timeline) = event { return timeline }
            return nil
        }
    }

    private func dispatcher(
        _ source: FakeNowPlayingSource,
        clock: FakeClock
    ) throws -> WPESceneMediaEventDispatcher {
        let dispatcher = WPESceneMediaEventDispatcher(source: source, now: { clock.now })
        dispatcher.mailbox.beginParityGeneration(1)
        let configured = dispatcher.configureParity(generation: 1, device: nil, textureDemand: false, onChange: {})
        try #require(configured)
        return dispatcher
    }

    /// A raw `position` can be up to ~5s stale (Apple Music reports none, a 5s poll fills it in), so delivering it raw would lag every progress bar.
    @Test("While playing, the delivered position is advanced to the delivery clock")
    func positionIsInterpolatedWhilePlaying() throws {
        let source = FakeNowPlayingSource()
        let clock = FakeClock(now: 1_000)
        let dispatcher = try dispatcher(source, clock: clock)
        defer { dispatcher.stop() }
        _ = dispatcher.mailbox.drainParityInputs(generation: 1)

        clock.now = 1_007
        source.push(MonitorNowPlayingState(
            phase: .playing,
            title: "Redbone",
            duration: 300,
            position: 12,
            positionSampledAt: 1_000
        ))
        #expect(
            timelineEvents(in: dispatcher.mailbox.drainParityInputs(generation: 1).flatMap(\.events))
                == [WPESceneMediaTimeline(position: 19, duration: 300)]
        )
    }

}
