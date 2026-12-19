import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import os
import SwiftUI
import Testing

@MainActor
@Suite("Library selection and batch actions", .serialized)
struct LibrarySelectionTests {
    private let visible = ["a", "b", "c", "d", "e"]

    private static func page(_ name: String) -> WallpaperContent {
        .html(source: .inline(name), config: .default)
    }

    private func item(_ bookmark: WallpaperBookmark) -> LiveWallpaper.LibraryItem {
        LiveWallpaper.LibraryItem(
            id: "bookmark:\(bookmark.id)", title: bookmark.label, kind: .web, source: .bookmark(bookmark),
            isSteam: false, createdAt: bookmark.createdAt, lastUsedAt: nil, onDisplays: [],
            thumbnail: nil, metadata: nil, isVariant: false, parentID: nil, isSupported: true
        )
    }

    private func aerial() -> LiveWallpaper.LibraryItem {
        let asset = AerialAsset(
            id: "sky", url: URL(fileURLWithPath: "/tmp/sky.mov"), displayName: "Sky", category: nil, fileSize: 9,
            bookmarkData: Data("sky".utf8)
        )
        return LiveWallpaper.LibraryItem(
            id: "aerial:sky", title: "Sky", kind: .aerial, source: .aerial(asset), isSteam: false,
            createdAt: .distantPast, lastUsedAt: nil, onDisplays: [], thumbnail: nil, metadata: nil, isVariant: false,
            parentID: nil, isSupported: true
        )
    }

    #if !LITE_BUILD
    private func workshop(_ id: String, size: Int64?) -> LiveWallpaper.LibraryItem {
        let entry = WPEHistoryEntry(origin: WPEOrigin(
            workshopID: id, title: "Project \(id)", originalType: .scene, sourceFolderBookmark: Data([3]),
            cacheRelativePath: id, previewFileName: nil, requiresWindowsPlugin: false
        ), importedAt: .distantPast, sizeBytes: size)
        return LiveWallpaper.LibraryItem(
            id: "workshop:\(id)", title: entry.origin.title, kind: .scene, source: .workshop(entry), isSteam: true,
            createdAt: .distantPast, lastUsedAt: nil, onDisplays: [], thumbnail: nil, metadata: nil, isVariant: false,
            parentID: nil, isSupported: true
        )
    }
    #endif

    @Test("⌘-click adds and removes one card; a plain click opens and an ⌥-click applies without touching the selection")
    func commandClickToggles() {
        var selection = LibrarySelection()
        #expect(selection.click("b", modifiers: .command, in: visible) == .selectionChanged)
        #expect(selection.click("d", modifiers: .command, in: visible) == .selectionChanged)
        #expect(selection.ids == ["b", "d"])
        #expect(selection.click("b", modifiers: .command, in: visible) == .selectionChanged)
        #expect(selection.ids == ["d"])
        #expect(selection.click("a", modifiers: [], in: visible) == .open)
        #expect(selection.click("a", modifiers: .option, in: visible) == .quickApply)
        #expect(selection.ids == ["d"])
    }

    @Test("⇧-click selects every visible card between the anchor and the click; with no anchor it selects the card")
    func shiftClickSelectsRange() {
        var selection = LibrarySelection()
        #expect(selection.click("c", modifiers: .shift, in: visible) == .selectionChanged)
        #expect(selection.ids == ["c"])
        _ = selection.click("b", modifiers: .command, in: visible)
        _ = selection.click("e", modifiers: .shift, in: visible)
        #expect(selection.ids == ["b", "c", "d", "e"])
        _ = selection.click("a", modifiers: .shift, in: visible)
        #expect(selection.ids == ["a", "b", "c", "d", "e"], "the range ran from somewhere other than the anchor")
    }

    @Test("⌘A selects every visible card; Esc clears the selection first, then leaves picking, then passes on")
    func selectAllAndEscape() {
        var selection = LibrarySelection()
        selection.setPicking(true)
        selection.selectAll(visible)
        #expect(selection.ids == Set(visible))
        let cleared = selection.escape()
        #expect(cleared)
        #expect(selection.isEmpty)
        #expect(selection.isPicking)
        let leftPicking = selection.escape()
        #expect(leftPicking)
        #expect(!selection.isPicking)
        let consumed = selection.escape()
        #expect(!consumed, "Esc with nothing to clear did not reach the stage")
    }

    @Test("While picking a plain click toggles the card instead of opening it; Done drops the selection")
    func pickingClickToggles() {
        var selection = LibrarySelection()
        selection.setPicking(true)
        #expect(selection.click("a", modifiers: [], in: visible) == .selectionChanged)
        #expect(selection.click("c", modifiers: [], in: visible) == .selectionChanged)
        #expect(selection.click("a", modifiers: [], in: visible) == .selectionChanged)
        #expect(selection.ids == ["c"])
        selection.setPicking(false)
        #expect(selection == LibrarySelection())
    }

