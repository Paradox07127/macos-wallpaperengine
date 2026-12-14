import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Observation
import SwiftUI
import Testing

private final class PreviewTestNSScreen: NSScreen {
    let displayID: UInt32

    init(displayID: UInt32) {
        self.displayID = displayID
        super.init()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        "Preview test"
    }
}

@MainActor @Observable
private final class PageMount {
    var shown = true
    var closes = 0
}

/// Stands in for the display detail: supplies the namespace and unmounts the page the way switching displays does.
private struct MountedAutomationPage: View {
    let screen: Screen
    let library: SavedLibraryModel
    let manager: ScreenManager
    let undo: EditDeskUndoStack
    let mount: PageMount
    @Namespace private var segments

    var body: some View {
        if mount.shown {
            WallpaperAutomationSheet(
                screen: screen, library: library,
                presentation: DetailAutomationPresentation(entered: true, segments: segments, close: { mount.closes += 1 })
            )
            .environment(manager)
            .environment(undo)
            .environment(\.accessibilityEnabled, true)
        }
    }
}

@MainActor
@Suite("Automation page preview teardown", .serialized)
struct AutomationPreviewTeardownTests {
    @MainActor
    private struct Page {
        let manager: ScreenManager
        let undo: EditDeskUndoStack
        let screen: Screen
        let host: NSHostingView<MountedAutomationPage>
        let window: NSWindow
        let mount: PageMount
        let shown: ScreenConfiguration
        let trial: WallpaperQueueEntry

        var active: WallpaperContent? {
            manager.getConfiguration(for: screen)?.activeWallpaper
        }

        func settle(for limit: Duration, until done: () -> Bool = { false }) async throws {
            let deadline = ContinuousClock.now + limit
            while !done(), ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        func previewTrial() async throws {
            try await perform("Preview on This Display", on: trial.title)
        }

        func perform(_ title: String, on record: String) async throws {
            let language = AppLanguagePreference.current(in: .appScoped()).localizationBundle()
            let name = String(localized: String.LocalizationValue(title), bundle: language)
            var action: NSAccessibilityCustomAction?
            try await settle(for: .seconds(3)) {
                action = Self.customAction(named: name, onRecord: record, in: host)
                return action != nil
            }
            let found = try #require(action, "the record \(record) offered no \(name)")
            try #require(found.handler?() == true)
        }

        private static func customAction(named name: String, onRecord record: String, in node: AnyObject) -> NSAccessibilityCustomAction? {
            let own = node.accessibilityLabel?() == record ? node.accessibilityCustomActions?()?.first { $0.name == name } : nil
            return own ?? (node.accessibilityChildren?() ?? []).lazy.compactMap {
                customAction(named: name, onRecord: record, in: $0 as AnyObject)
            }.first
        }

        func press(_ title: String) async throws {
            let language = AppLanguagePreference.current(in: .appScoped()).localizationBundle()
            let name = String(localized: String.LocalizationValue(title), bundle: language)
            var element: AnyObject?
            try await settle(for: .seconds(3)) {
                element = Self.element(named: name, in: host)
                return element != nil
            }
            let found = try #require(element, "nothing on the page is named \(name)")
            try #require(found.accessibilityPerformPress?() == true, "\(name) did not take the press")
        }

        static func element(named name: String, in node: AnyObject) -> AnyObject? {
            if node.accessibilityLabel?() == name || node.accessibilityTitle?() == name {
                return node
            }
            return (node.accessibilityChildren?() ?? []).lazy.compactMap { element(named: name, in: $0 as AnyObject) }.first
        }

        var loops: Bool? {
            manager.getConfiguration(for: screen)?.playlistLoops
        }

        func toggleLoop() async throws {
            try await settle(for: .seconds(3)) { Self.element(named: trial.title, in: host) != nil }
            try await press("Loop")
            try await settle(for: .seconds(2)) { loops != shown.playlistLoops }
        }
    }

