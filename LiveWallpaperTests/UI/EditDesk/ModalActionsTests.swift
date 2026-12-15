import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Edit Desk modal actions")
struct ModalActionsTests {
    @MainActor
    private final class Fixture {
        var items: [LiveWallpaper.LibraryItem] = []
        var displays: [ModalActions.Display] = []
        var applied: [(ApplyIntent, CGDirectDisplayID)] = []
        var appliedToAll: [[CGDirectDisplayID]] = []
        let bookmarks = BookmarkStore(persistence: InMemoryBookmarkPersistence())
        #if !LITE_BUILD
        var phase = WorkshopDownloadCoordinator.DownloadPhase.idle
        var remoteEpochs: [String: Double] = [:]
        #endif

        func inputs() -> ModalActions.Inputs {
            var inputs = ModalActions.Inputs()
            inputs.item = { id in self.items.first { $0.id == id } }
            inputs.displays = { self.displays }
            #if !LITE_BUILD
            inputs.localInfo = { _ in nil }
            #endif
            return inputs
        }

        func modal(inputs: ModalActions.Inputs? = nil, cache: ShelfThumbnailCache = ShelfThumbnailCache()) -> ModalActions {
            ModalActions(
                inputs: inputs ?? self.inputs(), bookmarks: bookmarks, thumbnails: cache,
                apply: { self.applied.append(($0, $1)) }, applyToAll: { self.appliedToAll.append($1) }
            )
        }
    }

    private func item(_ bookmark: WallpaperBookmark) -> LiveWallpaper.LibraryItem {
        let kind: LiveWallpaper.LibraryItem.Kind = switch bookmark.content {
        case .video: .video
        case .html: .web
        case .scene: .scene
        }
        return LiveWallpaper.LibraryItem(
            id: "bookmark:\(bookmark.id)", title: bookmark.label, kind: kind, source: .bookmark(bookmark),
            isSteam: false, createdAt: bookmark.createdAt, lastUsedAt: bookmark.lastUsedAt, onDisplays: [],
            thumbnail: .bookmark(bookmark), metadata: nil, isVariant: false, parentID: nil, isSupported: true
        )
    }

    private func video() -> WallpaperBookmark {
        WallpaperBookmark(label: "Video", content: .video(bookmarkData: Data([1])))
    }

    private func value(_ kind: WallpaperFact.Kind, in facts: [WallpaperFact]) -> String? {
        facts.first { $0.kind == kind }?.value
    }

