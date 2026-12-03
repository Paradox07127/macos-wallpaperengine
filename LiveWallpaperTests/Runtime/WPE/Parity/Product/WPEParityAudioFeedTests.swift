#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Testing

struct WPEParityAudioFeedTests {
    private let sine = (0 ..< 2048).map { Float(0.5 * sin(2 * Double.pi * 100 * Double($0) / 2089)) }

    private func capturingBroker() -> AudioSpectrumBroker {
        let processor = AudioSpectrumProcessor(configuration: .init(sampleRate: 48000))
        processor.ingest(left: sine, right: sine, timestampNanos: 1)
        let broker = AudioSpectrumBroker()
        broker.attachAnalyzer(processor)
        return broker
    }

    @Test("A capturing feed publishes the WPE provider's raw bins over the newest samples")
    func capturingFeedPublishesProviderBins() throws {
        var feed = WPEParityAudioFeed()
        let published = feed.frame(broker: capturingBroker(), isCapturing: true)
        let frame = try #require(published)

        let peak = frame.left.indices.max { frame.left[$0] < frame.left[$1] }
        #expect(peak == 40)
        let newest = Array(sine.suffix(1392))
        let expected = WPEParityAudioProvider(sampleRate: 48000).bins(left: newest, right: newest)
        #expect(abs(frame.left[40] - expected[40]) <= 1e-4)
    }

    @Test("No capture publishes no audio")
    func idleFeedIsNil() {
        var feed = WPEParityAudioFeed()
        let published = feed.frame(broker: capturingBroker(), isCapturing: false)
        #expect(published == nil)
    }

    @Test("Capture format changes retain the WPE sample window and the visualizer's original FFT")
    func captureWindowsFollowDeviceRate() throws {
        let broker = AudioSpectrumBroker()
        var feed = WPEParityAudioFeed()
        for rate in [48000.0, 96000.0, 192_000.0, 48000.0] {
            let capture = AudioSpectrumProcessor(captureSampleRate: rate)
            let visualizer = AudioSpectrumProcessor(configuration: .init(sampleRate: Float(rate)))
            broker.attachAnalyzer(capture)
            let provider = WPEParityAudioProvider(sampleRate: rate)
            let left = (0 ..< 17521).map { Float(0.4 * sin(2 * Double.pi * 2300 * Double($0) / rate)) }
            let right = (0 ..< 17521).map { Float(0.2 * cos(2 * Double.pi * 800 * Double($0) / rate)) }
            let first = provider.frameSamples - 1
            for range in [0 ..< first, first ..< left.count] {
                let l = Array(left[range]), r = Array(right[range])
                capture.ingest(left: l, right: r, timestampNanos: UInt64(range.upperBound))
                visualizer.ingest(left: l, right: r, timestampNanos: UInt64(range.upperBound))
                if range.upperBound == first {
                    let partial = feed.frame(broker: broker, isCapturing: true)
                    #expect(partial == nil)
                }
            }
            let published = feed.frame(broker: broker, isCapturing: true)
            let frame = try #require(published)
            let expected = provider.bins(left: Array(left.suffix(provider.frameSamples)),
                                         right: Array(right.suffix(provider.frameSamples)))
            #expect(frame.left + frame.right == expected)
            let actual = try #require(capture.analyzeIfDue(nowNanos: 1))
            let reference = try #require(visualizer.analyzeIfDue(nowNanos: 1))
            #expect(actual == reference)
        }
    }
}
#endif
