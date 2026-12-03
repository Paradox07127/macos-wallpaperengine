#if !LITE_BUILD && DEBUG
import Foundation
import ImageIO
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import XCTest

/// TEXS frame durations as decoded, and the shared sheet playback every draw binding a sheet reads.
final class WPETexAnimationClockTests: XCTestCase {
    private static let defaultDuration = 1.0 / WPETexAnimationTrack.defaultFrameRate

    // MARK: Decoding

    func testRawSheetKeepsExplicitZeroDurations() throws {
        let data = Self.tex(imageFormat: -1, images: [Self.rawPixels], frameTimes: [0, 0.1, 0])
        let track = try XCTUnwrap(WPETexDecoder().extractTexturePayload(data: data).get().animationTrack)
        XCTAssertEqual(track.frames.map(\.duration), [0, Double(Float(0.1)), 0])
    }

    func testEncodedSheetKeepsExplicitZeroDurations() throws {
        let data = try Self.tex(imageFormat: 13, images: [Self.png()], frameTimes: [0, 0.1, 0])
        let track = try XCTUnwrap(WPETexDecoder().extractTexturePayload(data: data).get().animationTrack)
        XCTAssertEqual(track.frames.map(\.duration), [0, Double(Float(0.1)), 0])
    }

    func testRawImagesWithoutFrameInfoShowForTheDefaultDuration() throws {
        let data = Self.tex(imageFormat: -1, images: [Self.rawPixels, Self.rawPixels], frameTimes: nil)
        let track = try XCTUnwrap(WPETexDecoder().extractTexturePayload(data: data).get().animationTrack)
        XCTAssertEqual(track.frames.map(\.duration), [Self.defaultDuration, Self.defaultDuration])
    }

    func testEncodedImagesWithoutFrameInfoShowForTheDefaultDuration() throws {
        let png = try Self.png()
        let data = Self.tex(imageFormat: 13, images: [png, png], frameTimes: nil)
        let track = try XCTUnwrap(WPETexDecoder().extractTexturePayload(data: data).get().animationTrack)
        XCTAssertEqual(track.frames.map(\.duration), [Self.defaultDuration, Self.defaultDuration])
    }

    // MARK: Shared playback

    func testAllZeroSheetStepsOneFramePerTick() throws {
        let steps = try Self.steps([0, 0, 0, 0])
        let clocks = WPEParityFrameDrawPlan.SpriteClocks()
        let frames = (1 ... 6).map { tick in
            clocks.tick = tick
            return clocks.frame(of: steps, dt: 1.0 / 60, at: Double(tick) / 60)
        }
        XCTAssertEqual(frames, [0, 1, 2, 3, 0, 1])
    }

    func testRepeatedBindingsInOneTickStepOnce() throws {
        let steps = try Self.steps([0, 0, 0])
        let clocks = WPEParityFrameDrawPlan.SpriteClocks()
        var frames: [[Int]] = []
        for tick in 1 ... 3 {
            clocks.tick = tick
            frames.append((0 ..< 3).map { _ in clocks.frame(of: steps, dt: 1.0 / 60, at: Double(tick) / 60) })
        }
        XCTAssertEqual(frames, [[0, 0, 0], [1, 1, 1], [2, 2, 2]])
    }

    func testLongTickStepsOneFrameAndClampsTheCarriedTime() throws {
        let steps = try Self.steps([0.1, 0.1, 0.1, 0.1])
        let clocks = WPEParityFrameDrawPlan.SpriteClocks()
        var frames: [Int] = []
        for tick in 0 ... 2 {
            clocks.tick = tick
            frames.append(clocks.frame(of: steps, dt: 1, at: Double(tick)))
        }
        XCTAssertEqual(frames, [0, 1, 2])
        let position = clocks.position(steps, at: 2)
        XCTAssertEqual(position.frame, 2)
        XCTAssertEqual(position.time, Float(0.1))
    }

    /// A petal-style sheet: one 0.1 s frame, then zero-second frames that each show for one tick.
    func testMixedSheetHoldsItsTimedFrameThenStepsThroughZeros() throws {
        let steps = try Self.steps([0.1, 0, 0])
        let clocks = WPEParityFrameDrawPlan.SpriteClocks()
        let dt: Float = 0.04
        let frames = (0 ... 6).map { tick in
            clocks.tick = tick
            return clocks.frame(of: steps, dt: dt, at: Double(tick) * Double(dt))
        }
        // Seeded at frame 0; 0.04 and 0.08 stay in it, 0.12 reaches 0.1, then one tick per zero frame.
        XCTAssertEqual(frames, [0, 0, 0, 1, 2, 0, 0])
    }

    // MARK: Fixtures

    private static func steps(_ durations: [Double]) throws -> [WPEParityFrameDrawPlan.SpriteStep] {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1,
                                                                  mipmapped: false)
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let frame = WPEParityUniformSpriteFrame(x: 0, y: 0, widthX: 1, widthY: 0, heightX: 0, heightY: 1,
                                                imageWidth: 1, imageHeight: 1)
        return durations.map { WPEParityFrameDrawPlan.SpriteStep(frame: frame, texture: texture, duration: $0) }
    }

    private static let side: Int32 = 4
    private static let rawPixels = Data(repeating: 255, count: Int(side * side) * 4)

    private static func png() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: Int(side), height: Int(side)))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// RGBA8888 .tex of `side`×`side` TEXB images (`imageFormat` -1 raw, 13 PNG) and, unless `frameTimes` is nil,
    /// a TEXS3 block with one whole-image frame of image 0 per time.
    private static func tex(imageFormat: Int32, images: [Data], frameTimes: [Float]?) -> Data {
        var data = Data()
        func magic(_ text: String) {
            data.append(contentsOf: text.utf8)
            data.append(0)
        }
        func int(_ value: Int32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func float(_ value: Float) {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        magic("TEXV0005")
        magic("TEXI0001")
        int(Int32(WPETexFormat.rgba8888.rawValue))
        int(frameTimes == nil ? 0 : 0x4)
        for _ in 0 ..< 2 {
            int(side)
            int(side)
        }
        int(0)
        magic("TEXB0003")
        int(Int32(images.count))
        int(imageFormat)
        for image in images {
            int(1)
            int(side)
            int(side)
            int(0)
            int(Int32(image.count))
            int(Int32(image.count))
            data.append(image)
        }
        if let frameTimes {
            magic("TEXS0003")
            int(Int32(frameTimes.count))
            int(side)
            int(side)
            for time in frameTimes {
                int(0)
                float(time)
                [0, 0, Float(side), 0, 0, Float(side)].forEach(float)
            }
        }
        return data
    }
}
#endif
