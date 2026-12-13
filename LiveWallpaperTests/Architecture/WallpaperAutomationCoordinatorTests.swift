import AppKit
import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import os
import Testing

@Suite("WallpaperAutomationCoordinator")
@MainActor
struct WallpaperAutomationCoordinatorTests {
    @Test("Universal queue navigation reaches the product restore path for every wallpaper type")
    func universalQueueRoutesAllTypes() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let entries = [
            WallpaperQueueEntry(title: "Video", content: .video(bookmarkData: Data([1]))),
            WallpaperQueueEntry(title: "Web", content: .html(source: .inline("hello"), config: .default)),
            WallpaperQueueEntry(title: "Scene", content: .scene(SceneDescriptor(workshopID: "42", cacheRelativePath: "wpe-cache/42", entryFile: "scene.json", capabilityTier: .imageOnly))),
        ]
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: entries[0].content, fitMode: .aspectFit)
        initial.wallpaperQueue = entries
        initial.playlistRotationMinutes = 1
        let persistence = AutomationTestConfigurationPersistence([initial])
        let store = WallpaperConfigurationStore(persistence: persistence)
        var restored: [WallpaperContent] = []
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) },
            restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, _, intended in
                guard intended() else { return .cancelled }
                restored.append(proposed.activeWallpaper)
                store.save(proposed)
                return .ready
            }, libraryEntryAvailable: { _ in true }
        )
        for forward in [true, true, true, false] {
            if forward {
                orchestrator.advancePlaylist(for: screen)
            } else {
                orchestrator.regressPlaylist(for: screen)
            }
            for _ in 0 ..< 50 {
                await Task.yield()
            }
        }
        #expect(restored == [entries[1].content, entries[2].content, entries[0].content, entries[2].content])
        #expect(store.get(for: screen.id)?.fitMode == .aspectFit)
        #expect(try WallpaperAutomationCoordinator.hasDemand(#require(store.get(for: screen.id))))
        orchestrator.replaceWallpaperQueue([entries[2], entries[0], entries[1]], for: screen)
        #expect(store.get(for: screen.id)?.playlistCursorIndex == 0)
        orchestrator.suspendForUserAbsence()
        orchestrator.advancePlaylist(for: screen)
        #expect(restored.count == 4)
    }

    @Test("Library shuffle follows live membership, skips missing sources and preserves the curated queue")
    func libraryShuffleUsesLiveMembership() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let first = WallpaperQueueEntry(id: "first", title: "First", content: .html(source: .inline("first"), config: .default))
        let second = WallpaperQueueEntry(id: "second", title: "Second", content: .html(source: .inline("second"), config: .default))
        let missing = WallpaperQueueEntry(id: "missing", title: "Missing", content: .video(bookmarkData: Data([99])))
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: first.content, fitMode: .aspectFit)
        initial.wallpaperMode = .libraryShuffle
        initial.wallpaperQueue = [first]
        initial.playlistRotationMinutes = 120
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([initial]))
        let entries = OSAllocatedUnfairLock<[WallpaperQueueEntry]>(initialState: [first, second, missing])
        let liveEntries: @MainActor () -> [LibraryShuffleCandidate] = { entries.withLock { $0 }.map(LibraryShuffleCandidate.init) }
        var restored: [WallpaperContent] = []
        var marks: [AutomaticSwitchMark.Source] = []
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) },
            restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, source, intended in
                guard intended() else { return .cancelled }
                restored.append(proposed.activeWallpaper)
                if let source {
                    marks.append(source)
                }
                store.save(proposed)
                return .ready
            },
            libraryEntries: liveEntries, libraryEntryAvailable: { $0.id != "missing" }
        )
        orchestrator.advanceLibraryShuffle(for: screen)
        for _ in 0 ..< 50 where restored.isEmpty {
            await Task.yield()
        }
        #expect(restored == [second.content])
        let third = WallpaperQueueEntry(id: "third", title: "Third", content: .html(source: .inline("third"), config: .default))
        entries.withLock { $0 = [second, third, missing] }
        orchestrator.advanceLibraryShuffle(for: screen)
        for _ in 0 ..< 50 where restored.count < 2 {
            await Task.yield()
        }
        #expect(restored == [second.content, third.content])
        #expect(marks == [.libraryShuffle, .libraryShuffle])
        let saved = try #require(store.get(for: screen.id))
        expectCuratedQueuePreserved(saved, first: first)
        entries.withLock { $0 = [third, missing] }
        orchestrator.advanceLibraryShuffle(for: screen)
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(restored.count == 2)
        entries.withLock { $0 = [first] }
        await expectSuspendedLibraryShuffleDoesNotRestore(orchestrator, screen: screen) { restored.count }
    }

    private func expectSuspendedLibraryShuffleDoesNotRestore(
        _ orchestrator: WallpaperAutomationOrchestrator, screen: Screen, restoredCount: () -> Int
    ) async {
        orchestrator.advanceLibraryShuffle(for: screen)
        orchestrator.suspendForUserAbsence()
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(restoredCount() == 2)
    }

    private func expectCuratedQueuePreserved(_ saved: ScreenConfiguration, first: WallpaperQueueEntry) {
        let expectedQueue: [WallpaperQueueEntry] = [first]
        #expect(saved.wallpaperQueue == expectedQueue)
        #expect(saved.playlistRotationMinutes == 120)
        #expect(saved.fitMode == .aspectFit)
    }

    @Test("A failed automation entry gets exactly one retry, is marked and is skipped on later rotations")
    func automationRetryAndSkip() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let entries = ["current", "bad", "good"].map {
            WallpaperQueueEntry(id: $0, title: $0, content: .html(source: .inline($0), config: .default))
        }
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: entries[0].content)
        initial.wallpaperQueue = entries
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([initial]))
        var attempts: [String] = []
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) }, restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, _, intended in
                guard intended() else { return .cancelled }
                let id = proposed.activeWallpaper.htmlSource == .inline("bad") ? "bad" : "good"
                attempts.append(id)
                if id == "bad" {
                    return .failed
                }
                store.save(proposed)
                return .ready
            }, libraryEntryAvailable: { _ in true }
        )
        orchestrator.advancePlaylist(for: screen)
        for _ in 0 ..< 100 where attempts.count < 3 {
            await Task.yield()
        }
        #expect(attempts == ["bad", "bad", "good"])
        let marked = try #require(store.get(for: screen.id))
        #expect(marked.automationFailures["bad"]?.entry == entries[1])
        #expect(marked.playlistCursorIndex == 2)
        var reset = marked
        reset.activeWallpaper = entries[0].content
        reset.playlistCursorIndex = 0
        store.save(reset)
        orchestrator.advancePlaylist(for: screen)
        for _ in 0 ..< 100 where attempts.count < 4 {
            await Task.yield()
        }
        #expect(attempts == ["bad", "bad", "good", "good"])
        reset.automationFailures = [:]
        store.save(reset)
        orchestrator.advancePlaylist(for: screen)
        for _ in 0 ..< 100 where attempts.count < 7 {
            await Task.yield()
        }
        #expect(attempts.suffix(3) == ["bad", "bad", "good"])
        orchestrator.stopMonitoring()
    }

    @Test("A missing source on an offline volume is skipped this round without being recorded", arguments: [true, false])
    func automationSkipsOfflineVolumeWithoutRecording(volumeUnavailable: Bool) async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let badBookmark = Data("bad".utf8)
        let entries = [
            WallpaperQueueEntry(id: "current", title: "current", content: .html(source: .inline("current"), config: .default)),
            WallpaperQueueEntry(id: "bad", title: "bad", content: .video(bookmarkData: badBookmark)),
            WallpaperQueueEntry(id: "good", title: "good", content: .html(source: .inline("good"), config: .default)),
        ]
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: entries[0].content)
        initial.wallpaperQueue = entries
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([initial]))
        var checkedBookmarks: [Data] = []
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) }, restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, _, intended in
                guard intended() else { return .cancelled }
                store.save(proposed)
                return .ready
            },
            libraryEntryAvailable: { $0.id != "bad" },
            bookmarkVolumeUnavailable: { data in
                checkedBookmarks.append(data)
                return volumeUnavailable
            }
        )
        orchestrator.advancePlaylist(for: screen)
        for _ in 0 ..< 200 where store.get(for: screen.id)?.activeWallpaper != entries[2].content {
            await Task.yield()
        }
        let result = try #require(store.get(for: screen.id))
        #expect(result.activeWallpaper == entries[2].content)
        #expect(checkedBookmarks == [badBookmark])
        #expect(result.automationFailures["bad"]?.reason == (volumeUnavailable ? nil : .sourceMissing))
        orchestrator.stopMonitoring()
    }

    @Test("A successful retry is not marked, and cancelling a pending load never marks or retries it")
    func automationRetrySuccessAndCancellation() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let entry = WallpaperQueueEntry(id: "next", title: "Next", content: .html(source: .inline("next"), config: .default))
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("current"), config: .default))
        initial.wallpaperMode = .libraryShuffle
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([initial]))
        var attempts = 0
        var pending: CheckedContinuation<WallpaperPreparationResult, Never>?
        let hold = OSAllocatedUnfairLock(initialState: false)
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) }, restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true },
            prepareAutomation: { _, proposed, _, intended in
                attempts += 1
                if hold.withLock({ $0 }) {
                    return await withCheckedContinuation { pending = $0 }
                }
                if attempts == 1 {
                    return .failed
                }
                guard intended() else { return .cancelled }
                store.save(proposed)
                return .ready
            }, libraryEntries: { [LibraryShuffleCandidate(entry)] }, libraryEntryAvailable: { _ in true }
        )
        orchestrator.advanceLibraryShuffle(for: screen)
        for _ in 0 ..< 100 where attempts < 2 {
            await Task.yield()
        }
        #expect(attempts == 2)
        #expect(store.get(for: screen.id)?.automationFailures.isEmpty == true)
        store.save(initial)
        hold.withLock { $0 = true }
        orchestrator.advanceLibraryShuffle(for: screen)
        for _ in 0 ..< 100 where pending == nil {
            await Task.yield()
        }
        #expect(pending != nil)
        orchestrator.suspendForUserAbsence()
        pending?.resume(returning: .cancelled)
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(attempts == 3)
        #expect(store.get(for: screen.id)?.automationFailures.isEmpty == true)
        #expect(store.get(for: screen.id)?.activeWallpaper == initial.activeWallpaper)
    }

    @Test("Monitoring stays dormant when no screen has automation demand")
    func noDemandDoesNotCreatePeriodicTask() {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }

        let screen = Screen(nsScreen: nsScreen)
        let coordinator = WallpaperAutomationCoordinator()

        coordinator.start(
            screenProvider: { [screen] },
            configurationProvider: { _ in nil },
            scheduleHandler: { _ in },
            playlistHandler: { _ in }
        )

        #expect(!coordinator.hasActiveTaskForTesting)
    }

    private static let dayPage = WallpaperQueueEntry(title: "Day", content: .html(source: .inline("day"), config: .default))
    private static let eveningPage = WallpaperQueueEntry(title: "Evening", content: .html(source: .inline("evening"), config: .default))
    private static let fallbackVideo = WallpaperQueueEntry(title: "Fallback", content: .video(bookmarkData: Data([9])))

    private static func plannedConfiguration(for screen: Screen) -> ScreenConfiguration {
        var config = ScreenConfiguration(screenID: screen.id, wallpaper: fallbackVideo.content)
        config.wallpaperMode = .schedule
        config.scheduleFallback = fallbackVideo
        config.scheduleSlots = [
            ScheduleSlot(startHour: 12, endHour: 18, label: "Day", wallpaper: dayPage),
            ScheduleSlot(startHour: 18, endHour: 22, label: "Evening", wallpaper: eveningPage),
        ]
        return config
    }

    private static func scheduleOrchestrator(
        store: WallpaperConfigurationStore,
        screen: Screen,
        clock: @escaping @MainActor () -> Date,
        bump: @escaping @MainActor (CGDirectDisplayID) -> Int = { _ in 0 },
        note: @escaping @MainActor (Screen, AutomaticSwitchMark.Source) -> Void = { _, _ in },
        restore: @escaping @MainActor (Screen, ScreenConfiguration) -> Void
    ) -> WallpaperAutomationOrchestrator {
        WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
            saveConfiguration: { store.save($0) }, restoreProposedConfiguration: restore,
            bumpTransition: bump, isCurrentTransition: { _, _ in true }, now: clock,
            prepareAutomation: { screen, proposed, source, intended in
                guard intended() else { return .cancelled }
                if let source {
                    note(screen, source)
                }
                restore(screen, proposed)
                return .ready
            }, libraryEntryAvailable: { _ in true }
        )
    }

    /// Automatic switches run on the orchestrator's selection task.
    private static func settle() async {
        for _ in 0 ..< 50 {
            await Task.yield()
        }
    }

    private static func pickByHand(on screen: Screen, in store: WallpaperConfigurationStore) throws {
        var picked = try #require(store.get(for: screen.id))
        picked.activeWallpaper = .html(source: .inline("picked"), config: .default)
        store.save(picked)
    }

    @Test("A hand-picked wallpaper holds until the next slot starts, and a failed apply is not retried within its slot")
    func manualPickHoldsUntilNextSlot() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([Self.plannedConfiguration(for: screen)]))
        var clock = automationTime(12, 0, 30)
        var restored: [WallpaperContent] = []
        let orchestrator = Self.scheduleOrchestrator(store: store, screen: screen, clock: { clock }, restore: { _, config in
            restored.append(config.activeWallpaper)
            store.save(config)
        })

        orchestrator.checkAndApplySchedule(for: screen)
        await Self.settle()
        #expect(restored == [Self.dayPage.content])
        try Self.pickByHand(on: screen, in: store)
        clock = automationTime(13, 5)
        orchestrator.checkAndApplySchedule(for: screen)
        await Self.settle()
        #expect(restored.count == 1)
        #expect(try SchedulePolicy.pausedUntil(for: #require(store.get(for: screen.id)), now: clock, calendar: .current) == automationTime(18))

        clock = automationTime(18, 0, 30)
        orchestrator.checkAndApplySchedule(for: screen)
        await Self.settle()
        #expect(restored.last == Self.eveningPage.content)
        #expect(try SchedulePolicy.pausedUntil(for: #require(store.get(for: screen.id)), now: clock, calendar: .current) == nil)

        let failing = Self.scheduleOrchestrator(store: store, screen: screen, clock: { clock }, restore: { _, config in
            restored.append(config.activeWallpaper)
        })
        clock = automationTime(22, 0, 30)
        failing.checkAndApplySchedule(for: screen)
        await Self.settle()
        clock = automationTime(22, 1, 30)
        failing.checkAndApplySchedule(for: screen)
        await Self.settle()
        #expect(restored.count == 3)
    }

    @Test("A hold survives a relaunch, and a check while the user is away leaves the slot unsettled")
    func pauseSurvivesRelaunchAndAbsence() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([Self.plannedConfiguration(for: screen)]))
        var clock = automationTime(12, 0, 30)
        let first = Self.scheduleOrchestrator(store: store, screen: screen, clock: { clock }, restore: { _, config in store.save(config) })
        first.checkAndApplySchedule(for: screen)
        await Self.settle()
        try Self.pickByHand(on: screen, in: store)

        clock = automationTime(14)
        var restored: [WallpaperContent] = []
        let relaunched = Self.scheduleOrchestrator(store: store, screen: screen, clock: { clock }, restore: { _, config in
            restored.append(config.activeWallpaper)
            store.save(config)
        })
        relaunched.startMonitoring()
        await Self.settle()
        #expect(restored.isEmpty)

        relaunched.suspendForUserAbsence()
        clock = automationTime(18, 0, 30)
        let settled = store.get(for: screen.id)?.scheduleSettledUntil
        relaunched.checkAndApplySchedule(for: screen)
        #expect(store.get(for: screen.id)?.scheduleSettledUntil == settled)
        relaunched.resumeAfterUserAbsence()
        await Self.settle()
        relaunched.stopMonitoring()
        #expect(restored == [Self.eveningPage.content])
    }

    @Test("A hand-picked page holds through an old video-only slot", .timeLimit(.minutes(1)))
    func legacyVideoSlotKeepsManualWeb() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("schedule-legacy-\(UUID().uuidString).mp4")
        try Data([0x00, 0x01]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        var config = ScreenConfiguration(screenID: screen.id, videoBookmarkData: Data([0x01]))
        config.wallpaperMode = .schedule
        config.scheduleSlots = [ScheduleSlot(startHour: 6, endHour: 12, videoBookmarkData: bookmark, label: "Morning")]
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([config]))
        var clock = automationTime(6, 0, 30)
        var transitions = 0
        var commits = 0
        let orchestrator = Self.scheduleOrchestrator(
            store: store, screen: screen, clock: { clock },
            bump: { _ in
                transitions += 1
                return transitions
            },
            restore: { _, proposed in
                store.save(proposed)
                commits += 1
            }
        )

        orchestrator.checkAndApplySchedule(for: screen)
        for _ in 0 ..< 50 where commits == 0 {
            await Task.yield()
        }
        #expect(commits == 1)
        try Self.pickByHand(on: screen, in: store)
        clock = automationTime(8)
        orchestrator.checkAndApplySchedule(for: screen)
        await Self.settle()
        #expect(transitions == 1)
    }

    @Test("Both save paths claim an unsettled slot for a hand-picked wallpaper")
    func bothSaveFunnelsClaimUnsettledSlot() throws {
        let screen = Screen(nsScreen: AutomationTestNSScreen(displayID: 0xA170_0001))
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        defer { manager.clearWallpaperForScreen(screen) }
        let planned = WallpaperQueueEntry(title: "Planned", content: .html(source: .inline("planned"), config: .default))
        var unsettled = ScreenConfiguration(screenID: screen.id, wallpaper: planned.content)
        unsettled.wallpaperMode = .schedule
        unsettled.scheduleSlots = [ScheduleSlot(startHour: 0, endHour: 24, label: "All day", wallpaper: planned)]
        unsettled.scheduleSettledUntil = Date(timeIntervalSinceNow: -3600)
        var picked = unsettled

        picked.activeWallpaper = .html(source: .inline("picked"), config: .default)
        manager.configurationStore.save(unsettled)
        manager.saveConfiguration(picked)
        let viaManager = try #require(manager.configurationStore.get(for: screen.id)?.scheduleSettledUntil)

        picked.activeWallpaper = .video(bookmarkData: Data([7]))
        manager.configurationStore.save(unsettled)
        manager.playbackCoordinator.save(picked)
        let viaPlayback = try #require(manager.configurationStore.get(for: screen.id)?.scheduleSettledUntil)

        for settled in [viaManager, viaPlayback] {
            #expect(settled > Date() && settled <= Date(timeIntervalSinceNow: 86400))
        }
    }

    @Test("A preview overtaken by an automatic switch is not put back on Cancel")
    func cancelAfterAutomaticSwitchKeepsTheSwitch() {
        let screen = Screen(nsScreen: AutomationTestNSScreen(displayID: 0xA170_0003))
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        manager.wallpapersGloballyEnabled = false
        defer { manager.clearWallpaperForScreen(screen) }
        manager.configurationStore.save(ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([7]))))
        let trial = WallpaperQueueEntry(title: "Q", content: .html(source: .inline("Q"), config: .default))
        var shownBeforeTrial: ScreenConfiguration?
        var preview: (entryID: WallpaperQueueEntry.ID, switchSerial: Int?)? = (trial.id, manager.automaticSwitchMark(for: screen.displayFingerprint)?.serial)
        WallpaperAutomationSheet.startTrial(trial, shownBeforeTrial: &shownBeforeTrial, manager: manager, screen: screen)

        let switched = ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([8])))
        manager.configurationStore.save(switched)
        manager.noteAutomaticSwitch(on: screen, source: .schedule)
        WallpaperAutomationSheet.endTrialIfSwitched(
            &preview, shownBeforeTrial: &shownBeforeTrial, currentSerial: manager.automaticSwitchMark(for: screen.displayFingerprint)?.serial
        )
        WallpaperAutomationSheet.cancelTrial(restoring: shownBeforeTrial, manager: manager, screen: screen)

        #expect(preview == nil)
        #expect(manager.getConfiguration(for: screen)?.activeWallpaper == switched.activeWallpaper, "Cancel put back what was showing before the automatic switch")
    }

    @Test("Removing the playing row plays the row that takes its place; removing another row leaves the display alone")
    func removingPlayingRowPlaysItsSuccessor() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let rows = ["A", "B", "C"].map { WallpaperQueueEntry(id: $0, title: $0, content: .html(source: .inline($0), config: .default)) }
        func run(saving queue: [WallpaperQueueEntry]) async -> (restored: [WallpaperContent], cursor: Int?) {
            var config = ScreenConfiguration(screenID: screen.id, wallpaper: rows[0].content)
            config.wallpaperQueue = rows
            config.playlistCursorIndex = 0
            let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([config]))
            var restored: [WallpaperContent] = []
            let orchestrator = Self.scheduleOrchestrator(store: store, screen: screen, clock: { automationTime(12) }, restore: { _, proposed in
                restored.append(proposed.activeWallpaper)
                store.save(proposed)
            })
            orchestrator.updateAutomation(queue: queue, slots: [], mode: .playlist, rotationMinutes: nil, shuffle: false, for: screen)
            await Self.settle()
            return (restored, store.get(for: screen.id)?.playlistCursorIndex)
        }

        let removedPlaying = await run(saving: [rows[1], rows[2]])
        #expect(removedPlaying.restored == [rows[1].content], "the removed row kept playing")
        #expect(removedPlaying.cursor == 0)
        let removedOther = await run(saving: [rows[0], rows[2]])
        #expect(removedOther.restored.isEmpty, "removing a row that was not playing changed the display")
        #expect(removedOther.cursor == 0)
    }

    @Test("Adding records to an empty playlist plays the first one")
    func fillingAnEmptyPlaylistPlaysItsFirstRecord() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let rows = ["A", "B"].map { WallpaperQueueEntry(id: $0, title: $0, content: .html(source: .inline($0), config: .default)) }
        var config = ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("P"), config: .default))
        config.wallpaperMode = .playlist
        config.wallpaperQueue = []
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([config]))
        var restored: [WallpaperContent] = []
        let orchestrator = Self.scheduleOrchestrator(store: store, screen: screen, clock: { automationTime(12) }, restore: { _, proposed in
            restored.append(proposed.activeWallpaper)
            store.save(proposed)
        })

        orchestrator.updateAutomation(queue: rows, slots: [], mode: .playlist, rotationMinutes: nil, shuffle: false, for: screen)
        await Self.settle()

        #expect(restored == [rows[0].content], "the display kept its old wallpaper after the empty playlist was filled")
        #expect(store.get(for: screen.id)?.playlistCursorIndex == 0)
    }

    @Test("Saving a schedule whose current slot is unchanged keeps a hand-picked wallpaper")
    func unchangedSlotSaveKeepsTheHandPick() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([Self.plannedConfiguration(for: screen)]))
        var restored: [WallpaperContent] = []
        let orchestrator = Self.scheduleOrchestrator(store: store, screen: screen, clock: { automationTime(13) }, restore: { _, config in
            restored.append(config.activeWallpaper)
            store.save(config)
        })
        orchestrator.checkAndApplySchedule(for: screen)
        await Self.settle()
        try #require(restored == [Self.dayPage.content])
        try Self.pickByHand(on: screen, in: store)

        var slots = try #require(store.get(for: screen.id)?.scheduleSlots)
        slots[1].endMinute = 23 * 60
        orchestrator.updateAutomation(
            queue: [], slots: slots, fallback: Self.fallbackVideo, mode: .schedule, rotationMinutes: nil, shuffle: false, for: screen
        )
        await Self.settle()

        #expect(restored.count == 1, "saving another slot's hours put the planned wallpaper back over the hand pick")
    }

    @Test("Without a picked fallback, an old video-only plan still falls back to its primary video")
    func legacyPlanFallsBackToPrimaryVideo() throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let primary = Data([0x01])
        let slotVideo = Data([0x02])
        var config = ScreenConfiguration(screenID: screen.id, videoBookmarkData: primary)
        config.wallpaperMode = .schedule
        config.scheduleSlots = [ScheduleSlot(startHour: 6, endHour: 12, videoBookmarkData: slotVideo, label: "Morning")]
        config.activeWallpaper = .video(bookmarkData: slotVideo)
        let slots = try #require(config.scheduleSlots)
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([config]))
        let orchestrator = Self.scheduleOrchestrator(store: store, screen: screen, clock: { automationTime(10) }, restore: { _, proposed in
            store.save(proposed)
        })

        orchestrator.updateAutomation(queue: [], slots: slots, mode: .schedule, rotationMinutes: nil, shuffle: false, for: screen)

        #expect(store.get(for: screen.id)?.scheduleFallback?.content == .video(bookmarkData: primary))
    }

    private static let morningAndAfternoon = [
        ScheduleSlot(startHour: 6, endHour: 12, label: "Morning"), ScheduleSlot(startHour: 12, endHour: 18, label: "Afternoon"),
    ]

    @Test("A drag onto another slot's hours is dropped; a drag into free hours moves the slot")
    func retimingRejectsOverlaps() throws {
        let slots = Self.morningAndAfternoon
        #expect(WallpaperAutomationSheet.retimed(slots, id: slots[1].id, start: 600, end: 960) == nil, "an overlapping drag was kept")
        let moved = try #require(WallpaperAutomationSheet.retimed(slots, id: slots[1].id, start: 780, end: 1140))
        #expect(moved.map { [$0.startMinute, $0.endMinute] } == [[360, 720], [780, 1140]])
    }

    @Test("A slot starting on the half hour stays off until its start minute, then takes the display")
    func halfHourSlotSwitchesAtItsMinute() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        var config = ScreenConfiguration(screenID: screen.id, wallpaper: Self.fallbackVideo.content)
        config.wallpaperMode = .schedule
        config.scheduleFallback = Self.fallbackVideo
        config.scheduleSlots = [ScheduleSlot(startMinute: 450, endMinute: 720, label: "Day", wallpaper: Self.dayPage)]
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([config]))
        var clock = automationTime(7, 29)
        var restored: [WallpaperContent] = []
        let orchestrator = Self.scheduleOrchestrator(store: store, screen: screen, clock: { clock }, restore: { _, proposed in
            restored.append(proposed.activeWallpaper)
            store.save(proposed)
        })

        orchestrator.checkAndApplySchedule(for: screen, force: true)
        await Self.settle()
        #expect(restored.isEmpty, "the slot took the display a minute before it starts")
        clock = automationTime(7, 30)
        orchestrator.checkAndApplySchedule(for: screen, force: true)
        await Self.settle()
        #expect(restored == [Self.dayPage.content])
    }
}

