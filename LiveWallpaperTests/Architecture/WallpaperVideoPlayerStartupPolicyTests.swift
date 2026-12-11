import AppKit
@preconcurrency import AVFoundation
import Foundation
import ImageIO
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@Suite("WallpaperVideoPlayer startup policy")
@MainActor
struct WallpaperVideoPlayerStartupPolicyTests {
    @Test("Wallpaper playback does not keep the display awake", .timeLimit(.minutes(1)))
    func wallpaperPlaybackDisablesDisplaySleepPrevention() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("display-sleep-\(UUID()).mp4")
        try await Self.writeTwoFrameVideo(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = WallpaperVideoPlayer(url: url, frame: CGRect(x: 0, y: 0, width: 16, height: 16))
        defer { player.cleanup() }

        for _ in 0 ..< 500 where player.player == nil {
            try await Task.sleep(for: .milliseconds(20))
        }

        let queuePlayer = try #require(player.player)
        #expect(!queuePlayer.preventsDisplaySleepDuringVideoPlayback)
    }

    private static func writeTwoFrameVideo(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32ARGB, nil, &pixelBuffer)
        let buffer = try #require(pixelBuffer)
        adaptor.append(buffer, withPresentationTime: .zero)
        adaptor.append(buffer, withPresentationTime: CMTime(seconds: 1, preferredTimescale: 600))
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }

    @Test("Pause before AVPlayer readiness suppresses ready-time autoplay")
    func pauseBeforeReadinessSuppressesAutoplay() {
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/missing.mov"),
            frame: CGRect(x: 0, y: 0, width: 16, height: 16),
            loadImmediately: false
        )

        #expect(player.shouldAutoplayWhenReady)

        player.pause()
        #expect(!player.shouldAutoplayWhenReady)

        player.play()
        #expect(player.shouldAutoplayWhenReady)
    }

    @Test("Frame-rate limit requested before AVPlayer item exists is retained")
    func frameRateLimitBeforeItemReadinessIsRetained() {
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/missing.mov"),
            frame: CGRect(x: 0, y: 0, width: 16, height: 16),
            loadImmediately: false
        )

        player.setFrameRateLimit(30)

        #expect(player.requestedFrameRateLimit == 30)
    }

    @Test("The current scene detail consumes a bounded first-frame image without retaining an animated preview")
    func sceneDetailPreviewFallbackDoesNotRetainAnimatedPreviewState() async throws {
        #if !LITE_BUILD
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scene-static-consumer-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = NSMutableData()
        let gif = try #require(CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, 2, nil))
        for color in [CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 0, blue: 1, alpha: 1)] {
            let context = try #require(CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
            try CGImageDestinationAddImage(gif, #require(context.makeImage()),
                                           [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]] as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(gif))
        let previewURL = directory.appendingPathComponent("preview.gif")
        try (data as Data).write(to: previewURL)
        let input = try #require(CGImageSourceCreateWithData(data, nil))
        #expect(CGImageSourceGetCount(input) == 2)
        let origin = try WPEOrigin(workshopID: "static-fixture", title: "Static fixture", originalType: .scene,
                                   sourceFolderBookmark: directory.bookmarkData(options: .withSecurityScope),
                                   cacheRelativePath: nil, previewFileName: "preview.gif")
        let image = try #require(await ShelfThumbnailCache.Sources().scene(origin, CGSize(width: 32, height: 32)))
        #expect(image.width == 32 && image.height == 16)
        let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        pixel.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(pixel.data).assumingMemoryBound(to: UInt8.self)
        #expect(bytes[0] > 240 && bytes[2] < 10, "The static consumer returned an animated later frame instead of the red first frame")
        #endif
    }
}
