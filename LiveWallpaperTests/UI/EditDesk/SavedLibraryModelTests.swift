import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Observation
import os
import Testing

@MainActor
@Suite("Saved library model")
struct SavedLibraryModelTests {
    @Test("Search matches the whole localized type and keeps the original text for title fragments")
    func localizedKindSearch() {
        let kind = LibraryItem.Kind.video.localizedName
        let model = SavedLibraryModel(inputs: inputs([bookmark("12345")]))
        model.query = "  \(kind)  "
        #expect(model.visibleItems.map(\.title) == ["12345"])
        if kind.count > 1 {
            model.query = String(kind.dropLast())
            #expect(model.visibleItems.isEmpty)
        }
        model.query = " 234 "
        #expect(model.visibleItems.isEmpty)
        model.query = "234"
        #expect(model.visibleItems.map(\.title) == ["12345"])
    }

    private func bookmark(_ title: String, used: Double? = nil, created: Double = 0) -> WallpaperBookmark {
        WallpaperBookmark(
            label: title, content: .video(bookmarkData: Data(title.utf8)),
            createdAt: Date(timeIntervalSince1970: created),
            lastUsedAt: used.map { Date(timeIntervalSince1970: $0) }
        )
    }

    private func aerial(_ id: String = "sky", in directory: String = "/", bookmark: String? = nil) -> AerialAsset {
        AerialAsset(
            id: id, url: URL(fileURLWithPath: directory).appendingPathComponent("\(id).mov"), displayName: id,
            category: nil, fileSize: nil, bookmarkData: Data((bookmark ?? id).utf8)
        )
    }

    private func inputs(_ bookmarks: [WallpaperBookmark] = [], aerials: [AerialAsset] = []) -> SavedLibraryModel.Inputs {
        var inputs = SavedLibraryModel.Inputs()
        inputs.bookmarks = { bookmarks }
        inputs.aerials = { .init(assets: aerials, isAuthorized: true, isScanning: false) }
        return inputs
    }

    @Test("Leaving Size or ending browsing stops subsequent probes and rejects the cancelled result")
    func sizeProbeCancellationDoesNotUpdateRows() async throws {
        @MainActor final class Probe {
            var labels: [String] = []
            var continuation: CheckedContinuation<LibraryMetadata?, Never>?

            func read(_ bookmark: WallpaperBookmark) async -> LibraryMetadata? {
                labels.append(bookmark.label)
                return await withCheckedContinuation { continuation = $0 }
            }

            func finish() {
                continuation?.resume(returning: .video(.init(resolution: nil, isHDR: false, duration: nil, fileSize: 500, probedAt: .distantPast)))
                continuation = nil
            }
        }
        let probe = Probe()
        var input = inputs([bookmark("First"), bookmark("Second")])
        input.probeMetadata = { await probe.read($0) }
        let suite = "SavedLibraryModelTests.\(#function)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = SavedLibraryModel(inputs: input, defaults: defaults)
        model.beginBrowsing()
        model.sort = .size
        let firstDeadline = ContinuousClock.now + .seconds(3)
        while probe.labels.isEmpty, ContinuousClock.now < firstDeadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(probe.labels == ["First"])
        model.sort = .name
        probe.finish()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(probe.labels == ["First"])
        #expect(model.items.allSatisfy { $0.metadata == nil })
        model.sort = .size
        let secondDeadline = ContinuousClock.now + .seconds(3)
        while probe.labels.count < 2, ContinuousClock.now < secondDeadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(probe.labels == ["First", "First"])
        model.endBrowsing()
        probe.finish()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(probe.labels.count == 2)
        #expect(model.items.allSatisfy { $0.metadata == nil })
        model.refresh()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(probe.labels.count == 2, "refreshing a hidden library restarted file probes")
    }

    @Test("The library order survives a new model and follows a write to its key", .timeLimit(.minutes(1)))
    func libraryOrderPersists() async throws {
        let suite = "SavedLibraryModelTests.\(#function)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = SavedLibraryModel(inputs: inputs(), defaults: defaults)
        #expect(model.sort == .recentlyUsed, "control: an empty store starts on Recently Used")
        model.sort = .name
        #expect(SavedLibraryModel(inputs: inputs(), defaults: defaults).sort == .name, "a new model forgot the order")

        settings.set(SavedLibraryModel.Sort.size.rawValue, forKey: EditDeskPreferences.libraryOrder)
        await settle { model.sort == .size }
        #expect(model.sort == .size, "a live model missed the order written from Settings")
    }

