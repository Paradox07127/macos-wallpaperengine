import AppKit
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Observation
import os
import Testing

@Suite("WPEImportTracker")
@MainActor
struct WPEImportTrackerTests {
    @Test("Reimport commits the remembered scene preset and overrides to the restored session")
    func reimportRestoresSceneCustomization() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let bare = SceneDescriptor(workshopID: "memory-test", cacheRelativePath: "wpe-cache/memory-test",
                                   entryFile: "scene.pkg", capabilityTier: .imageOnly)
        let styled = bare.withPresetLayer(id: "last-preset", snapshot: ["fog": .bool(false)])
            .withPropertyOverrides(["speed": .number(0.3)])
        var prior = ScreenConfiguration(screenID: screen.id, wallpaper: .scene(styled))
        prior.displayFingerprint = screen.displayFingerprint
        let persistence = ImportCustomizationPersistence(configuration: prior)
        let store = WallpaperConfigurationStore(persistence: persistence)
        let origin = WPEOrigin(workshopID: "memory-test", title: "Memory test", originalType: .scene,
                               sourceFolderBookmark: Data(), cacheRelativePath: "wpe-cache/memory-test", previewFileName: nil)
        var restored: ScreenConfiguration?
        let coordinator = WPEImportCoordinator(
            tracker: WPEImportTracker(), configurationStore: store,
            saveConfiguration: { store.save($0) },
            restoreWallpaperSession: { _, config, _, commit in
                if commit() {
                    restored = config
                }
            },
            importOperation: { _ in .ready(.scene(bare), origin: origin) },
            recordImport: { _ in }, notifyImportCompleted: { _, _, _ in }
        )
        _ = await coordinator.importProject(at: FileManager.default.temporaryDirectory, for: screen)
        #expect(restored?.activeWallpaper == .scene(styled))
        #expect(store.get(for: screen.id)?.activeWallpaper == .scene(styled))
    }

    @Test("Delayed WPE import completion after termination has no side effects")
    func delayedImportCompletionAfterTerminationIsDropped() async {
        guard let screen = NSScreen.screens.first.map(Screen.init(nsScreen:)) else {
            Issue.record("No NSScreen available for WPE termination test")
            return
        }
        let tracker = WPEImportTracker()
        let delayedImport = DelayedWPEImportOperation()
        let historyWrites = ChangeCounter()
        let configurationWrites = ChangeCounter()
        let sessionRestores = ChangeCounter()
        let notifications = ChangeCounter()
        let lifecycleActive = OSAllocatedUnfairLock(initialState: true)
        let coordinator = WPEImportCoordinator(
            tracker: tracker,
            configurationStore: WallpaperConfigurationStore(),
            saveConfiguration: { _ in configurationWrites.increment() },
            restoreWallpaperSession: { _, _, _, beforeCommit in
                if beforeCommit() {
                    sessionRestores.increment()
                }
            },
            importOperation: { _ in await delayedImport.call() },
            recordImport: { _ in historyWrites.increment() },
            isLifecycleActive: { lifecycleActive.withLock { $0 } },
            notifyImportCompleted: { _, _, _ in notifications.increment() }
        )

        let importTask = Task {
            await coordinator.importProject(
                at: FileManager.default.temporaryDirectory,
                for: screen
            )
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !delayedImport.isWaiting, ContinuousClock.now < deadline {
            await Task.yield()
        }
        guard delayedImport.isWaiting else {
            Issue.record("Timed out waiting for delayed WPE import")
            importTask.cancel()
            return
        }

        lifecycleActive.withLock { $0 = false }
        tracker.invalidateForTermination()
        delayedImport.resume(with: .ready(
            .html(source: .inline("<p>x</p>"), config: .default),
            origin: WPEOrigin(
                workshopID: "termination-fixture",
                title: "Termination Fixture",
                originalType: .scene,
                sourceFolderBookmark: Data([0x01]),
                cacheRelativePath: nil,
                previewFileName: nil
            )
        ))
        let outcome = await importTask.value

        guard case .rejected = outcome else {
            Issue.record("Terminated import unexpectedly applied: \(outcome)")
            return
        }
        #expect(historyWrites.value == 0)
        #expect(configurationWrites.value == 0)
        #expect(sessionRestores.value == 0)
        #expect(notifications.value == 0)
        #expect(screen.runtimeSession == nil)
    }

    @Test("WPE import generation remains guarded through transaction commit", arguments: [false, true])
    func importGenerationGuardsTransactionCommit(superseded: Bool) async {
        guard let screen = NSScreen.screens.first.map(Screen.init(nsScreen:)) else {
            Issue.record("No NSScreen available for WPE commit-guard test")
            return
        }
        let tracker = WPEImportTracker()
        let commitCapture = WPECommitCapture()
        let commits = ChangeCounter()
        let configurationWrites = ChangeCounter()
        let notifications = ChangeCounter()
        let coordinator = WPEImportCoordinator(
            tracker: tracker,
            configurationStore: WallpaperConfigurationStore(),
            saveConfiguration: { _ in configurationWrites.increment() },
            restoreWallpaperSession: { _, _, _, beforeCommit in
                commitCapture.capture(beforeCommit)
            },
            importOperation: { _ in
                .ready(
                    .html(source: .inline("<p>x</p>"), config: .default),
                    origin: WPEOrigin(
                        workshopID: "commit-guard-fixture",
                        title: "Commit Guard Fixture",
                        originalType: .scene,
                        sourceFolderBookmark: Data([0x03]),
                        cacheRelativePath: nil,
                        previewFileName: nil
                    )
                )
            },
            notifyImportCompleted: { _, _, _ in notifications.increment() }
        )

        let outcome = await coordinator.importProject(
            at: FileManager.default.temporaryDirectory,
            for: screen,
            onCommit: { commits.increment() }
        )
        guard case .applied = outcome else {
            Issue.record("Expected an admitted import proposal, got \(outcome)")
            return
        }
        #expect(commitCapture.hasCommit)

        #expect(commits.value == 0, "Admitting a proposal must not invoke its successful-pick hook")
        if superseded {
            _ = tracker.bumpGeneration(for: screen.id)
        }

        #expect(commitCapture.commit() == !superseded)
        #expect(configurationWrites.value == (superseded ? 0 : 1))
        #expect(notifications.value == (superseded ? 0 : 1))
        #expect(commits.value == (superseded ? 0 : 1))
    }

    @Test("Import completion is not announced once the commit hook terminates the tracker")
    func commitHookTerminationSuppressesCompletion() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let tracker = WPEImportTracker()
        let notifications = ChangeCounter()
        let coordinator = WPEImportCoordinator(
            tracker: tracker,
            configurationStore: WallpaperConfigurationStore(),
            saveConfiguration: { _ in },
            restoreWallpaperSession: { _, _, _, commit in _ = commit() },
            importOperation: { _ in
                .ready(
                    .html(source: .inline("<p>x</p>"), config: .default),
                    origin: WPEOrigin(
                        workshopID: "commit-termination-fixture",
                        title: "Commit Termination Fixture",
                        originalType: .scene,
                        sourceFolderBookmark: Data([0x04]),
                        cacheRelativePath: nil,
                        previewFileName: nil
                    )
                )
            },
            notifyImportCompleted: { _, _, _ in notifications.increment() }
        )

        let outcome = await coordinator.importProject(
            at: FileManager.default.temporaryDirectory,
            for: screen,
            onCommit: { tracker.invalidateForTermination() }
        )

        guard case .applied = outcome else {
            Issue.record("Expected an applied import, got \(outcome)")
            return
        }
        #expect(tracker.isTerminated)
        #expect(notifications.value == 0)
    }

    @Test("Import-and-apply refuses a folder whose Workshop id the library holds from another folder", .timeLimit(.minutes(1)))
    func importAndApplyRefusesConflictingFolder() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wpe-apply-conflict-\(UUID())", isDirectory: true)
        let scratch = try TestScratch.defaultsSuite("WPEImportTrackerTests.applyConflict")
        let settings = SettingsManager(directory: ConfigurationDirectory(root: root.appendingPathComponent("settings")), defaults: scratch.defaults)
        defer { scratch.discard() }
        let libraryFolder = root.appendingPathComponent("library-copy", isDirectory: true)
        let droppedFolder = root.appendingPathComponent("dropped", isDirectory: true)
        for folder in [libraryFolder, droppedFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"workshopid":"777000777","title":"Manifest","type":"video","file":"video.mp4"}"#.utf8)
                .write(to: folder.appendingPathComponent("project.json"))
        }
        let origin = try WPEOrigin(
            workshopID: "777000777", title: "Library copy", originalType: .video,
            sourceFolderBookmark: #require(ResourceUtilities.createBookmark(for: libraryFolder)),
            cacheRelativePath: nil, previewFileName: nil
        )
        settings.recordWPEImport(WPEHistoryEntry(origin: origin, importedAt: Date(), lastUsedAt: nil))

        let imports = ChangeCounter()
        let historyWrites = ChangeCounter()
        let configurationWrites = ChangeCounter()
        let sessionRestores = ChangeCounter()
        let coordinator = WPEImportCoordinator(
            tracker: WPEImportTracker(),
            configurationStore: WallpaperConfigurationStore(persistence: ImportCustomizationPersistence(
                configuration: ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("<p>prior</p>"), config: .default))
            )),
            saveConfiguration: { _ in configurationWrites.increment() },
            restoreWallpaperSession: { _, _, _, commit in
                if commit() {
                    sessionRestores.increment()
                }
            },
            importOperation: { _ in
                imports.increment()
                return .ready(.html(source: .inline("<p>x</p>"), config: .default), origin: origin)
            },
            recordImport: { _ in historyWrites.increment() },
            notifyImportCompleted: { _, _, _ in },
            conflictingImport: { settings.conflictingWPEImport(workshopID: $0, sourceFolder: $1) }
        )

        let refused = await coordinator.importProject(at: droppedFolder, for: screen)
        guard case let .rejected(reason) = refused else {
            Issue.record("Expected the conflicting folder to be rejected, got \(refused)")
            await TestScratch.discard(root, flushing: settings)
            return
        }
        #expect(reason.contains("Library copy"))
        #expect(imports.value == 0)
        #expect(historyWrites.value == 0)
        #expect(configurationWrites.value == 0)
        #expect(sessionRestores.value == 0)

        // Control: re-importing the library entry's own folder is a refresh, not a conflict.
        let refreshed = await coordinator.importProject(at: libraryFolder, for: screen)
        #expect(refreshed == .applied(origin: origin))
        #expect(historyWrites.value == 1)
        #expect(sessionRestores.value == 1)
        await TestScratch.discard(root, flushing: settings)
    }
}