    @Test("A search or filter keeps only the cards still visible, and a range no longer starts at a hidden anchor")
    func retainKeepsVisibleOnly() {
        var selection = LibrarySelection()
        _ = selection.click("a", modifiers: .command, in: visible)
        _ = selection.click("c", modifiers: .command, in: visible)
        selection.retain(["a", "b", "d"])
        #expect(selection.ids == ["a"])
        #expect(selection.anchor == nil)
        _ = selection.click("d", modifiers: .shift, in: ["a", "b", "d"])
        #expect(selection.ids == ["a", "d"])
    }

    @Test("Leaving the library clears the selection and ends picking")
    func leavingResets() {
        var selection = LibrarySelection()
        selection.setPicking(true)
        selection.selectAll(visible)
        selection.reset()
        #expect(selection == LibrarySelection())
    }

    @Test("Deleting sorts saved entries into removals and Workshop projects into deletions only when their files go, skips aerials, and sums the space freed")
    func deletionPlanSorts() {
        let saved = item(WallpaperBookmark(label: "Saved", content: Self.page("1")))
        #if !LITE_BUILD
        let large = workshop("1", size: 3000)
        let small = workshop("2", size: 500)
        let local = workshop("local", size: nil)
        let plan = LibraryDeletionPlan([saved, aerial(), large, small, local]) { $0.id != local.id }
        #expect(plan.removals == [saved])
        #expect(plan.deletions == [large, small], "a project that keeps its files was counted as deleted from this Mac")
        #expect(plan.workshopRemovals == [local], "a project that keeps its files was not removed from the library")
        #expect(plan.freedBytes == 3500, "a project that keeps its files counted toward the space freed")
        #expect(!plan.freedBytesIsLowerBound)
        #endif
        let removalsOnly = LibraryDeletionPlan([saved, aerial()]) { _ in true }
        #expect(removalsOnly.removals == [saved])
        #expect(removalsOnly.deletions.isEmpty)
        #expect(removalsOnly.freedBytes == nil)
        #expect(LibraryDeletionPlan([aerial()]) { _ in true }.isEmpty)
    }

    #if !LITE_BUILD
    @Test("A project of unknown size still lets the known ones count toward the space freed")
    func deletionPlanCountsKnownSizes() {
        let plan = LibraryDeletionPlan([workshop("1", size: 3000), workshop("2", size: nil)]) { _ in true }
        #expect(plan.freedBytes == 3000, "one project of unknown size hid the space the others free")
        #expect(plan.freedBytesIsLowerBound, "a sum that leaves out a project of unknown size was offered as the full amount")
        let unknown = LibraryDeletionPlan([workshop("2", size: nil), workshop("3", size: nil)]) { _ in true }
        #expect(unknown.freedBytes == nil)
        #expect(!unknown.freedBytesIsLowerBound)
    }

    @Test("A variant selected with its Workshop project stays until the project's deletion succeeds and gets no undo step of its own")
    func variantGoesWithItsProject() throws {
        let project = workshop("1", size: 3000)
        guard case let .workshop(entry) = project.source else { throw CancellationError() }
        let manager = UndoTestManager()
        let bookmarks = BookmarkStore(persistence: InMemoryBookmarkPersistence())
        let stack = EditDeskUndoStack(
            manager: manager,
            router: ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true, confirmationTimeout: .seconds(5)),
            bookmarks: bookmarks
        )
        let stored = try #require(bookmarks.add(label: "Variant", content: Self.page("v"), wpeOrigin: entry.origin))
        var variant = item(stored)
        variant.isVariant = true
        variant.parentID = project.id
        let saved = try item(#require(bookmarks.add(label: "Saved", content: Self.page("s"))))

        let plan = LibraryDeletionPlan([variant, project, saved]) { _ in true }
        #expect(plan.removals == [saved], "undoing the batch would bring back a variant of a project that is gone")
        #expect(plan.variantRemovals == [variant])
        #expect(plan.count == 3)

        let suite = try TestScratch.defaultsSuite(prefix: "LibrarySelectionTests")
        defer { suite.discard() }
        let modal = ModalActions(
            inputs: ModalActions.Inputs(), bookmarks: bookmarks, thumbnails: ShelfThumbnailCache(), undo: stack,
            libraryBookmarks: LibraryBookmarkStore(defaults: suite.defaults), apply: { _, _ in }, applyToAll: { _, _ in }
        )
        HomePage.performBatchDeletion(plan, with: modal) {}
        #expect(bookmarks.bookmarks.map(\.id) == [stored.id], "a variant left before its project's deletion succeeded")
        #expect(stack.undoSteps.count == 1)
    }