    @Test("Sorting a list by an order matches the library's own rows in that order")
    func sortedMatchesLibraryOrder() throws {
        let suite = "SavedLibraryModelTests.\(#function)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = SavedLibraryModel(
            inputs: inputs(
                [bookmark("Beta", used: 30, created: 10), bookmark("Alpha", created: 20), bookmark("Gamma", used: 40, created: 5)],
                aerials: [aerial("Delta")]
            ),
            defaults: defaults
        )
        for order in SavedLibraryModel.Sort.allCases {
            model.sort = order
            #expect(model.sorted(model.items.reversed(), by: order).map(\.id) == model.visibleItems.map(\.id), "\(order)")
        }
    }


    @Test("Bookmarks keeps only the marked rows, and follows a mark added or taken off")
    func bookmarksChipKeepsOnlyMarkedRows() {
        let marked = bookmark("Marked")
        let plain = bookmark("Plain")
        let marks = OSAllocatedUnfairLock<Set<LibraryItem.ID>>(initialState: ["bookmark:\(marked.id)", "aerial:/sky.mov", "bookmark:gone"])
        var source = inputs([marked, plain], aerials: [aerial()])
        source.libraryBookmarks = { marks.withLock { $0 } }
        let model = SavedLibraryModel(inputs: source)
        model.filter.bookmarksOnly = true
        #expect(Set(model.visibleItems.map(\.id)) == ["bookmark:\(marked.id)", "aerial:/sky.mov"])

        marks.withLock { $0 = ["bookmark:\(plain.id)"] }
        model.refresh()
        #expect(model.visibleItems.map(\.title) == ["Plain"])
        model.filter.bookmarksOnly = false
        #expect(model.visibleItems.count == 3, "control: the other rows left the library, not just the filter")
    }

    @Test("Bookmarks only and Recent only together keep the marked rows among the recently used")
    func bookmarksOnlyAndRecentOnlyCombine() {
        let markedUsed = bookmark("Marked used", used: 10)
        let markedUnused = bookmark("Marked unused")
        let plainUsed = bookmark("Plain used", used: 20)
        var source = inputs([markedUsed, markedUnused, plainUsed])
        source.libraryBookmarks = { ["bookmark:\(markedUsed.id)", "bookmark:\(markedUnused.id)"] }
        let model = SavedLibraryModel(inputs: source)
        model.filter.bookmarksOnly = true
        model.filter.recentOnly = true
        #expect(model.visibleItems.map(\.title) == ["Marked used"])
        #expect(model.filter.activeCount == 2)
        model.filter = SavedLibraryModel.Filter()
        #expect(model.visibleItems.count == 3, "control: Reset brings back every row")
        #expect(model.filter.activeCount == 0)
    }

    #if !LITE_BUILD
    @Test("A search finds a row by its translated name")
    func searchFindsTranslatedName() {
        let title = "夕阳下的海边小镇 \(UUID())"
        let model = SavedLibraryModel(inputs: inputs([bookmark(title), bookmark("Alpha")]))
        model.query = "seaside"
        #expect(model.visibleItems.isEmpty)
        let changed = OSAllocatedUnfairLock(initialState: false)
        _ = withObservationTracking { model.visibleItems } onChange: {
            changed.withLock { $0 = true }
        }
        WPEPropertyLabelTranslator.wallpaperNames.store([(title, "Seaside town at sunset")])
        #expect(changed.withLock { $0 })
        #expect(model.visibleItems.map(\.title) == [title], "the row is not found by its translated name")
    }
    #endif

    @Test func missingSourcesAreMarkedAndProbedOnce() async {
        let present = bookmark("Present")
        let missing = bookmark("Missing")
        var probes = 0
        var source = inputs([present, missing])
        source.sourceAvailable = { item in
            probes += 1
            guard case let .bookmark(bookmark) = item else { return true }
            return bookmark.id != missing.id
        }
        let model = SavedLibraryModel(inputs: source)
        #expect(model.visibleItems.filter(\.isSourceMissing).isEmpty)
        await model.probeSources()
        #expect(model.visibleItems.filter(\.isSourceMissing).map(\.id) == ["bookmark:\(missing.id)"])
        let probed = probes
        model.refresh()
        #expect(probes == probed, "an unchanged row was probed again")
        #expect(model.items.filter(\.isSourceMissing).map(\.id) == ["bookmark:\(missing.id)"])
    }

    @Test("A bookmark that did not resolve is resolved again by the next refresh")
    func unresolvedBookmarkIsRetriedOnTheNextRefresh() {
        let playing = Data("sky from an earlier scan".utf8)
        var source = inputs(aerials: [aerial()])
        source.activeWallpapers = { [(7, .video(bookmarkData: playing))] }
        var resolvable = false
        source.filePath = { $0 != playing || resolvable ? "/sky.mov" : nil }
        let model = SavedLibraryModel(inputs: source)
        #expect(model.items.first?.onDisplays == [])
        resolvable = true
        model.refresh()
        #expect(model.items.first?.onDisplays == [7], "a bookmark that failed to resolve once was never resolved again")
    }

    /// Holds each availability probe until the test answers it, so the test picks the order they finish in.
    @MainActor
    private final class ProbeGate {
        private var parked: [CheckedContinuation<Bool, Never>] = []

        var pending: Int {
            parked.count
        }

        func park() async -> Bool {
            await withCheckedContinuation { parked.append($0) }
        }

        func answer(_ index: Int, available: Bool) {
            parked.remove(at: index).resume(returning: available)
        }
    }

    private func settle(_ isDone: () -> Bool) async {
        for _ in 0 ..< 200 where !isDone() {
            await Task.yield()
        }
    }

    @Test("An older probe that finishes after a recheck does not overwrite the recheck's result", .timeLimit(.minutes(1)))
    func lateProbeKeepsTheNewerResult() async {
        let row = bookmark("Row")
        let gate = ProbeGate()
        var source = inputs([row])
        source.aerials = { .init() }
        source.sourceAvailable = { _ in await gate.park() }
        let model = SavedLibraryModel(inputs: source)
        await settle { gate.pending == 1 }
        let recheck = Task { await model.recheck(.bookmark(row)) }
        await settle { gate.pending == 2 }
        gate.answer(1, available: false)
        await recheck.value
        #expect(model.items.first?.isSourceMissing == true)
        gate.answer(0, available: true)
        // Every chance for the late answer to land.
        await settle { model.items.first?.isSourceMissing == false }
        #expect(model.items.first?.isSourceMissing == true, "the older probe overwrote the recheck's newer result")
    }

    private func origin(
        _ id: String, type: WPEType = .scene, location: WPEResourceLocation? = nil,
        missing: [String] = [], windowsPlugin: Bool = false
    ) -> WPEOrigin {
        WPEOrigin(
            workshopID: id, title: "Installed \(id)", originalType: type,
            sourceFolderBookmark: Data(), cacheRelativePath: nil, previewFileName: nil, resourceLocation: location,
            missingDependencyIDs: missing, requiresWindowsPlugin: windowsPlugin
        )
    }

    private func descriptor(overrides: [String: WallpaperEngineProjectPropertyValue] = [:]) -> SceneDescriptor {
        SceneDescriptor(
            workshopID: "123", cacheRelativePath: "scene", entryFile: "scene.json", capabilityTier: .imageOnly,
            propertyOverrides: overrides, presetID: "preset", presetSnapshot: ["speed": .number(1)]
        )
    }

    #if !LITE_BUILD

    @Test func sceneOverridesKeepAVariantRow() {
        let entry = WPEHistoryEntry(origin: origin("123"), importedAt: .distantPast)
        var saved = bookmark("Variant")
        saved.wpeOrigin = entry.origin
        saved.content = .scene(descriptor(overrides: ["speed": .number(2)]))
        var source = inputs([saved])
        source.history = { [entry] }
        let model = SavedLibraryModel(inputs: source)
        let variant = model.items.first { $0.id == "bookmark:\(saved.id)" }
        #expect(model.visibleItems.count == 2)
        #expect(variant?.isVariant == true)
        #expect(variant?.parentID == "workshop:123")
        #expect(variant?.source == .bookmark(saved))
    }

    @Test("With no source lit every row is listed and no filter is counted")
    func noLitSourceListsEveryRow() {
        let entry = WPEHistoryEntry(origin: origin("123"), importedAt: .distantPast)
        var source = inputs([bookmark("Local")], aerials: [aerial()])
        source.history = { [entry] }
        let model = SavedLibraryModel(inputs: source)
        #expect(model.filter.sources.isEmpty, "a source chip starts lit")
        #expect(model.visibleItems.count == 3, "rows were hidden with no source lit")
        #expect(model.filter.activeCount == 0)
    }

    @Test("Lighting Steam lists only the Steam rows")
    func lightingSteamListsOnlySteamRows() {
        let entry = WPEHistoryEntry(origin: origin("123"), importedAt: .distantPast)
        var source = inputs([bookmark("Local")], aerials: [aerial()])
        source.history = { [entry] }
        let model = SavedLibraryModel(inputs: source)
        model.filter.sources = [.steam]
        #expect(model.visibleItems.map(\.id) == ["workshop:123"], "lighting Steam hid the Steam rows or kept others")
        #expect(model.filter.activeCount == 1)
    }

    @Test("Lit sources combine: the rows listed are exactly those from the sources lit")
    func litSourcesCombine() {
        let entry = WPEHistoryEntry(origin: origin("123"), importedAt: .distantPast)
        var source = inputs([bookmark("Local")], aerials: [aerial()])
        source.history = { [entry] }
        let model = SavedLibraryModel(inputs: source)
        model.filter.sources = [.steam, .local]
        #expect(!model.visibleItems.contains { $0.kind == .aerial })
        #expect(model.visibleItems.count == 2 && model.visibleItems.contains { $0.id == "workshop:123" })
        model.filter.sources = [.steam, .aerials]
        #expect(Set(model.visibleItems.map(\.id)) == ["workshop:123", "aerial:/sky.mov"])
        #expect(model.filter.activeCount == 1, "the sources count as one condition however many are lit")
    }

    @Test("Lighting only Aerials leaves only Aerials; a lit Steam counts only where it is shown")
    func onlyAerialsAmongDisplayedSources() {
        var filter = SavedLibraryModel.Filter()
        #expect(!filter.leavesOnlyAerials(in: FeatureCatalog(capabilities: .pro)), "nothing lit lists every source")
        filter.sources = [.steam, .aerials]
        #expect(filter.leavesOnlyAerials(in: FeatureCatalog(capabilities: .lite)),
                "the hidden Workshop source keeps the Aerials connection card from showing in Lite")
        #expect(!filter.leavesOnlyAerials(in: FeatureCatalog(capabilities: .pro)), "Workshop is lit where it is shown")
        filter.sources = [.aerials]
        #expect(filter.leavesOnlyAerials(in: FeatureCatalog(capabilities: .pro)))
    }

    @Test("Lighting storage kinds keeps only the installed Workshop rows stored those ways")
    func storageFilterKeepsOnlyMatchingWorkshopRows() {
        let managed = WPEHistoryEntry(origin: origin("1", location: .cache), importedAt: .distantPast)
        let linked = WPEHistoryEntry(origin: origin("2", location: .sourceFolder), importedAt: .distantPast)
        let unsupported = WPEHistoryEntry(origin: origin("3", location: .unsupported), importedAt: .distantPast)
        var source = inputs([bookmark("Local")], aerials: [aerial()])
        source.history = { [managed, linked, unsupported] }
        let model = SavedLibraryModel(inputs: source)
        #expect(model.filter.storage.isEmpty, "a storage chip starts lit")
        #expect(model.visibleItems.count == 5, "rows were hidden with no storage kind lit")
        #expect(model.filter.activeCount == 0)
        model.filter.storage = [.managed]
        #expect(model.visibleItems.map(\.id) == ["workshop:1"], "rows with no storage kind stayed under a lit storage filter")
        #expect(model.filter.activeCount == 1)
        model.filter.storage = Set(InstalledStorageKind.allCases)
        #expect(Set(model.visibleItems.map(\.id)) == ["workshop:1", "workshop:2"], "lit storage kinds did not combine")
    }

    @Test("A Workshop video row probes its current import, not a saved video from another copy of it")
    func workshopVideoProbesItsCurrentImport() async {
        let entry = WPEHistoryEntry(origin: origin("123", type: .video, location: .cache), importedAt: .distantPast)
        var saved = bookmark("Older copy")
        saved.wpeOrigin = origin("123", type: .video, location: .sourceFolder)
        let current = WallpaperContent.video(bookmarkData: Data("current".utf8))
        var probed: [WallpaperContent] = []
        var source = inputs([saved])
        source.history = { [entry] }
        source.workshopContent = { _ in current }
        source.probeMetadata = { probed.append($0.content); return nil }
        let model = SavedLibraryModel(inputs: source)
        let row = model.items.first { $0.id == "workshop:123" }
        if let row { await model.probeMetadata(for: row) }
        #expect(probed == [current], "the probe read a saved video of another copy under the same Workshop ID")
    }

    @Test("An old source's delayed tags cannot override its replacement")
    func lateTagReadCannotReplaceCurrentSource() async throws {
        let a = origin("123")
        let b = try #require(a.replacingSourceFolderBookmark(matching: Data(), with: Data("replacement".utf8)))
        let history = OSAllocatedUnfairLock(initialState: [WPEHistoryEntry(origin: a, importedAt: .distantPast)])
        var parked: CheckedContinuation<[String], Never>?
        var source = inputs()
        source.history = { history.withLock { $0 } }
        source.projectTags = { origin in
            if origin.sourceFolderBookmark == b.sourceFolderBookmark {
                return ["Nebula"]
            }
            return await withCheckedContinuation { parked = $0 }
        }
        let model = SavedLibraryModel(inputs: source)
        model.query = "nebula"
        let old = Task { await model.loadSearchTags() }
        defer {
            old.cancel()
            parked?.resume(returning: [])
            parked = nil
        }
        await settle { parked != nil }
        let release = try #require(parked)
        history.withLock { $0 = [WPEHistoryEntry(origin: b, importedAt: .distantPast)] }
        model.refresh()
        await model.loadSearchTags()
        #expect(model.visibleItems.map(\.id) == ["workshop:123"])
        release.resume(returning: ["Landscape"])
        parked = nil
        await old.value
        #expect(model.visibleItems.map(\.id) == ["workshop:123"])
        model.query = "landscape"
        #expect(model.visibleItems.isEmpty)
    }

    @Test("On disk the sweep keeps the Workshop cover of the current import and deletes the one an update left behind")
    func sweepDropsCoversOfOldImports() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("workshop-cover-sweep-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WallpaperCoverStore(directory: ConfigurationDirectory(root: root))
        let context = try #require(CGContext(
            data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let frame = try #require(context.makeImage())
        let before = Date(timeIntervalSince1970: 1_700_000_000)
        let after = Date(timeIntervalSince1970: 1_727_000_000)
        let stale = try #require(store.storeWorkshopCover(frame, workshopID: "42", importedAt: before))
        let current = try #require(store.storeWorkshopCover(frame, workshopID: "42", importedAt: after))
        try #require(stale != current, "control: re-importing did not change the cover's name")
        let entry = WPEHistoryEntry(origin: origin("42"), importedAt: after)
        var source = inputs()
        source.savedCoverFileNames = { WallpaperCoverStore.keptFileNames(bookmarks: [], schemes: [], workshopImports: [entry]) }
        source.removeOrphanCovers = { store.removeOrphans(keeping: $0) }
        SavedLibraryModel(inputs: source).prepareLibrary(alsoKeeping: [])
        let covers = root.appendingPathComponent("Covers", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: covers.appendingPathComponent(current).path), "the sweep deleted the current import's cover")
        #expect(!FileManager.default.fileExists(atPath: covers.appendingPathComponent(stale).path), "the cover of the replaced import outlived the sweep")
    }
    #endif

    @Test("The sweep keeps a cover only the undo history still points at")
    func prepareLibraryKeepsCoversUndoCanBringBack() {
        var swept: [Set<String>] = []
        var source = inputs([bookmark("Saved")])
        source.savedCoverFileNames = { ["bookmark.png"] }
        source.removeOrphanCovers = { swept.append($0) }
        let model = SavedLibraryModel(inputs: source)

        model.prepareLibrary(alsoKeeping: ["removed.png"])

        #expect(swept == [["bookmark.png", "removed.png"]])
    }

    @Test("Tracking the shared stores does not keep the model alive")
    func observationDoesNotRetainTheModel() {
        weak var leaked: SavedLibraryModel?
        do {
            let model = SavedLibraryModel(inputs: inputs([bookmark("Saved")]))
            model.observeStores()
            leaked = model
        }
        // The observation registrar of an app-wide singleton outlives every window, so a strong
        // capture here keeps the whole library — thumbnails included — alive after teardown.
        #expect(leaked == nil)
    }
}
