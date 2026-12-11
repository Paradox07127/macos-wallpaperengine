import os
import Testing
@testable import LiveWallpaper

/// Shared by the script-runtime tests.
/// One-shot: hands out its frame on the first pull, nil afterwards, so later snapshots
/// exercise the broker's cached copy.
final class SpectrumAnalyzerStub: AudioSpectrumAnalyzing, @unchecked Sendable {
    private let pending: OSAllocatedUnfairLock<AudioSpectrumFrame?>

    init(_ frame: AudioSpectrumFrame) {
        pending = OSAllocatedUnfairLock(initialState: frame)
    }

    func analyzeIfDue(nowNanos: UInt64) -> AudioSpectrumFrame? {
        pending.withLock { state in
            defer { state = nil }
            return state
        }
    }
}

@Suite("Audio spectrum broker")
struct AudioSpectrumBrokerTests {
    /// The renderer and the Monitor bars are drawn against a 0...1 domain; only the web
    /// visualizer, whose contract allows more, asks for the unsaturated value.
    @Test("Bins above one survive storage and only the opt-out snapshot shows them")
    func binsAboveOneOnlySurviveTheUnclampedSnapshot() {
        let broker = AudioSpectrumBroker()
        broker.attachAnalyzer(SpectrumAnalyzerStub(AudioSpectrumFrame(
            validatedLeft: [Float](repeating: 1.75, count: AudioSpectrumFrame.binCount),
            validatedRight: [Float](repeating: 0.5, count: AudioSpectrumFrame.binCount),
            timestampNanos: 7
        )))

        let raw = broker.snapshot(clampedTo01: false)
        let clamped = broker.snapshot()

        #expect(raw.left[0] == 1.75)
        #expect(raw.right[0] == 0.5)
        #expect(clamped.left[0] == 1)
        #expect(clamped.right[0] == 0.5)
    }

    @Test("Concurrent attach and snapshot stay memory-safe")
    func concurrentAttachAndSnapshot() async {
        let broker = AudioSpectrumBroker()

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for index in 0 ..< 1000 {
                    let value = Float(index % 2)
                    broker.attachAnalyzer(
                        SpectrumAnalyzerStub(
                            AudioSpectrumFrame(
                                validatedLeft: [value],
                                validatedRight: [value],
                                timestampNanos: UInt64(index)
                            )
                        )
                    )
                }
            }
            group.addTask {
                for _ in 0..<1000 {
                    _ = broker.snapshot()
                }
            }
        }

        #expect(broker.snapshot().left.count == AudioSpectrumFrame.binCount)
    }
}