    private func withPage(
        displayID: UInt32, configure: (inout ScreenConfiguration, WallpaperQueueEntry) -> Void = { _, _ in },
        _ body: (Page) async throws -> Void
    ) async throws {
        let screen = Screen(nsScreen: PreviewTestNSScreen(displayID: displayID))
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        manager.wallpapersGloballyEnabled = false
        defer { manager.clearWallpaperForScreen(screen) }
        let bookmarks = BookmarkStore(persistence: InMemoryBookmarkPersistence())
        let undo = EditDeskUndoStack(
            manager: manager, router: ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: false), bookmarks: bookmarks
        )
        let trial = WallpaperQueueEntry(title: "Q", content: .html(source: .inline("Q"), config: .default))
        var shown = ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([7])))
        shown.savedHTMLSource = .inline("P")
        shown.wallpaperMode = .playlist
        shown.wallpaperQueue = [trial]
        configure(&shown, trial)
        manager.configurationStore.save(shown)

        let mount = PageMount()
        let (host, window) = Self.park(MountedAutomationPage(
            screen: screen, library: SavedLibraryModel(inputs: SavedLibraryModel.Inputs()), manager: manager, undo: undo, mount: mount
        ))
        defer { Self.unpark(window) }
        try await body(Page(manager: manager, undo: undo, screen: screen, host: host, window: window, mount: mount, shown: shown, trial: trial))
    }

    private static func park(_ page: MountedAutomationPage) -> (NSHostingView<MountedAutomationPage>, NSWindow) {
        let host = NSHostingView(rootView: page)
        host.sizingOptions = []
        let window = ParkedTestWindow(
            contentRect: CGRect(origin: .zero, size: StageGeometry.designWindow),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.parkOffScreen()
        return (host, window)
    }

    private static func unpark(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    @Test("Leaving the page while a preview is on the display puts the display's own wallpaper back", .timeLimit(.minutes(1)))
    func unmountingRestoresTheWallpaperShownBeforeThePreview() async throws {
        try await withPage(displayID: 0xA171_0001) { page in
            try await page.previewTrial()
            try await page.settle(for: .seconds(3)) { page.active == page.trial.content }
            try #require(page.active == page.trial.content, "the preview never reached the display")

            page.mount.shown = false
            try await page.settle(for: .seconds(2)) { page.active == page.shown.activeWallpaper }

            let restored = try #require(page.manager.getConfiguration(for: page.screen))
            #expect(restored.activeWallpaper == page.shown.activeWallpaper, "the display was left on the previewed wallpaper")
            #expect(restored.savedHTMLSource == .inline("P"))
        }
    }

    @Test("A preview followed by an edit stays on the display after the page goes away", .timeLimit(.minutes(1)))
    func unmountingAfterAnEditKeepsThePreview() async throws {
        try await withPage(displayID: 0xA171_0002) { page in
            try await page.previewTrial()
            try await page.settle(for: .seconds(3)) { page.active == page.trial.content }
            try #require(page.active == page.trial.content, "the preview never reached the display")
            try await page.toggleLoop()
            try #require(page.loops != page.shown.playlistLoops, "the edit never reached the display")
            let kept = page.active

            page.mount.shown = false
            try await page.settle(for: .milliseconds(500))

            #expect(kept == page.trial.content, "the edit put the earlier wallpaper back")
            #expect(page.active == kept, "leaving the page after an edit took the preview off the display")
        }
    }

    @Test("Each edit reaches the display's configuration without a Save", .timeLimit(.minutes(1)))
    func editsCommitAsTheyHappen() async throws {
        try await withPage(displayID: 0xA171_0003) { page in
            try await page.toggleLoop()
            #expect(page.loops == !page.shown.playlistLoops, "the edit stayed in the page")
        }
    }

    @Test("Revert puts back the configuration the page opened with", .timeLimit(.minutes(1)))
    func revertRestoresTheOpeningConfiguration() async throws {
        try await withPage(displayID: 0xA171_0004) { page in
            try await page.toggleLoop()
            try #require(page.loops != page.shown.playlistLoops, "the edit never reached the display")

            try await page.press("Revert")
            try await page.settle(for: .seconds(2)) { page.loops == page.shown.playlistLoops }

            #expect(page.loops == page.shown.playlistLoops, "Revert left the edit on the display")
        }
    }

    @Test("Undo after leaving the page puts back the configuration it opened with, as one step", .timeLimit(.minutes(1)))
    func undoAfterLeavingRestoresTheOpeningConfiguration() async throws {
        try await withPage(displayID: 0xA171_0005) { page in
            try await page.toggleLoop()
            try #require(page.loops != page.shown.playlistLoops, "the edit never reached the display")

            page.mount.shown = false
            try await page.settle(for: .seconds(1)) { !page.undo.undoSteps.isEmpty }
            #expect(page.undo.undoSteps.count == 1, "the page's edits were not recorded as one step")

            let outcome = try #require(await page.undo.undo(), "Undo found nothing to put back")
            #expect(outcome.restored == [page.screen.name])
            #expect(page.loops == page.shown.playlistLoops, "Undo left the page's edit on the display")
            #expect(page.manager.getConfiguration(for: page.screen)?.wallpaperQueue == page.shown.wallpaperQueue)
        }
    }

    @Test("Revert after a preview and an edit puts back the wallpaper the page opened with", .timeLimit(.minutes(1)))
    func revertAfterAPreviewRestoresTheOpeningWallpaper() async throws {
        try await withPage(displayID: 0xA171_0006) { page in
            try await page.previewTrial()
            try await page.settle(for: .seconds(3)) { page.active == page.trial.content }
            try #require(page.active == page.trial.content, "the preview never reached the display")
            try await page.toggleLoop()

            try await page.press("Revert")
            try await page.settle(for: .seconds(2)) { page.active == page.shown.activeWallpaper }

            #expect(page.active == page.shown.activeWallpaper, "Revert left the previewed wallpaper on the display")
            #expect(page.loops == page.shown.playlistLoops)
        }
    }

    @Test("Undo after leaving the page during a preview still puts back the opening configuration", .timeLimit(.minutes(1)))
    func undoAfterLeavingDuringAPreviewRestores() async throws {
        try await withPage(displayID: 0xA171_0007) { page in
            try await page.toggleLoop()
            try await page.previewTrial()
            try await page.settle(for: .seconds(3)) { page.active == page.trial.content }
            try #require(page.active == page.trial.content, "the preview never reached the display")

            page.mount.shown = false
            try await page.settle(for: .seconds(2)) { !page.undo.undoSteps.isEmpty && page.active == page.shown.activeWallpaper }
            try #require(page.undo.undoSteps.count == 1, "leaving the page recorded no step")

            let outcome = try #require(await page.undo.undo(), "Undo found nothing to put back")
            #expect(outcome.restored == [page.screen.name], "Undo skipped the step the page recorded")
            #expect(page.loops == page.shown.playlistLoops)
        }
    }

    @Test("Opening a schedule with no time slots leaves it without slots", .timeLimit(.minutes(1)))
    func openingAnEmptyScheduleKeepsItEmpty() async throws {
        let emptySchedule: (inout ScreenConfiguration, WallpaperQueueEntry) -> Void = { config, trial in
            config.wallpaperMode = .schedule
            config.scheduleSlots = nil
            config.scheduleFallback = trial
        }
        try await withPage(displayID: 0xA171_0008, configure: emptySchedule) { page in
            try await page.settle(for: .seconds(1))
            #expect(page.manager.getConfiguration(for: page.screen)?.scheduleSlots == nil, "opening the page wrote default slots")
        }
    }

    @Test("Removing the previewed record puts the playing record back on the display", .timeLimit(.minutes(1)))
    func removingThePreviewedRecordRestoresPlayback() async throws {
        let playing = WallpaperQueueEntry(title: "A", content: .html(source: .inline("A"), config: .default))
        let twoRecords: (inout ScreenConfiguration, WallpaperQueueEntry) -> Void = { config, trial in
            config = ScreenConfiguration(screenID: config.screenID, wallpaper: playing.content)
            config.wallpaperMode = .playlist
            config.wallpaperQueue = [playing, trial]
            config.playlistCursorIndex = 0
        }
        try await withPage(displayID: 0xA171_0009, configure: twoRecords) { page in
            try await page.previewTrial()
            try await page.settle(for: .seconds(3)) { page.active == page.trial.content }
            try #require(page.active == page.trial.content, "the preview never reached the display")

            try await page.perform("Remove", on: page.trial.title)
            try await page.settle(for: .seconds(3)) { page.active == playing.content }

            let config = try #require(page.manager.getConfiguration(for: page.screen))
            #expect(config.wallpaperQueue?.map(\.id) == [playing.id])
            #expect(config.activeWallpaper == playing.content, "the removed record stayed on the display")
        }
    }

    @Test("A page leaving after a newer page took over Undo leaves the newer page's revert in place", .timeLimit(.minutes(1)))
    func leavingPageKeepsTheNewerPagesRevert() async throws {
        try await withPage(displayID: 0xA171_000A) { page in
            try await page.toggleLoop()
            try #require(page.undo.pageRevert != nil, "the first page never offered its revert")
            let opened = try #require(page.manager.getConfiguration(for: page.screen))
            let mount = PageMount()
            let (host, window) = Self.park(MountedAutomationPage(
                screen: page.screen, library: SavedLibraryModel(inputs: SavedLibraryModel.Inputs()),
                manager: page.manager, undo: page.undo, mount: mount
            ))
            defer { Self.unpark(window) }
            let newer = Page(
                manager: page.manager, undo: page.undo, screen: page.screen, host: host, window: window, mount: mount,
                shown: opened, trial: page.trial
            )
            try await newer.toggleLoop()
            try #require(newer.loops != opened.playlistLoops, "the newer page's edit never reached the display")

            page.mount.shown = false
            try await page.settle(for: .milliseconds(500))

            #expect(page.undo.pageRevert != nil, "the page that left took the newer page's revert with it")
            #expect(await page.undo.undo() == nil, "Undo ran a history step while the newer page held the revert")
            try await newer.settle(for: .seconds(2)) { newer.loops == opened.playlistLoops }
            #expect(newer.loops == opened.playlistLoops, "Undo did not run the newer page's revert")
        }
    }

    @Test("An edit the display's configuration never took leaves no undo step behind", .timeLimit(.minutes(1)))
    func unwrittenEditRecordsNoStep() async throws {
        try await withPage(displayID: 0xA171_000B) { page in
            try await page.settle(for: .seconds(3)) { Page.element(named: page.trial.title, in: page.host) != nil }
            page.manager.isTerminating = true
            try await page.press("Loop")
            try await page.settle(for: .milliseconds(300))
            page.manager.isTerminating = false
            try #require(page.loops == page.shown.playlistLoops, "the refused edit reached the display")

            page.mount.shown = false
            try await page.settle(for: .milliseconds(500))

            #expect(page.undo.undoSteps.isEmpty, "leaving the page recorded a step for an edit that never reached the display")
        }
    }

    @Test("Leaving a schedule whose slots cannot be saved asks first instead of closing", .timeLimit(.minutes(1)))
    func backWithUnsavableSlotsAsksFirst() async throws {
        let unsavable: (inout ScreenConfiguration, WallpaperQueueEntry) -> Void = { config, trial in
            config.wallpaperMode = .schedule
            config.scheduleSlots = [ScheduleSlot(startHour: 6, endHour: 12, label: "Morning")]
            config.scheduleFallback = trial
        }
        try await withPage(displayID: 0xA171_000C, configure: unsavable) { page in
            let language = AppLanguagePreference.current(in: .appScoped()).localizationBundle()
            try await page.settle(for: .seconds(1))
            try await page.press("List")
            try await page.settle(for: .milliseconds(300))
            try await page.press("Schedule")
            try await page.settle(for: .milliseconds(300))
            try await page.press(String(localized: "Back to \(page.screen.name)", bundle: language))
            try await page.settle(for: .milliseconds(300))

            #expect(page.mount.closes == 0, "Back closed the page and dropped an edit that was never saved")
        }
    }
}
