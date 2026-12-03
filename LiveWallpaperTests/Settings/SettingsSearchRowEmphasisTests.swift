#if !LITE_BUILD
import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

/// Drives the settings window the way a user does: type into the sidebar's search field, pick the result.
@Suite("Settings search emphasises the row it lands on", .serialized)
@MainActor
struct SettingsSearchRowEmphasisTests {
    private final class WindowDelegate: NSObject, NSWindowDelegate {}

    private static func views(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(views)
    }

    private static func wait<T>(in window: NSWindow, for state: String, _ read: () throws -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            if let value = try read() {
                return value
            }
            try await Task.sleep(for: .milliseconds(75))
        } while ContinuousClock.now < deadline
        return try #require(try read(), "Timed out waiting for \(state)")
    }

    private static func snapshot(_ view: NSView) throws -> ProbeImage {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return try ProbeImage(cgImage: #require(bitmap.cgImage), viewWidth: view.bounds.width)
    }

    /// The box, in points from the top-left, around every pixel inside `rect` that differs between the two pictures.
    private static func changedBox(_ first: ProbeImage, _ second: ProbeImage, in rect: CGRect) -> CGRect? {
        let scale = first.scale
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in Int(rect.minY * scale) ..< min(Int(rect.maxY * scale), first.height) {
            for x in Int(rect.minX * scale) ..< min(Int(rect.maxX * scale), first.width) {
                let a = first.rgb(px: x, y), b = second.rgb(px: x, y)
                guard abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b) > 16 else { continue }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(
            x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
            width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale
        )
    }

    /// The app's settings window opened on General, parked off every display.
    private static func withSettingsWindow(
        _ body: (NSWindow, NSView) async throws -> Void
    ) async throws {
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(),
            featureCatalog: .unconfigured
        ))
        defer { manager.tearDownForTermination() }
        let doctor = SteamCMDDoctorService()
        let host = SettingsWindowHost(
            manager: manager, wallpaperExportService: WallpaperExportService(),
            workshopDoctorService: doctor, workshopServices: WorkshopServices(),
            workshopSetupController: WorkshopSetupController(doctor: doctor)
        )
        let delegate = WindowDelegate()
        let controller = host.makeWindowController(
            initialNavigation: .general, initialAddWallpaperRequest: nil,
            savesFrame: false, delegate: delegate
        )
        let window = try #require(controller.window)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        window.setContentSize(SettingsWindowMetrics.editDeskMinimumContentSize)
        window.parkOffScreen()
        try await body(window, #require(window.contentView))
    }

    private static func page(in root: NSView) -> NSScrollView? {
        views(root).compactMap { $0 as? NSScrollView }.first { !($0.documentView is NSTableView) && $0.frame.width > 300 }
    }

    private static func settledImage(of page: NSScrollView, in window: NSWindow) async throws -> ProbeImage {
        var previous = try snapshot(page)
        var settled: ProbeImage?
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            try await Task.sleep(for: .milliseconds(150))
            window.contentView?.layoutSubtreeIfNeeded()
            let image = try snapshot(page)
            if previous == image {
                settled = image
            }
            previous = image
        } while settled == nil && ContinuousClock.now < deadline
        return try #require(settled, "Settings page pixels did not settle")
    }

    private static func expectRowMark(_ box: CGRect, in visible: CGRect) {
        #expect(
            box.width >= visible.width * 0.6,
            "the mark is \(Int(box.width))pt wide in a \(Int(visible.width))pt page: a section title, not a row"
        )
        #expect(box.height <= 60, "the marks span \(Int(box.height))pt: the section title is marked along with the row")
    }

    @Test("Picking a result for another page opens that page and marks the row")
    func pickForAnotherPage() async throws {
        try await Self.withSettingsWindow { window, root in
            let general = try await Self.wait(in: window, for: "General page") { Self.page(in: root) }
            let field = try await Self.wait(in: window, for: "search field") {
                Self.views(root).compactMap { $0 as? NSTextField }.first { $0.isEditable }
            }
            field.stringValue = "Log Files"
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
            let results = try await Self.wait(in: window, for: "search results header and Advanced result") {
                Self.views(root).compactMap { $0 as? NSTableView }.first { $0.numberOfRows == 2 }
            }
            results.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            let advanced = try await Self.wait(in: window, for: "destination page") {
                Self.page(in: root).flatMap { $0 === general ? nil : $0 }
            }
            try #require(advanced.isFlipped)
            let marked = try await Self.settledImage(of: advanced, in: window)
            _ = try await Self.wait(in: window, for: "row highlight to fade") {
                try Self.snapshot(advanced) != marked ? true : nil
            }
            let faded = try await Self.settledImage(of: advanced, in: window)
            try #require(marked.width == faded.width && marked.height == faded.height)
            let box = try #require(Self.changedBox(marked, faded, in: advanced.contentView.frame))
            Self.expectRowMark(box, in: advanced.contentView.frame)
        }
    }
}
#endif