    @Test("Several deletions failing together post one failure that counts them and names the first reason")
    func batchDeletionFailuresSummarize() {
        let model = InstalledLibraryModel()
        let toasts = EditDeskToastCenter()
        let summary = HomePage.DeletionFailures()
        for reason in ["First reason", "Second reason", "Third reason"] {
            model.errorMessage = reason
            HomePage.postInstalledLibraryError(model, to: toasts, failures: summary)
        }
        let failures = toasts.toasts.filter { $0.style == .failure }
        #expect(failures.count == 1, "each failed deletion posted its own failure")
        #expect(failures.first?.text.contains("3") == true)
        #expect(failures.first?.text.contains("First reason") == true)
    }
    #endif

    @Test("Removing several saved entries writes the saved list and the library bookmarks once each")
    func batchRemovalWritesOnce() throws {
        let persistence = InMemoryBookmarkPersistence()
        let bookmarks = BookmarkStore(persistence: persistence)
        let suite = try TestScratch.defaultsSuite(prefix: "LibrarySelectionTests")
        defer { suite.discard() }
        let marks = LibraryBookmarkStore(defaults: suite.defaults)
        let entries = try (1 ... 3).map { try #require(bookmarks.add(label: "Entry \($0)", content: Self.page("\($0)"))) }
        for entry in entries {
            marks.add(item(entry).id)
        }
        let modal = ModalActions(
            inputs: ModalActions.Inputs(), bookmarks: bookmarks, thumbnails: ShelfThumbnailCache(),
            libraryBookmarks: marks, apply: { _, _ in }, applyToAll: { _, _ in }
        )
        let savesBefore = persistence.saveCount
        let writes = OSAllocatedUnfairLock(initialState: 0)
        let token = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: suite.defaults, queue: nil
        ) { _ in writes.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(token) }

        modal.removeFromSaved(entries.map(item))

        #expect(bookmarks.bookmarks.isEmpty)
        #expect(marks.ids.isEmpty)
        #expect(persistence.saveCount - savesBefore == 1, "each removed entry rewrote the saved list")
        #expect(writes.withLock { $0 } == 1, "each removed entry rewrote the library bookmarks")
    }

    @Test("Entries removed together are one undo step with one toast; one undo puts them all back in place", .timeLimit(.minutes(1)))
    func batchRemovalIsOneStep() async throws {
        let manager = UndoTestManager()
        let bookmarks = BookmarkStore(persistence: InMemoryBookmarkPersistence())
        let suite = try TestScratch.defaultsSuite(prefix: "LibrarySelectionTests")
        defer { suite.discard() }
        let marks = LibraryBookmarkStore(defaults: suite.defaults)
        let stack = EditDeskUndoStack(
            manager: manager,
            router: ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true, confirmationTimeout: .seconds(5)),
            bookmarks: bookmarks, libraryBookmarks: marks
        )
        var announced: [UUID] = []
        stack.onRecord = { _, stepID in announced.append(stepID) }
        let first = try #require(bookmarks.add(label: "First", content: Self.page("1")))
        let second = try #require(bookmarks.add(label: "Second", content: Self.page("2")))
        let third = try #require(bookmarks.add(label: "Third", content: Self.page("3")))
        let fourth = try #require(bookmarks.add(label: "Fourth", content: Self.page("4")))
        marks.add(item(second).id)
        let modal = ModalActions(
            inputs: ModalActions.Inputs(), bookmarks: bookmarks, thumbnails: ShelfThumbnailCache(), undo: stack,
            libraryBookmarks: marks, apply: { _, _ in }, applyToAll: { _, _ in }
        )

        modal.removeFromSaved([item(fourth), item(second)])
        #expect(bookmarks.bookmarks.map(\.id) == [first.id, third.id])
        #expect(stack.undoSteps.count == 1)
        #expect(announced == stack.undoSteps.map(\.id), "the removals posted more than one toast")
        #expect(!marks.contains(item(second).id))

        let undone = try #require(await stack.undo())
        #expect(Set(undone.restored) == ["Second", "Fourth"])
        #expect(bookmarks.bookmarks.map(\.id) == [first.id, second.id, third.id, fourth.id])
        #expect(marks.contains(item(second).id), "the library bookmark did not come back with its entry")
        #expect(stack.undoSteps.isEmpty)

