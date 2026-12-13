import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

/// Every page but the overview and the library unmounts `HomePage`, and the library's filter row has
/// to be as the user left it when the library comes back. Driven through the window's own controls, or
/// through the router where the test feeds the library.
@Suite("Edit Desk library state across pages", .serialized)
@MainActor
struct EditDeskLibraryStateTests {
    @Test("A row marked unavailable is asked about again when the library comes back", .timeLimit(.minutes(1)))
    func unavailableRowIsRecheckedOnReturn() async throws {
        let row = WallpaperBookmark(label: "S4c Drive", content: .html(source: .inline("S4c Drive"), config: .default))
        // The drive behind the row: unplugged at first, plugged back in while another page shows.
        var plugged = false
        var inputs = SavedLibraryModel.Inputs()
        inputs.bookmarks = { [row] }
        inputs.sourceAvailable = { _ in plugged }

        try await withHome(inputs) { window, router, _ in
            @MainActor func card() -> StageCard? {
                Self.stage(in: window)?.shelfItems.first { $0.id == "bookmark:\(row.id)" }
            }
            let marked = await Self.settle(window) { card()?.statusBadge != nil }
            try #require(marked, "control: the row was never marked unavailable")
            plugged = true
            router.select(.schemes)
            let left = await Self.settle(window) { Self.stage(in: window) == nil }
            try #require(left, "the schemes page never replaced the library")
            router.select(.library)
            let back = await Self.settle(window) { card() != nil }
            try #require(back, "the library never came back")

            let cleared = await Self.settle(window) { card().map { $0.statusBadge == nil } == true }
            #expect(cleared, Comment(rawValue: "the row still reads \(card()?.statusBadge ?? "nothing") with its drive back"))
        }
    }

    @Test("Folding the library back to the shelf clears its filters and search", .timeLimit(.minutes(1)))
    func shelfShowsTheWholeLibrary() async throws {
        let rows = ["Alpha", "Beta"].map { WallpaperBookmark(label: $0, content: .html(source: .inline($0), config: .default)) }
        var inputs = SavedLibraryModel.Inputs()
        inputs.bookmarks = { rows }

        try await withHome(inputs) { window, router, library in
            let opened = await Self.settle(window) { Self.stage(in: window)?.snappedIndex == 2 }
            try #require(opened, "control: the library never opened")
            library.filter.bookmarksOnly = true
            library.query = "Alpha"
            Self.stage(in: window)?.setProgress(1, animated: false)
            let folded = await Self.settle(window) { router.page == .home && Self.stage(in: window)?.snappedIndex == 1 }
            try #require(folded, "the stage never folded back to the shelf")

            let cleared = await Self.settle(window) { library.filter == SavedLibraryModel.Filter() && library.query.isEmpty }
            #expect(cleared, Comment(rawValue: "the shelf kept \(library.filter.activeCount) filters and the search “\(library.query)”"))
            #expect(Self.stage(in: window)?.shelfItems.count == rows.count, "the shelf does not list the whole library")
        }
    }

    private func withHome(
        _ inputs: SavedLibraryModel.Inputs, _ body: @MainActor (NSWindow, EditDeskRouter, SavedLibraryModel) async throws -> Void
    ) async throws {
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(),
            featureCatalog: .unconfigured
        ))
        let router = EditDeskRouter(initialNavigation: nil, initialAddWallpaperRequest: nil, isWorkshopAvailable: { false })
        router.select(.library)
        let library = SavedLibraryModel(inputs: inputs)
        let host = NSHostingView(rootView: PageSwitch(router: router, toasts: EditDeskToastCenter(), library: library).environment(manager))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: StageGeometry.designWindow),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            manager.tearDownForTermination()
        }
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        try await body(window, router, library)
    }

    /// `EditDeskRoot`'s page switch: only the overview and the library mount `HomePage`.
    private struct PageSwitch: View {
        let router: EditDeskRouter
        let toasts: EditDeskToastCenter
        let library: SavedLibraryModel

        var body: some View {
            if router.page == .home || router.page == .library {
                HomePage(router: router, toasts: toasts, library: library)
            } else {
                Color.clear
            }
        }
    }

    @discardableResult
    private static func settle(_ window: NSWindow, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private static func views(in window: NSWindow) -> [NSView] {
        func walk(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(walk)
        }
        return window.contentView.map(walk) ?? []
    }

    /// Only `HomePage` carries the stage, so nil means another page is showing.
    private static func stage(in window: NSWindow) -> EditDeskStageModel? {
        views(in: window).lazy.compactMap { ($0 as? EditDeskStageView)?.model }.first
    }
}
