import CoreGraphics
import CryptoKit
import ImageIO
@testable import LiveWallpaper
import os
import UniformTypeIdentifiers
import XCTest

final class NowPlayingAccentTests: XCTestCase {
    // MARK: Fixture images (encoded PNG bytes, like real artwork payloads)

    private func pngData(filledWith color: CGColor, side: Int = 64) throws -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try XCTUnwrap(ctx.makeImage())

        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(
            out, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testGarbageDataFallsBackWithoutCrashing() {
        XCTAssertNil(NowPlayingAccent.dominantColor(in: Data([0x00, 0x01, 0x02])))
        XCTAssertNil(NowPlayingAccent.dominantColor(in: Data()))
    }

    @MainActor
    func testArtworkDecodeRefreshesBytesForAStableTrack() async throws {
        let store = NowPlayingArtworkStore.make()
        let red = try pngData(filledWith: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), side: 24)
        let blue = try pngData(filledWith: CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), side: 48)
        let firstResult = await store.value(for: "stable-track", artwork: MonitorNowPlayingArtwork(red))
        let first = try XCTUnwrap(firstResult)
        XCTAssertEqual(first.width, 24)
        let updatedResult = await store.value(for: "stable-track", artwork: MonitorNowPlayingArtwork(blue))
        let updated = try XCTUnwrap(updatedResult)
        XCTAssertEqual(updated.width, 48, "The same track received a different valid cover payload")
        XCTAssertFalse(first === updated)
        let cached = await store.value(for: "stable-track", artwork: MonitorNowPlayingArtwork(blue))
        XCTAssertTrue(updated === cached, "Unchanged cover bytes must reuse the decoded image")
    }

    /// Bytes whose storage reports when the last `Data` referencing it is freed.
    private final class ReleaseProbe: Sendable {
        private let flag = OSAllocatedUnfairLock(initialState: false)

        func data(copying bytes: Data) -> Data {
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: bytes.count, alignment: 1)
            bytes.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: bytes.count)
            return Data(bytesNoCopy: buffer, count: bytes.count, deallocator: .custom { [flag] pointer, _ in
                pointer.deallocate()
                flag.withLock { $0 = true }
            })
        }

        /// The detached worker may drop its copy just after its result is delivered.
        func released() async -> Bool {
            for _ in 0 ..< 50 where !flag.withLock({ $0 }) {
                try? await Task.sleep(for: .milliseconds(20))
            }
            return flag.withLock { $0 }
        }
    }

    @MainActor
    func testArtworkCacheKeepsNoArtworkBytes() async throws {
        let store = NowPlayingArtworkStore.make()
        let red = try pngData(filledWith: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), side: 24)
        let probe = ReleaseProbe()
        let decodedResult = await store.value(for: "track", artwork: MonitorNowPlayingArtwork(probe.data(copying: red)))
        let decoded = try XCTUnwrap(decodedResult)
        let artworkReleased = await probe.released()
        XCTAssertTrue(artworkReleased, "The artwork cache retained the raw artwork bytes")
        XCTAssertTrue(store.cached(for: "track", digest: SHA256.hash(data: Data(red))) === decoded, "Equal bytes in a new buffer must hit the cache")
        let blue = try pngData(filledWith: CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), side: 24)
        XCTAssertNil(store.cached(for: "track", digest: SHA256.hash(data: blue)), "Different bytes for the same track must miss the cache")
    }
}
