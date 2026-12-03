import Foundation
@testable import LiveWallpaperCore
import Testing

@Suite("FrameRateLimit target resolution")
struct FrameRateLimitTargetResolutionTests {
    /// Video remains bounded by the source file as well as the display.
    @Test("Video is bounded by the file and by the panel, not quantised by either")
    func videoClampsToTheSourceAndPanel() {
        #expect(FrameRateLimit.fps60.videoFrameRate(forRefreshRate: 144, sourceFrameRate: 120) == 60)
        #expect(FrameRateLimit.fps60.videoFrameRate(forRefreshRate: 144, sourceFrameRate: 30) == 30)
        #expect(FrameRateLimit.fps15.videoFrameRate(forRefreshRate: 144, sourceFrameRate: 30) == 15)
        #expect(FrameRateLimit.matchDisplay.videoFrameRate(forRefreshRate: 60, sourceFrameRate: 120) == 60)
    }
}

@Suite("FrameRateLimit decoding")
struct FrameRateLimitDecodingTests {
    private func decode(_ raw: Int) throws -> FrameRateLimit {
        try JSONDecoder().decode(FrameRateLimit.self, from: JSONEncoder().encode(raw))
    }

    @Test("Absolute-era raw values keep their rate")
    func absoluteEraValues() throws {
        #expect(try decode(0) == .matchDisplay)
        #expect(try decode(60) == .fps60)
        #expect(try decode(30) == .fps30)
        #expect(try decode(24) == .fps24)
        #expect(try decode(15) == .fps15)
    }

    /// Legacy `full` must decode to `matchDisplay`, not `fps60`: mapping it to 60 would
    /// drop every 120/240 Hz display to 60 on the first launch after the change.
    @Test("Divisor-era raw values do not lower a high-refresh display on their own")
    func divisorEraValues() throws {
        #expect(try decode(1) == .matchDisplay)
        #expect(try decode(2) == .fps30)
        #expect(try decode(3) == .fps15)
        #expect(try decode(4) == .fps15)
    }

    @Test("An unknown raw value falls back to the panel's own rate")
    func unknownValue() throws {
        #expect(try decode(-5) == .matchDisplay)
        #expect(try decode(Int(Int32.min)) == .matchDisplay)
    }
}