@Suite("Wallpaper automation absence")
@MainActor
struct WallpaperAutomationAbsenceTests {
    @Test("User absence cancels suspended validation before preparation or commit")
    func absenceCancelsSuspendedValidation() async throws {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for automation absence test")
            return
        }

        let screen = Screen(nsScreen: nsScreen)
        let targetURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("automation-absence-\(UUID().uuidString).mp4")
        try Data([0x00, 0x01]).write(to: targetURL)
        defer { try? FileManager.default.removeItem(at: targetURL) }
        let targetBookmark = try targetURL.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        var configuration = ScreenConfiguration(
            screenID: screen.id,
            videoBookmarkData: Data([0x01])
        )
        configuration.wallpaperMode = .playlist
        configuration.playlistBookmarks = [targetBookmark]
        configuration.playlistRotationMinutes = 1
        let persistence = AutomationTestConfigurationPersistence([configuration])
        let store = WallpaperConfigurationStore(persistence: persistence)
        _ = store.loadAll()
        let loader = FakePlayableVideoLoader(suspendsValidation: true)

        var transitionGeneration = 0
        var preparationCount = 0
        var commitCount = 0
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store,
            automationCoordinator: WallpaperAutomationCoordinator(),
            screensProvider: { [screen] },
            saveConfiguration: { _ in },
            restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in
                transitionGeneration += 1
                return transitionGeneration
            },
            isCurrentTransition: { generation, _ in
                generation == transitionGeneration
            },
            prepareAutomation: { _, _, _, intended in
                preparationCount += 1
                guard intended() else { return .cancelled }
                commitCount += 1
                return .ready
            },
            libraryEntryAvailable: { _ in
                do {
                    try await loader.validatePlayableVideo(at: targetURL)
                    return true
                } catch {
                    return false
                }
            }
        )

        orchestrator.advancePlaylist(for: screen)
        for _ in 0 ..< 50 where await loader.pendingValidationCount == 0 {
            await Task.yield()
        }
        #expect(await loader.pendingValidationCount == 1)

        orchestrator.suspendForUserAbsence()
        await loader.resumeAllValidations()
        for _ in 0 ..< 20 {
            await Task.yield()
        }

        #expect(await loader.completedValidationCount == 0)
        #expect(preparationCount == 0)
        #expect(commitCount == 0)
        #expect(transitionGeneration == 2)
    }

    @Test("Rotation countdown freezes while the user is away and resumes from the remaining time", .timeLimit(.minutes(1)))
    func absenceFreezesRotationCountdown() async throws {
        let rotations = try await Self.rotationsAfterRestart(absent: true)
        #expect(rotations == [0, 1, 1], "absence time counted toward the countdown, or the elapsed time before absence was lost")
    }

    /// 30-minute playlist ticked at 0 and 18 min, then stopped and restarted 300 min later.
    /// Returns cumulative rotations at restart+9, restart+13 and restart+31 min.
    private static func rotationsAfterRestart(absent: Bool) async throws -> [Int] {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let entries = [
            WallpaperQueueEntry(title: "A", content: .video(bookmarkData: Data([1]))),
            WallpaperQueueEntry(title: "B", content: .video(bookmarkData: Data([2]))),
        ]
        var initial = ScreenConfiguration(screenID: screen.id, wallpaper: entries[0].content)
        initial.wallpaperQueue = entries
        initial.playlistRotationMinutes = 30
        let store = WallpaperConfigurationStore(persistence: AutomationTestConfigurationPersistence([initial]))
        _ = store.loadAll()
        let streams = [AsyncStream<Date>.makeStream(), AsyncStream<Date>.makeStream()]
        var tasksStarted = 0
        let coordinator = WallpaperAutomationCoordinator(tickStreamFactory: {
            defer { tasksStarted += 1 }
            return streams[tasksStarted].stream
        })
        let t0 = Date(timeIntervalSince1970: 1000)
        var clock = t0
        var rotations = 0
        let orchestrator = WallpaperAutomationOrchestrator(
            configurationStore: store, automationCoordinator: coordinator, screensProvider: { [screen] },
            saveConfiguration: { store.save($0) }, restoreProposedConfiguration: { _, _ in },
            bumpTransition: { _ in 0 }, isCurrentTransition: { _, _ in true }, now: { clock },
            prepareAutomation: { _, proposed, _, intended in
                guard intended() else { return .cancelled }
                rotations += 1
                store.save(proposed)
                return .ready
            }, libraryEntryAvailable: { _ in true }
        )
        func tick(_ stream: Int, atMinute minute: Double) async {
            clock = t0.addingTimeInterval(minute * 60)
            streams[stream].continuation.yield(clock)
            while coordinator.currentTime != clock {
                await Task.yield()
            }
            for _ in 0 ..< 50 {
                await Task.yield()
            }
        }

        orchestrator.startMonitoring()
        defer { orchestrator.stopMonitoring() }
        await tick(0, atMinute: 0)
        await tick(0, atMinute: 18)
        #expect(rotations == 0)
        if absent {
            orchestrator.suspendForUserAbsence()
            // Wake refreshes screens before the absence ends.
            orchestrator.refreshMonitoringIfActive()
            orchestrator.resumeAfterUserAbsence()
        } else {
            orchestrator.stopMonitoring()
            orchestrator.startMonitoring()
        }
        var counts: [Int] = []
        await tick(1, atMinute: 318)
        for minute in [327.0, 331, 349] {
            await tick(1, atMinute: minute)
            counts.append(rotations)
        }
        return counts
    }
}

private func automationTime(day: Int = 15, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
    Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute, second: second))!
}

private final class AutomationTestNSScreen: NSScreen {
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
        "Automation test"
    }
}

@MainActor
private final class AutomationTestConfigurationPersistence: ScreenConfigurationPersisting {
    private var configurations: [ScreenConfiguration]

    init(_ configurations: [ScreenConfiguration]) {
        self.configurations = configurations
    }

    func getConfiguration(for screenID: CGDirectDisplayID) -> ScreenConfiguration? {
        configurations.first { $0.screenID == screenID }
    }

    func saveConfiguration(_ configuration: ScreenConfiguration) {
        configurations.removeAll { $0.screenID == configuration.screenID }
        configurations.append(configuration)
    }

    func cleanSettingsForScreen(_ screenID: CGDirectDisplayID) {
        configurations.removeAll { $0.screenID == screenID }
    }

    func loadConfigurations() -> [ScreenConfiguration] {
        configurations
    }

    func replaceAllConfigurations(_ configurations: [ScreenConfiguration]) {
        self.configurations = configurations
    }
}