        _ = try #require(await stack.redo())
        #expect(bookmarks.bookmarks.map(\.id) == [first.id, third.id])
        _ = try #require(await stack.undo())
        #expect(bookmarks.bookmarks.map(\.id) == [first.id, second.id, third.id, fourth.id])
    }

    @Test("Adding to a display's playlist appends only what the queue lacks and keeps its mode and settings")
    func playlistAppendKeepsSettings() throws {
        let manager = UndoTestManager()
        let screen = manager.left
        let existing = WallpaperQueueEntry(title: "One", content: Self.page("1"))
        manager.editAutomation(on: screen) { configuration in
            configuration.wallpaperMode = .libraryShuffle
            configuration.wallpaperQueue = [existing]
            configuration.playlistRotationMinutes = 30
            configuration.shufflePlaylist = true
            configuration.playlistLoops = false
            configuration.libraryShuffleExcludedIDs = ["skip"]
        }
        let before = try #require(manager.configuration(on: screen))

        let appended = manager.appendToWallpaperQueue([
            WallpaperQueueEntry(title: "One again", content: Self.page("1")),
            WallpaperQueueEntry(title: "Two", content: Self.page("2")),
            WallpaperQueueEntry(title: "Two again", content: Self.page("2")),
        ], for: screen)

        #expect(appended)
        let after = try #require(manager.configuration(on: screen))
        #expect(after.wallpaperQueue?.map(\.title) == ["One", "Two"])
        #expect(after.wallpaperQueue?.first?.id == existing.id)
        #expect(after.wallpaperMode == .libraryShuffle)
        #expect(after.playlistRotationMinutes == before.playlistRotationMinutes)
        #expect(after.shufflePlaylist == before.shufflePlaylist)
        #expect(after.playlistLoops == before.playlistLoops)
        #expect(after.playlistAutoAdvance == before.playlistAutoAdvance)
        #expect(after.libraryShuffleExcludedIDs == before.libraryShuffleExcludedIDs)
        #expect(after.scheduleSlots == before.scheduleSlots)
    }

    @Test("Adding several wallpapers to a display's playlist posts one toast whose Undo puts the queue back", .timeLimit(.minutes(1)))
    func playlistAppendUndoes() async throws {
        let manager = UndoTestManager()
        let screen = manager.left
        let bookmarks = BookmarkStore(persistence: InMemoryBookmarkPersistence())
        let stack = EditDeskUndoStack(
            manager: manager,
            router: ApplyRouter(manager: manager, bookmarks: bookmarks, sceneCapable: true, confirmationTimeout: .seconds(5)),
            bookmarks: bookmarks
        )
        let toasts = EditDeskToastCenter()
        manager.editAutomation(on: screen) { $0.wallpaperQueue = [WallpaperQueueEntry(title: "One", content: Self.page("1"))] }
        let before = try #require(manager.configuration(on: screen)).effectiveWallpaperQueue.map(\.id)
        let second = try #require(bookmarks.add(label: "Second", content: Self.page("2")))
        let third = try #require(bookmarks.add(label: "Third", content: Self.page("3")))

        HomePage.addToPlaylist([item(second), item(third)], on: screen, manager: manager, undo: stack, toasts: toasts)
        #expect(manager.configuration(on: screen)?.effectiveWallpaperQueue.map(\.title) == ["One", "Second", "Third"])
        let toast = try #require(toasts.toasts.last, "adding to the playlist posted no toast")
        #expect(toast.undoStepID != nil)
        #expect(toast.undoStepID == stack.undoSteps.last?.id)

        _ = try #require(await stack.undo(), "the addition left nothing to undo")
        #expect(manager.configuration(on: screen)?.effectiveWallpaperQueue.map(\.id) == before)
    }

    @Test("A destructive row in a library or scheme menu is drawn red; other rows keep the system color")
    func destructiveMenuRowsAreRed() async throws {
        let sections = [
            [StageMenuItem(title: "Keep", isEnabled: true) {}],
            [StageMenuItem(title: "Delete", isEnabled: true, isDestructive: true) {}],
        ]
        let host = NSHostingView(rootView: Color.gray.frame(width: 80, height: 80).contextMenu {
            WallpaperMenuRows(sections: sections)
        })
        host.frame = CGRect(x: 0, y: 0, width: 80, height: 80)
        let window = ParkedTestWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.parkOffScreen()
        host.layoutSubtreeIfNeeded()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try await Task.sleep(for: .milliseconds(200))
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: 40, y: 40), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let rows = try #require(host.menu(for: event)).items.filter { !$0.isSeparatorItem }

        #expect(rows.map(\.title) == ["Keep", "Delete"])
        #expect(rows.first?.attributedTitle == nil)
        let color = rows.last?.attributedTitle?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let red = try #require(color?.usingColorSpace(.sRGB), "the destructive row kept the system text color")
        #expect(red.redComponent > 2 * red.greenComponent)
    }
}
