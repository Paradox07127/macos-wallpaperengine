#if !LITE_BUILD
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
@testable import LiveWallpaper
import LiveWallpaperCore
import Observation
import SwiftUI
import Testing
import UniformTypeIdentifiers

@Suite("WorkshopAnimatedGIF bounded decode")
struct WorkshopAnimatedGIFDecodeTests {
    @Test("Multi-frame GIF decodes to an animation with the right frame count + delays")
    func animatedGIFDecodesAnimated() throws {
        let data = GIFTestFixtures.gif(width: 8, height: 8, frameCount: 3, delay: 0.1)
        let asset = try #require(WorkshopAnimatedGIF.make(from: data))
        guard case let .animatedGIF(gif) = asset else {
            Issue.record("Expected .animatedGIF, got \(asset)")
            return
        }
        #expect(gif.frameCount == 3)
        #expect(gif.frameDelays.count == 3)
        #expect(gif.frame(at: 0) != nil)
        #expect(gif.frame(at: 2) != nil)
        #expect(gif.frame(at: 3) == nil)
        #expect(gif.frameDelays.allSatisfy { $0 >= WorkshopAnimatedGIF.minFrameDelay })
    }

    @Test("Data over the 32 MiB byte cap is rejected")
    func overByteCapRejected() {
        let oversized = Data(count: WorkshopAnimatedGIF.maxBytes + 1)
        #expect(WorkshopAnimatedGIF.make(from: oversized) == nil)
    }

    @Test("Animations over the 120-frame cap degrade to a static poster")
    func overFrameCapDegradesToPoster() throws {
        let data = GIFTestFixtures.gif(width: 2, height: 2, frameCount: WorkshopAnimatedGIF.maxFrameCount + 1, delay: 0.1)
        let asset = try #require(WorkshopAnimatedGIF.make(from: data))
        guard case .staticImage = asset else {
            Issue.record("Expected over-cap animation to degrade to .staticImage, got \(asset)")
            return
        }
    }

    @Test("Decoded-pixel budget is overflow-safe and rejects oversized animations")
    func pixelBudget() {
        #expect(WorkshopAnimatedGIF.isWithinPixelBudget(width: 256, height: 256, frameCount: 10))
        #expect(!WorkshopAnimatedGIF.isWithinPixelBudget(width: 4000, height: 4000, frameCount: 100))
        #expect(!WorkshopAnimatedGIF.isWithinPixelBudget(width: 6000, height: 6000, frameCount: 1))
        #expect(WorkshopAnimatedGIF.isWithinPixelBudget(width: 4000, height: 4000, frameCount: 1))
        #expect(!WorkshopAnimatedGIF.isWithinPixelBudget(width: 0, height: 8, frameCount: 1))
        #expect(!WorkshopAnimatedGIF.isWithinPixelBudget(width: Int.max, height: Int.max, frameCount: Int.max))
    }
}

@Suite("Mounted GIF host visibility", .serialized)
@MainActor
struct MountedGIFHostVisibilityTests {
    private final class VisibilityWindow: NSWindow {
        var presentsContent = true
        var minimized = false
        var contentOccluded = false
        override var isVisible: Bool {
            presentsContent
        }

        override var isMiniaturized: Bool {
            minimized
        }

        override var occlusionState: NSWindow.OcclusionState {
            contentOccluded ? [] : [.visible]
        }
    }

