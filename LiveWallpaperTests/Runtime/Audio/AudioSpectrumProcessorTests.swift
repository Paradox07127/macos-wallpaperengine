import Foundation
import Testing
@testable import LiveWallpaper

@Suite("Audio spectrum processor")
struct AudioSpectrumProcessorTests {
    @Test("Silence produces all-zero stereo bins")
    func silenceProducesAllZeroStereoBins() throws {
        let processor = AudioSpectrumProcessor()
        let samples = [Float](repeating: 0, count: 2048)

        let frame = try Self.analyzed(processor, left: samples, right: samples, tick: 1)

        #expect(frame.left.count == AudioSpectrumFrame.binCount)
        #expect(frame.right.count == AudioSpectrumFrame.binCount)
        #expect(frame.left.allSatisfy { $0 == 0 })
        #expect(frame.right.allSatisfy { $0 == 0 })
    }

    @Test("Distinct stereo input preserves different left and right spectra")
    func distinctStereoInputPreservesDifferentChannels() throws {
        let processor = AudioSpectrumProcessor()
        let left = Self.sineWave(cycles: 6, amplitude: 0.8)
        let right = Self.sineWave(cycles: 96, amplitude: 0.8)

        let frame = try Self.analyzed(processor, left: left, right: right, tick: 3)

        #expect(frame.left != frame.right)
        #expect(Self.peakIndex(frame.left) != Self.peakIndex(frame.right))
    }

    @Test("Attack rises faster than release falls")
    func attackRisesFasterThanReleaseFalls() throws {
        let processor = AudioSpectrumProcessor()
        let loud = Self.sineWave(cycles: 12, amplitude: 1.0)
        let silence = [Float](repeating: 0, count: 2048)

        let attackFrame = try Self.analyzed(processor, left: loud, right: loud, tick: 4)
        let releaseFrame = try Self.analyzed(processor, left: silence, right: silence, tick: 5)

        let attackPeak = attackFrame.left.max() ?? 0
        let releasePeak = releaseFrame.left.max() ?? 0
        let releaseDrop = attackPeak - releasePeak

        #expect(attackPeak > 0)
        #expect(releasePeak > 0)
        #expect(attackPeak > releaseDrop)
    }

    /// Wallpaper Engine's documented web contract allows bins above 1, so the dB window's top
    /// is a reference point, not a ceiling: past it the same slope keeps going.
    @Test("A signal past the dB window's top runs above one instead of saturating")
    func loudSignalRunsAboveOne() throws {
        let processor = AudioSpectrumProcessor()
        let left = Self.sineWave(cycles: 16, amplitude: 50)
        let right = Self.sineWave(cycles: 24, amplitude: 50)

        let frame = try Self.analyzed(processor, left: left, right: right, tick: 6)

        #expect(Self.isNonNegative(frame.left))
        #expect(Self.isNonNegative(frame.right))
        #expect((frame.left.max() ?? 0) > 1)
        #expect((frame.right.max() ?? 0) > 1)
    }

    @Test("Control: a signal inside the dB window still lands in zero to one")
    func moderateSignalStaysInsideZeroOneRange() throws {
        let processor = AudioSpectrumProcessor()
        let quiet = Self.sineWave(cycles: 16, amplitude: 0.004)

        let frame = try Self.analyzed(processor, left: quiet, right: quiet, tick: 6)

        #expect(Self.isNormalized(frame.left))
        #expect(Self.isNormalized(frame.right))
    }

    @Test("Short and empty buffers are handled without crashing")
    func shortAndEmptyBuffersAreHandledWithoutCrashing() throws {
        let processor = AudioSpectrumProcessor()

        processor.ingest(left: [], right: [], timestampNanos: 7)
        #expect(processor.analyzeIfDue(nowNanos: 7 * AudioSpectrumProcessor.minAnalysisIntervalNanos) == nil)
        let short = try Self.analyzed(processor, left: [0.25, -0.25, .nan], right: [0.5], tick: 8)

        #expect(short.left.count == AudioSpectrumFrame.binCount)
        #expect(short.right.count == AudioSpectrumFrame.binCount)
        #expect(Self.isNormalized(short.left))
        #expect(Self.isNormalized(short.right))
    }

    @Test("Sliding window retains history across smaller-than-FFT callbacks")
    func slidingWindowRetainsHistoryAcrossSmallCallbacks() throws {
        let processor = AudioSpectrumProcessor()

        let silence = [Float](repeating: 0, count: 1024)
        _ = try Self.analyzed(processor, left: silence, right: silence, tick: 10)

        let active = Self.sineWave(cycles: 10, amplitude: 0.8, count: 1024)
        let frame = try Self.analyzed(processor, left: active, right: active, tick: 11)

        #expect(frame.left.contains { $0 > 0 })
        #expect(Self.isNormalized(frame.left))
    }

    @Test("Cached broker frame survives the processor reusing its output buffers")
    func cachedFrameSurvivesProcessorBufferReuse() throws {
        let processor = AudioSpectrumProcessor()
        let broker = AudioSpectrumBroker()

        let loud = Self.sineWave(cycles: 12, amplitude: 1.0)
        let analyzed = try Self.analyzed(processor, left: loud, right: loud, tick: 1)
        let expectedLeft = analyzed.left.map { $0 }
        let expectedRight = analyzed.right.map { $0 }
        #expect(expectedLeft.contains { $0 > 0 })

        // The frame's arrays share storage with the processor's output buffers.
        broker.attachAnalyzer(SpectrumAnalyzerStub(analyzed))
        _ = broker.snapshot(clampedTo01: false)

        let silence = [Float](repeating: 0, count: 2048)
        _ = try Self.analyzed(processor, left: silence, right: silence, tick: 2)

        // Unclamped: this asserts aliasing, so it must compare against the analyzer's own values.
        let snapshot = broker.snapshot(clampedTo01: false)
        #expect(snapshot.left == expectedLeft)
        #expect(snapshot.right == expectedRight)
        #expect(snapshot.timestampNanos == 1)
    }

    private static func analyzed(
        _ processor: AudioSpectrumProcessor, left: [Float], right: [Float], tick: UInt64
    ) throws -> AudioSpectrumFrame {
        processor.ingest(left: left, right: right, timestampNanos: tick)
        return try #require(processor.analyzeIfDue(nowNanos: tick * AudioSpectrumProcessor.minAnalysisIntervalNanos))
    }

    private static func sineWave(cycles: Float, amplitude: Float, count: Int = 2048) -> [Float] {
        (0..<count).map { index in
            amplitude * sinf(2 * Float.pi * cycles * Float(index) / Float(count))
        }
    }

    private static func peakIndex(_ values: [Float]) -> Int {
        values.enumerated().max { lhs, rhs in lhs.element < rhs.element }?.offset ?? -1
    }

    private static func isNormalized(_ values: [Float]) -> Bool {
        values.allSatisfy { value in
            value.isFinite && value >= 0 && value <= 1
        }
    }

    private static func isNonNegative(_ values: [Float]) -> Bool {
        values.allSatisfy { value in
            value.isFinite && value >= 0
        }
    }
}