    @Test("Taking a video out of System Wallpaper waits for the confirmation")
    func removingFromSystemWallpaperConfirmsFirst() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModalActionsTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let published = video()
        let manifest = SystemWallpaperManifest(version: SystemWallpaperManifest.currentVersion, items: [
            .init(id: published.id.uuidString, title: "Video", fileName: "video.mov", thumbnailFileName: nil, addedAt: .distantPast),
        ])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try SystemWallpaperCoding.encoder.encode(manifest).write(to: root.appendingPathComponent("manifest.json"))
        let service = WallpaperExportService(dependencies: .init(
            sharedRoot: root, resolver: .live, now: Date.init, makeThumbnailJPEG: { _ in nil }
        ))
        var pending: [PendingDestructive] = []
        let fixture = Fixture()
        let modal = ModalActions(
            inputs: fixture.inputs(), bookmarks: fixture.bookmarks, thumbnails: ShelfThumbnailCache(),
            exportService: service, confirm: { pending.append($0) }, apply: { _, _ in }, applyToAll: { _, _ in }
        )
        let remove = String(localized: "Remove from System Wallpaper", bundle: .appLanguage)
        let row = try #require(
            modal.menuItems(for: item(published), requestRename: {}, requestDelete: {}).flatMap(\.self)
                .first { $0.title == remove }
        )

        row.action()
        #expect(service.isPublished(bookmarkID: published.id), "the row removed the video before any confirmation")
        let confirmation = try #require(pending.first, "the row asked for no confirmation")
        guard case let .removeSystemWallpaper(title, _) = confirmation.action else {
            Issue.record("the confirmation is not the System Wallpaper removal")
            return
        }
        #expect(title == published.label)
        confirmation.perform()
        #expect(!service.isPublished(bookmarkID: published.id), "confirming left the video in System Wallpaper")
    }

    @Test("A failed System Wallpaper removal reaches the failure report")
    func failedSystemWallpaperRemovalIsReported() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModalActionsTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let published = video()
        let manifest = SystemWallpaperManifest(version: SystemWallpaperManifest.currentVersion, items: [
            .init(id: published.id.uuidString, title: "Video", fileName: "video.mov", thumbnailFileName: nil, addedAt: .distantPast),
        ])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try SystemWallpaperCoding.encoder.encode(manifest).write(to: root.appendingPathComponent("manifest.json"))
        var dependencies = WallpaperExportService.Dependencies(
            sharedRoot: root, resolver: .live, now: Date.init, makeThumbnailJPEG: { _ in nil }
        )
        dependencies.writeManifestData = { _, _ in throw CocoaError(.fileWriteNoPermission) }
        let service = WallpaperExportService(dependencies: dependencies)
        var reported: [String] = []
        let fixture = Fixture()
        let modal = ModalActions(
            inputs: fixture.inputs(), bookmarks: fixture.bookmarks, thumbnails: ShelfThumbnailCache(),
            exportService: service, confirm: { $0.perform() }, reportFailure: { reported.append($0) },
            apply: { _, _ in }, applyToAll: { _, _ in }
        )
        let remove = String(localized: "Remove from System Wallpaper", bundle: .appLanguage)
        let row = try #require(
            modal.menuItems(for: item(published), requestRename: {}, requestDelete: {}).flatMap(\.self)
                .first { $0.title == remove }
        )

        row.action()
        #expect(service.isPublished(bookmarkID: published.id))
        #expect(reported.count == 1, "a failed removal told the user nothing")
    }

    @Test func bookmarkActionsUseCurrentIdentityAndDisappearWithTheItem() throws {
        let fixture = Fixture()
        let saved = try #require(fixture.bookmarks.add(label: "Saved", content: .video(bookmarkData: Data([1]))))
        var current = item(saved)
        fixture.items = [current]
        let modal = fixture.modal()
        let actions = modal.actions(for: current)
        #expect(actions.removeFromSaved != nil)
        #expect(actions.deleteInstalled == nil)
        #expect(actions.checkForUpdate == nil)
        #expect(actions.cancelUpdate == nil)
        #expect(actions.openInSteam == nil)
        var renamed = saved
        renamed.label = "Renamed"
        current.source = .bookmark(renamed)
        fixture.items = [current]
        actions.applyTo(9)
        guard case let .bookmark(received) = try #require(fixture.applied.first).0 else {
            Issue.record("Expected bookmark intent")
            return
        }
        #expect(received == renamed)
        #expect(fixture.applied.first?.1 == 9)
        fixture.items = []
        actions.applyTo(9)
        actions.removeFromSaved?()
        #expect(fixture.applied.count == 1)
        #expect(fixture.bookmarks.bookmarks.count == 1)
        fixture.items = [current]
        actions.removeFromSaved?()
        #expect(fixture.bookmarks.bookmarks.isEmpty)
    }

    @Test("All Displays runs each display's apply task inside one manual switch group", .timeLimit(.minutes(1)))
    func applyAllTasksShareOneSwitchGroup() async throws {
        let queue = HomePage.ApplyQueue()
        let screens = [UndoTestManager.makeScreen("Group Left", x: 0), UndoTestManager.makeScreen("Group Right", x: 800)]
        var groups: [WallpaperSwitchGroup?] = []
        queue.runEach(screens) { _, _ in groups.append(WallpaperSwitchGroup.current) }
        while !queue.inFlight.isEmpty {
            await Task.yield()
        }
        #expect(groups.count == 2)
        let group = try #require(groups.first ?? nil, "the apply tasks ran outside any switch group")
        #expect(group.pace == .manual)
        #expect(groups.allSatisfy { $0 === group })
    }

    private func image() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try #require(context.makeImage())
    }

    #if !LITE_BUILD
    private func workshop(
        _ id: String, originalType: WPEType = .scene, importedAt: Date = .distantPast, sourceFolderBookmark: Data = Data([3])
    ) -> LiveWallpaper.LibraryItem {
        let entry = WPEHistoryEntry(origin: WPEOrigin(
            workshopID: id, title: "Installed", originalType: originalType, sourceFolderBookmark: sourceFolderBookmark,
            cacheRelativePath: id, previewFileName: nil, requiresWindowsPlugin: true
        ), importedAt: importedAt, sizeBytes: 5_000_000)
        return LiveWallpaper.LibraryItem(
            id: "workshop:\(id)", title: entry.origin.title, kind: .scene, source: .workshop(entry),
            isSteam: UInt64(id) != nil, createdAt: importedAt, lastUsedAt: nil, onDisplays: [],
            thumbnail: .workshop(entry), metadata: nil, isVariant: false, parentID: nil, isSupported: true
        )
    }

    @Test func unsupportedItemCannotApplyAndSaysWhy() async {
        let modal = Fixture().modal()
        var unsupported = workshop("123")
        unsupported.isSupported = false
        let blocked = await modal.content(for: unsupported)
        #expect(!blocked.canApply)
        #expect(blocked.notice == String(localized: "Can't run on this Mac", bundle: .appLanguage))
        var missing = item(video())
        missing.isSourceMissing = true
        let stale = await modal.content(for: missing)
        #expect(stale.canApply)
        #expect(stale.notice == DropFailure.sourceMissing.toastText)
    }

    private static let posted = Date(timeIntervalSince1970: 1_758_283_200)

    private func steamItem(
        tags: [String], updated: Date? = nil, rating: WorkshopRating = .score(0.68, votesUp: 36, votesDown: 17)
    ) throws -> WorkshopQueryItem {
        try WorkshopQueryItem(
            id: 42, rawTitle: "Rain", shortDescription: "", creatorID: "76561198000000000", creatorPersonaName: "kaze",
            previewImageURL: nil, fileSizeBytes: 95_500_000, timeUpdated: updated ?? Self.posted,
            subscriptionCount: 2900, viewCount: 1300, favoriteCount: 134,
            rating: rating, timeCreated: Self.posted, tags: tags,
            visibility: .public, isBanned: false,
            steamCommunityURL: #require(URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=42"))
        )
    }

    @Test("Steam fills the rows the library lacks; the library keeps its type, size, source and dates")
    func steamMergeKeepsTheLibrarysOwnRows() throws {
        let locale = AppLanguagePreference.current.locale
        var content = WallpaperModalContent(itemID: "workshop:42", title: "Rain", kind: .scene)
        content.facts = [
            WallpaperFact(kind: .type, value: "Local type"), WallpaperFact(kind: .size, value: "25 MB"),
            WallpaperFact(kind: .ageRating, value: "Local rating"), WallpaperFact(kind: .source, value: "Steam Workshop"),
            WallpaperFact(kind: .imported, value: "Sep 19"),
        ]
        content.tags = [WallpaperTagChip(raw: "Local tag", label: "Local tag")]
        var merged = content
        try merged.mergeSteam(steamItem(tags: ["Everyone", "Abstract"]), now: Self.posted, locale: locale)
        #expect(merged.facts.map(\.kind) == [.type, .author, .rating, .size, .ageRating, .stats, .posted, .source, .imported])
        #expect(value(.type, in: merged.facts) == "Local type")
        #expect(value(.size, in: merged.facts) == "25 MB")
        #expect(value(.ageRating, in: merged.facts) == WorkshopTagLocalization.displayName("Everyone"), "Steam's rating is the current one")
        #expect(merged.tags.map(\.label) == [WorkshopTagLocalization.displayName("Abstract")])
        // Control: Steam without tags leaves the manifest's chips.
        var untagged = content
        try untagged.mergeSteam(steamItem(tags: []), now: Self.posted, locale: locale)
        #expect(untagged.tags.map(\.label) == ["Local tag"])
    }

    private func coverEntry() -> WPEHistoryEntry {
        WPEHistoryEntry(origin: WPEOrigin(
            workshopID: "3413921910", title: "Meteors", originalType: .scene, sourceFolderBookmark: Data([4]),
            cacheRelativePath: nil, previewFileName: "preview.gif"
        ), importedAt: Date(timeIntervalSince1970: 1_727_000_000), lastUsedAt: Date(timeIntervalSince1970: 1_727_000_000))
    }

    @Test("A cover save waits out its delay, and a newer capture asked for by then or during its own capture drops it")
    func aNewerCaptureDropsTheCoverSave() async throws {
        let entry = coverEntry()
        let frame = try image()
        var captures = 0
        var stored: [WPEHistoryEntry] = []
        let start = ContinuousClock.now
        await HomePage.saveWorkshopCover(
            after: .milliseconds(50), isNewest: { true }, target: { entry },
            capture: { captures += 1; return frame }, store: { stored.append($1) }
        )
        #expect(ContinuousClock.now - start >= .milliseconds(50), "the frame was taken before the delay ran out")
        #expect(captures == 1 && stored == [entry], "control: a save nothing overtook stored nothing")

        await HomePage.saveWorkshopCover(
            after: .milliseconds(1), isNewest: { false }, target: { entry },
            capture: { captures += 1; return frame }, store: { stored.append($1) }
        )
        #expect(captures == 1, "a save a newer capture overtook during its wait still took a frame")
        var newest = true
        await HomePage.saveWorkshopCover(
            after: .zero, isNewest: { newest }, target: { entry },
            capture: { newest = false; return frame }, store: { stored.append($1) }
        )
        #expect(stored == [entry], Comment(rawValue: "an overtaken save was stored: \(stored.count) saves"))
    }

    @Test("An installed Application item with a newer Workshop version offers no update")
    func installedApplicationOffersNoUpdate() throws {
        let application = workshop("123", originalType: .application)
        let scene = workshop("456")
        let entries = try [application, scene].map { item in
            guard case let .workshop(entry) = item.source else { throw CancellationError() }
            return entry
        }
        let installed = InstalledLibraryModel(dependencies: InstalledLibraryModel.Dependencies(
            loadEntries: { entries },
            loadRemoteUpdateEpochs: { ["123": 1000, "456": 1000] },
            saveRemoteUpdateEpochs: { _ in },
            loadLastUpdateCheckEpoch: { 1000 },
            saveLastUpdateCheckEpoch: { _ in },
            makeMetadataService: { SteamWorkshopMetadataService(retryPolicy: RetryVirtualClock().makePolicy()) },
            now: { Date(timeIntervalSince1970: 1000) },
            sleep: { _ in throw CancellationError() }
        ))
        installed.onAppear()
        defer { installed.onDisappear() }
        let fixture = Fixture()
        fixture.items = [application, scene]
        var inputs = fixture.inputs()
        inputs.installedLibrary = installed
        var updated: [String] = []
        inputs.update = { updated.append($0.origin.workshopID) }
        let modal = fixture.modal(inputs: inputs)

        let sceneUpdate = try #require(modal.actions(for: scene).checkForUpdate, "control: a scene with a newer version offered no update")
        sceneUpdate()
        #expect(updated == ["456"])
        modal.actions(for: application).checkForUpdate?()
        #expect(updated == ["456"], "an Application item was sent to download as an update")
    }
    #endif
}
