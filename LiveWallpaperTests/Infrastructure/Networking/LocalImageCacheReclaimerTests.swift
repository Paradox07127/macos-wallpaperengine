import AppKit
import AVFoundation
import CoreVideo
import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@MainActor
private final class PurgeCounter {
    private(set) var count = 0
    func record() { count += 1 }
}

@Suite("Local image cache reclaim after the last window closes", .serialized)
@MainActor
struct LocalImageCacheReclaimerTests {
    /// Short enough to keep the suite quick, long enough that a "did not purge"
    /// assertion is not just a race the scheduler happened to win.
    private static let testDelay = Duration.milliseconds(120)
    private static let settleWindow = Duration.milliseconds(960)

    private static let probeKey = "LocalImageCacheReclaimerTests.probe" as NSString

    // MARK: - Helpers

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        return window
    }

    private func waitUntil(_ condition: () -> Bool, timeout: Duration = .seconds(5)) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeBitmap() throws -> NSBitmapImageRep {
        try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
    }

    /// Seeds the three registered local-source caches used by production.
    /// Touching them forces their lazy creation and registration.
    private func fillLocalImageCaches() throws {
        let bitmap = try makeBitmap()

        WallpaperThumbnailService.shared.cache.setObject(
            NSImage(size: NSSize(width: 8, height: 8)), forKey: Self.probeKey, cost: 8 * 8 * 4
        )

        let cgImage = try #require(bitmap.cgImage)
        SystemWallpaperThumbnails.cache.setObject(
            SystemWallpaperThumbnails.CGImageBox(cgImage),
            forKey: Self.probeKey,
            cost: cgImage.bytesPerRow * cgImage.height
        )

        WorkshopPreviewImageLoader.shared.assetCache.setObject(
            CachedWorkshopPreviewAsset(asset: .staticImage(cgImage)),
            forKey: Self.probeKey,
            cost: 8 * 8 * 4
        )
    }

    /// Per-cache occupancy of the probe entry, in a fixed order so a failure
    /// names which cache survived.
    private var probesStillCached: [Bool] {
        [
            WallpaperThumbnailService.shared.cache.object(forKey: Self.probeKey) != nil,
            SystemWallpaperThumbnails.cache.object(forKey: Self.probeKey) != nil,
            WorkshopPreviewImageLoader.shared.assetCache.object(forKey: Self.probeKey) != nil
        ]
    }

    // MARK: - (b) The last close does fire, and empties all three caches

    @Test("The last window closing empties all three registered local-source caches")
    func lastWindowCloseEmptiesEveryLocalImageCache() async throws {
        try fillLocalImageCaches()
        let reclaimer = LocalImageCacheReclaimer(delay: Self.testDelay) {
            LocalImageCacheRegistry.shared.purgeAll()
        }

        let window = makeWindow()
        reclaimer.windowDidOpen(window)
        // Control group: opening a window does not itself empty anything.
        #expect(probesStillCached == [true, true, true])

        reclaimer.windowWillClose(window)
        await waitUntil { probesStillCached == [false, false, false] }
        #expect(probesStillCached == [false, false, false])
    }

    // MARK: - (c) Re-opening inside the delay cancels

    @Test("Re-opening a window inside the delay cancels the pending purge")
    func reopeningInsideTheDelayCancelsThePurge() async {
        let counter = PurgeCounter()
        let reclaimer = LocalImageCacheReclaimer(delay: Self.testDelay) { counter.record() }
        let first = makeWindow()
        reclaimer.windowDidOpen(first)

        reclaimer.windowWillClose(first)
        #expect(reclaimer.hasPendingPurgeForTesting)

        let second = makeWindow()
        reclaimer.windowDidOpen(second)
        #expect(reclaimer.hasPendingPurgeForTesting == false)

        try? await Task.sleep(for: Self.settleWindow)
        #expect(counter.count == 0)

        // Control group: the reclaimer is still armed for a genuine last close.
        reclaimer.windowWillClose(second)
        await waitUntil { counter.count > 0 }
        #expect(counter.count == 1)
    }
}

#if !LITE_BUILD
    @Suite("Settings window drives the cache reclaimer", .serialized)
    @MainActor
    struct SettingsWindowReclaimerWiringTests {
        @Test("Opening registers the settings window and closing arms the purge")
        func settingsWindowOpenAndCloseDriveTheReclaimer() throws {
            let reclaimer = LocalImageCacheReclaimer.shared
            reclaimer.resetForTesting()
            // The real singleton carries a 10s delay; leaving it armed would
            // purge under whichever test runs next.
            defer { reclaimer.resetForTesting() }

            let delegate = AppDelegate()
            delegate.screenManager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
                restoreSavedWallpapers: false,
                startAutomation: false,
                powerMonitor: FakePowerMonitor(),
                fullScreenDetector: FakeFullScreenDetector(),
                playableVideoLoader: FakePlayableVideoLoader(),
                displayRegistry: FakeDisplayRegistry(),
                featureCatalog: .unconfigured
            ))

            delegate.showSettings()
            let window = try #require(delegate.settingsWindowControllerForTesting?.window)
            #expect(reclaimer.hasOpenWindowsForTesting)
            #expect(reclaimer.hasPendingPurgeForTesting == false)

            window.close()
            #expect(reclaimer.hasOpenWindowsForTesting == false)
            #expect(reclaimer.hasPendingPurgeForTesting)
        }
    }
#endif
