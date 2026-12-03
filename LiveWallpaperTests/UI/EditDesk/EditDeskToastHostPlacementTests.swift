#if !LITE_BUILD
import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

/// SwiftUI builds no accessibility tree offscreen, so the toast is found as the pixels its capsule paints
/// over a magenta window.
@MainActor
@Suite("EditDeskToastHost placement", .serialized)
struct EditDeskToastHostPlacementTests {
    @Test("Posting an earlier deadline interrupts the host's existing wait without removing the later toast")
    func earlierDeadlineReschedulesMountedHost() async throws {
        let center = EditDeskToastCenter()
        // The host must not wait for this deadline before noticing the second toast. We never sleep for it.
        let later = center.post("Longer status", style: .info, duration: 30)
        try await withHost(center: center) { host in
            let painted = try await waitUntil { try Self.toastBands(in: host.image()).count == 1 }
            try #require(painted, "the later-deadline message did not mount")
            // Let the mounted host enter its initial wait before changing the deadline.
            try await Task.sleep(for: .milliseconds(20))
            let earlier = center.post("Brief status", style: .success, duration: 0.2)
            #expect(center.toasts.contains { $0.id == earlier })
            let bothPainted = try await waitUntil { try Self.toastBands(in: host.image()).count == 2 }
            try #require(bothPainted, "the earlier-deadline message never painted")
            let expired = try await waitUntil { !center.toasts.contains { $0.id == earlier } }
            #expect(expired, "the earlier deadline was left behind the existing 30-second wait")
            #expect(center.toasts.map(\.id) == [later], "rescheduling expired the later message too")
            let oneRemains = try await waitUntil { try Self.toastBands(in: host.image()).count == 1 }
            #expect(oneRemains, "the short-lived message did not leave the rendered stack")
        }
    }

    // MARK: Harness

    @MainActor
    private struct Host {
        let view: NSView
        let size: CGSize

        func image() throws -> ProbeImage {
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return try ProbeImage(cgImage: #require(bitmap.cgImage), viewWidth: size.width)
        }
    }

    @MainActor
    private final class MountState {
        var appeared = false
    }

    private func withHost(
        center: EditDeskToastCenter,
        undo: EditDeskUndoStack? = nil,
        _ body: (Host) async throws -> Void
    ) async throws {
        let size = CGSize(width: 1040, height: 700)
        let mounted = MountState()
        let view = NSHostingView(rootView: AppLanguageScope(defaults: .standard) {
            Color(nsColor: ProbeRenderer.heroMagenta)
                .frame(width: size.width, height: size.height)
                .overlay(alignment: .top) { EditDeskToastHost(center: center) }
                .environment(undo)
                // Glass does not composite offscreen; the fallback paints an opaque capsule.
                .environment(\._accessibilityReduceTransparency, true)
                .transaction { $0.disablesAnimations = true }
                .onAppear { mounted.appeared = true }
        })
        view.frame = CGRect(origin: .zero, size: size)
        let window = ParkedTestWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.parkOffScreen()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        let appeared = try await waitUntil { mounted.appeared }
        try #require(appeared, "the toast host never appeared")
        await Task.yield()
        try await body(Host(view: view, size: size))
    }

    /// Bounded event-loop polling: returns as soon as the observed result arrives, without a long settling sleep.
    private func waitUntil(_ condition: () throws -> Bool) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while try !condition() {
            guard clock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    private static func isToastPixel(_ color: ProbeColor) -> Bool {
        !(color.r > 235 && color.g < 25 && color.b > 235)
    }

    /// One sample per point along the shared horizontal centre. Opaque capsule backgrounds make each
    /// message one uninterrupted band; the natural magenta gap separates them regardless of text or tint.
    private static func toastBands(in image: ProbeImage) -> [Range<Int>] {
        let x = image.width / 2
        let height = Int(CGFloat(image.height) / image.scale)
        var bands: [Range<Int>] = []
        var start: Int?
        for y in 0 ..< height {
            let pixelY = min(image.height - 1, Int((CGFloat(y) + 0.5) * image.scale))
            if isToastPixel(image.rgb(px: x, pixelY)) {
                if start == nil {
                    start = y
                }
            } else if let first = start {
                bands.append(first ..< y)
                start = nil
            }
        }
        if let first = start {
            bands.append(first ..< height)
        }
        return bands
    }
}
#endif