private final class ChangeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0
    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return _value
    }

    func increment() {
        lock.lock(); defer { lock.unlock() }
        _value += 1
    }
}

@MainActor
private final class WPECommitCapture {
    private var action: (@MainActor () -> Bool)?
    var hasCommit: Bool {
        action != nil
    }

    func capture(_ action: @MainActor @escaping () -> Bool) {
        self.action = action
    }

    func commit() -> Bool {
        action?() ?? false
    }
}

@MainActor
private final class DelayedWPEImportOperation {
    typealias Result = WallpaperEngineImportService.ImportResult

    private var continuation: CheckedContinuation<Result, Never>?
    var isWaiting: Bool {
        continuation != nil
    }

    func call() async -> Result {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resume(with result: Result) {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: result)
    }
}

@MainActor
private final class ImportCustomizationPersistence: ScreenConfigurationPersisting {
    var configuration: ScreenConfiguration?
    init(configuration: ScreenConfiguration) {
        self.configuration = configuration
    }

    func getConfiguration(for _: CGDirectDisplayID) -> ScreenConfiguration? {
        configuration
    }

    func saveConfiguration(_ value: ScreenConfiguration) {
        configuration = value
    }

    func cleanSettingsForScreen(_: CGDirectDisplayID) {
        configuration = nil
    }

    func loadConfigurations() -> [ScreenConfiguration] {
        configuration.map { [$0] } ?? []
    }

    func replaceAllConfigurations(_ values: [ScreenConfiguration]) {
        configuration = values.first
    }
}
