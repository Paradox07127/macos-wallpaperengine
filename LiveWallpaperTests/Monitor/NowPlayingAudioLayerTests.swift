import XCTest
@testable import LiveWallpaper

final class NowPlayingAudioLayerTests: XCTestCase {
    private typealias Layer = NowPlayingAudioLayer

    func testReleaseIsFrameRateIndependent() {
        func decayed(steps: Int, dt: TimeInterval) -> Float {
            var value: Float = 1
            for _ in 0..<steps { value = Layer.smoothed(previous: value, target: 0, dt: dt) }
            return value
        }

        let thirty = decayed(steps: 30, dt: 1.0 / 30.0)
        let sixty = decayed(steps: 60, dt: 1.0 / 60.0)
        let fifteen = decayed(steps: 15, dt: 1.0 / 15.0)

        XCTAssertEqual(thirty, sixty, accuracy: 1e-4, "60fps must not decay twice as fast")
        XCTAssertEqual(thirty, fifteen, accuracy: 1e-4, "15fps must not decay half as fast")
        XCTAssertEqual(thirty, pow(Layer.releaseFactor, 30), accuracy: 1e-4)
    }

    func testDriveEnvelopesAreFrameRateIndependent() {
        let loud = [Float](repeating: 0.7, count: 64)
        let quiet = [Float](repeating: 0, count: 64)

        func settled(steps: Int, dt: TimeInterval) -> Layer.Drives {
            var drives = Layer.Drives()
            drives.advance(left: loud, right: loud, dt: dt)
            for _ in 0..<steps { drives.advance(left: quiet, right: quiet, dt: dt) }
            return drives
        }

        let thirty = settled(steps: 30, dt: 1.0 / 30.0)
        let sixty = settled(steps: 60, dt: 1.0 / 60.0)
        XCTAssertEqual(thirty.bassAtt, sixty.bassAtt, accuracy: 1e-4)
        XCTAssertEqual(thirty.midAtt, sixty.midAtt, accuracy: 1e-4)
        XCTAssertEqual(thirty.trebAtt, sixty.trebAtt, accuracy: 1e-4)
    }

    // MARK: Beat detection

    private func flat(_ value: Float) -> [Float] { [Float](repeating: value, count: 64) }

    func testPeriodicSpikesAreDetectedAtTheRightInterval() {
        var detector = Layer.BeatDetector()
        var beats: [TimeInterval] = []
        // A 120 BPM kick: one loud frame every 15 ticks, silence between.
        for frame in 0..<300 {
            let now = Double(frame) / 30
            let bins = frame % 15 == 0 && frame > 0 ? flat(0.9) : flat(0)
            if detector.step(bins: bins, now: now, sensitivity: 1.5) { beats.append(now) }
        }

        XCTAssertGreaterThanOrEqual(beats.count, 15, "a clear kick must be found")
        XCTAssertLessThanOrEqual(beats.count, 20, "one beat per kick, not per frame")
        for index in 1..<beats.count {
            XCTAssertEqual(beats[index] - beats[index - 1], 0.5, accuracy: 0.02, "gap \(index)")
        }
        let last = try? XCTUnwrap(beats.last)
        XCTAssertEqual(detector.pulse(now: last ?? 0), 1, accuracy: 1e-5)
        XCTAssertLessThan(detector.pulse(now: (last ?? 0) + 0.5), 0.1)
    }

    // MARK: Idle parking

    func testShouldIdleTruthTable() {
        XCTAssertFalse(Layer.shouldIdle(fade: 1, silentFor: 60), "visible layers keep ticking")
        XCTAssertFalse(Layer.shouldIdle(fade: 0.5, silentFor: 60))
        XCTAssertFalse(Layer.shouldIdle(fade: 0, silentFor: 0), "audio just stopped")
        XCTAssertFalse(Layer.shouldIdle(fade: 0, silentFor: Layer.idleSilence - 0.01))
        XCTAssertTrue(Layer.shouldIdle(fade: 0, silentFor: Layer.idleSilence))
        XCTAssertTrue(Layer.shouldIdle(fade: 0.0005, silentFor: Layer.idleSilence + 30))
    }
}