    @Test("Mounted hidden previews defer loading, reject cancelled results, and reload when their size changes")
    func mountedHiddenPreviewLoadLifecycle() async throws {
        let controller = GIFAnimationController()
        let asset = try #require(WorkshopAnimatedGIF.make(from: GIFTestFixtures.png(width: 96, height: 48)))
        var publishedSizes: [CGSize?] = []
        var requestedSizes: [WorkshopPreviewSize] = []
        var releases: [CheckedContinuation<WorkshopPreviewAsset?, Never>] = []
        func thumbnail(presented: Bool, size: WorkshopPreviewSize = .tile) -> AnyView {
            visibilityPreview(
                presented: presented, size: size, controller: controller,
                onImageSizeChange: { publishedSizes.append($0) },
                loadAsset: { _, size in
                    requestedSizes.append(size)
                    return await withCheckedContinuation { releases.append($0) }
                }
            )
        }
        let host = NSHostingView(rootView: thumbnail(presented: false))
        let window = VisibilityWindow(contentRect: CGRect(x: -30000, y: -30000, width: 120, height: 100),
                                      styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; controller.stop(); window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(requestedSizes.isEmpty, "A mounted, collapsed inspector must not fetch a preview")

        host.rootView = thumbnail(presented: true)
        await GIFTestFixtures.waitUntil { releases.count == 1 }
        try #require(releases.count == 1)
        host.rootView = thumbnail(presented: false)
        try await Task.sleep(for: .milliseconds(100))
        releases[0].resume(returning: asset)
        try await expectCancelledPreviewHidden(
            controller, requestedCount: { requestedSizes.count }, publishedSizes: { publishedSizes }
        )

        host.rootView = thumbnail(presented: true)
        await GIFTestFixtures.waitUntil { releases.count == 2 }
        try #require(releases.count == 2)
        releases[1].resume(returning: asset)
        await GIFTestFixtures.waitUntil { controller.displayedFrame != nil }
        #expect(controller.displayedFrame != nil)
        let expectedPublishedSizes: [CGSize?] = [CGSize(width: 96, height: 48)]
        #expect(publishedSizes == expectedPublishedSizes)

        host.rootView = thumbnail(presented: true, size: .hero)
        await GIFTestFixtures.waitUntil { releases.count == 3 }
        try #require(releases.count == 3)
        let expectedRequestedSizes: [WorkshopPreviewSize] = [.tile, .tile, .hero]
        #expect(requestedSizes == expectedRequestedSizes)
        releases[2].resume(returning: asset)
    }

    @Test("A loaded thumbnail tells a still poster from a GIF", .timeLimit(.minutes(1)))
    func reportsWhetherThePreviewAnimates() async throws {
        let still = try #require(WorkshopAnimatedGIF.make(from: GIFTestFixtures.png(width: 96, height: 48)))
        var reported: [Bool] = []
        for asset in [still, GIFTestFixtures.animatedAsset(frameCount: 3)] {
            let host = NSHostingView(rootView: AnimatedGIFThumbnail(
                url: URL(fileURLWithPath: "/animated-flag.gif"), onAnimatedChange: { reported.append($0) },
                controller: GIFAnimationController(), loadAsset: { _, _ in asset }
            ).environment(\.inspectorContentIsVisible, true))
            let window = NSWindow(contentRect: CGRect(x: -30000, y: -30000, width: 120, height: 100),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let count = reported.count
            await GIFTestFixtures.waitUntil { reported.count > count }
            window.contentView = nil
            window.close()
        }
        #expect(reported == [false, true], "a still poster would carry the GIF badge, or a GIF would lose it")
    }

    private func visibilityPreview(
        presented: Bool, size: WorkshopPreviewSize, controller: GIFAnimationController,
        onImageSizeChange: @escaping @MainActor (CGSize?) -> Void,
        loadAsset: @escaping @MainActor (URL, WorkshopPreviewSize) async -> WorkshopPreviewAsset?
    ) -> AnyView {
        AnyView(AnimatedGIFThumbnail(
            url: URL(fileURLWithPath: "/visibility.png"), previewSize: size,
            onImageSizeChange: onImageSizeChange, controller: controller, loadAsset: loadAsset
        ).environment(\.inspectorContentIsVisible, presented)
            .environment(\._accessibilityReduceMotion, false))
    }

    private func expectCancelledPreviewHidden(
        _ controller: GIFAnimationController, requestedCount: () -> Int, publishedSizes: () -> [CGSize?]
    ) async throws {
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.displayedFrame == nil, "A hidden preview must not publish its cancelled load")
        #expect(requestedCount() == 1)
        #expect(publishedSizes().isEmpty, "A cancelled load must not resize the visible preview")
    }
}

@Suite("GIF controller stale frame task", .serialized)
@MainActor
struct GIFAnimationControllerStaleTaskTests {
    /// `stop()` already released the slot; a cancelled frame task waking up afterwards must
    /// not unregister the playback that reused the same client id.
    @Test("A cancelled frame task never unregisters the playback that replaced it")
    func staleTaskKeepsReplacementRegistered() async throws {
        let controller = GIFAnimationController()
        controller.setAsset(GIFTestFixtures.animatedAsset(frameCount: 3))
        controller.play()
        await GIFTestFixtures.waitUntil { controller.isAnimating }
        #expect(controller.isAnimating)
        // Same turn, no suspension: the stale task can only run after the replacement registered.
        controller.stop()
        controller.play()
        #expect(controller.isAnimating)
        try await Task.sleep(for: .milliseconds(300))
        #expect(GIFPlaybackCoordinator.shared.activeClientIDsForTesting.contains(controller.clientIDForTesting))
        controller.stop()
        #expect(!GIFPlaybackCoordinator.shared.activeClientIDsForTesting.contains(controller.clientIDForTesting))
    }
}

@MainActor
@Suite("Preview frame timing", .serialized)
struct PreviewFrameTimingTests {
    private actor DecodeProbe {
        var started = false
        var continuation: CheckedContinuation<Int?, Never>?

        func decode() async -> Int? {
            started = true
            return await withCheckedContinuation { continuation = $0 }
        }

        func finish() {
            continuation?.resume(returning: 7)
            continuation = nil
        }
    }

    @Test("Cancellation while decoding discards the prepared frame")
    func cancelledDuringDecode() async throws {
        let probe = DecodeProbe()
        let task = Task {
            await PreviewFrameLoader.frame(after: 10) { await probe.decode() }
        }
        while await !probe.started {
            try await Task.sleep(for: .milliseconds(1))
        }
        task.cancel()
        await probe.finish()
        #expect(await task.value == nil)
    }
}

// MARK: - Fixtures

enum GIFTestFixtures {
    static func cgImage(width: Int, height: Int, seed: Int = 0) -> CGImage {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let r = Double((seed &* 53) % 256) / 255.0
        let g = Double((seed &* 97 &+ 40) % 256) / 255.0
        let b = Double((seed &* 29 &+ 80) % 256) / 255.0
        context.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    static func png(width: Int, height: Int) -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cgImage(width: width, height: height), nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    static func gif(width: Int, height: Int, frameCount: Int, delay: Double) -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frameCount, nil)!
        let frameProps = [
            kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFDelayTime as String: delay],
        ] as CFDictionary
        for index in 0 ..< frameCount {
            CGImageDestinationAddImage(dest, cgImage(width: width, height: height, seed: index + 1), frameProps)
        }
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    static func animatedAsset(frameCount: Int) -> WorkshopPreviewAsset {
        WorkshopAnimatedGIF.make(from: gif(width: 8, height: 8, frameCount: frameCount, delay: 0.1))!
    }

    @MainActor
    static func waitUntil(timeout: Double = 5.0, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}
#endif
