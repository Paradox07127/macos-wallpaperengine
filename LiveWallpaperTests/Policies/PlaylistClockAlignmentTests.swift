import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import os
import Testing

@Suite("Playlist clock alignment")
@MainActor
struct PlaylistClockAlignmentTests {
    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static let utc = calendar(TimeZone(identifier: "UTC")!)
    private static let losAngeles = calendar(TimeZone(identifier: "America/Los_Angeles")!)

    private static func instant(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    private static func next(after iso: String, minutes: Int, _ calendar: Calendar = utc) throws -> Date {
        try PlaylistPolicy.nextAlignedRotation(after: instant(iso), rotationMinutes: minutes, calendar: calendar)
    }

    // MARK: - Aligned moments

    @Test("A 15-minute interval lands on the quarter hours")
    func quarterHours() throws {
        #expect(try Self.next(after: "2026-12-03T10:07:30Z", minutes: 15) == Self.instant("2026-12-03T10:15:00Z"))
        #expect(try Self.next(after: "2026-12-03T10:15:00Z", minutes: 15) == Self.instant("2026-12-03T10:30:00Z"))
        #expect(try Self.next(after: "2026-12-03T23:50:00Z", minutes: 15) == Self.instant("2026-12-04T00:00:00Z"))
    }

    @Test("A one-hour interval lands on the hour")
    func wholeHours() throws {
        #expect(try Self.next(after: "2026-12-03T10:07:00Z", minutes: 60) == Self.instant("2026-12-03T11:00:00Z"))
        #expect(try Self.next(after: "2026-12-03T10:59:59Z", minutes: 60) == Self.instant("2026-12-03T11:00:00Z"))
    }

    @Test("An interval that does not divide the hour counts from local midnight and restarts there")
    func sevenMinutesFromMidnight() throws {
        // 10:00 is minute 600; the next multiple of 7 is 602.
        #expect(try Self.next(after: "2026-12-03T10:00:00Z", minutes: 7) == Self.instant("2026-12-03T10:02:00Z"))
        #expect(try Self.next(after: "2026-12-03T00:00:00Z", minutes: 7) == Self.instant("2026-12-03T00:07:00Z"))
        // Minute 1442 would cross midnight, which is itself aligned.
        #expect(try Self.next(after: "2026-12-03T23:58:00Z", minutes: 7) == Self.instant("2026-12-04T00:00:00Z"))
    }

    @Test("Aligned moments follow local wall time in another zone")
    func localWallTime() throws {
        let kathmandu = try Self.calendar(#require(TimeZone(identifier: "Asia/Kathmandu")))
        // 10:07 UTC is 15:52 in Kathmandu (+5:45); the next local hour is 16:00 = 10:15 UTC.
        #expect(try Self.next(after: "2026-12-03T10:07:00Z", minutes: 60, kathmandu) == Self.instant("2026-12-03T10:15:00Z"))
    }

    @Test("On the spring-forward day the skipped hour is passed over")
    func springForward() throws {
        // 01:50 PST; 02:00 does not exist and the clock reads 03:00 PDT at 10:00 UTC.
        #expect(try Self.next(after: "2026-03-08T09:50:00Z", minutes: 15, Self.losAngeles) == Self.instant("2026-03-08T10:00:00Z"))
        #expect(try Self.next(after: "2026-03-08T09:50:00Z", minutes: 60, Self.losAngeles) == Self.instant("2026-03-08T10:00:00Z"))
    }

    @Test("On the fall-back day the repeated hour keeps the rhythm")
    func fallBack() throws {
        // 01:50 PDT; ten minutes later the clock reads 01:00 PST.
        #expect(try Self.next(after: "2026-11-01T08:50:00Z", minutes: 15, Self.losAngeles) == Self.instant("2026-11-01T09:00:00Z"))
        // 01:20 PST, inside the repeated hour.
        #expect(try Self.next(after: "2026-11-01T09:20:00Z", minutes: 15, Self.losAngeles) == Self.instant("2026-11-01T09:30:00Z"))
        #expect(try Self.next(after: "2026-11-01T09:00:00Z", minutes: 60, Self.losAngeles) == Self.instant("2026-11-01T10:00:00Z"))
    }

    // MARK: - Rotation timeline

    @Test("A manual pick waits one interval, then takes the next aligned moment", .timeLimit(.minutes(1)))
    func manualPickWaitsForAlignedMomentAfterOneInterval() async throws {
        let harness = try #require(Harness(minutes: 15))
        defer { harness.coordinator.stop() }
        harness.start()
        await harness.tick("2026-12-03T10:00:00Z")
        try harness.coordinator.resetRotationClock(for: harness.screen.id, at: Self.instant("2026-12-03T10:10:00Z"))
        await harness.tick("2026-12-03T10:16:00Z")
        await harness.tick("2026-12-03T10:29:00Z")
        #expect(harness.rotations == 0)
        await harness.tick("2026-12-03T10:30:05Z")
        #expect(harness.rotations == 1)
        await harness.tick("2026-12-03T10:45:05Z")
        #expect(harness.rotations == 2)
    }

    @Test("Back from the lock screen a passed moment fires once, then the rhythm resumes", .timeLimit(.minutes(1)))
    func lockScreenCatchesUpOnce() async throws {
        let harness = try #require(Harness(minutes: 15))
        defer { harness.coordinator.stop() }
        harness.start()
        await harness.tick("2026-12-03T10:00:00Z")
        await harness.tick("2026-12-03T10:05:00Z")
        try harness.coordinator.suspendForUserAbsence(at: Self.instant("2026-12-03T10:06:00Z"))
        harness.start()
        // The tick seam starts each task with its first tick; production seeds the clock at start instead.
        await harness.tick("2026-12-03T10:40:00Z")
        await harness.tick("2026-12-03T10:41:00Z")
        await harness.tick("2026-12-03T10:44:00Z")
        #expect(harness.rotations == 1)
        await harness.tick("2026-12-03T10:45:10Z")
        #expect(harness.rotations == 2)
    }

    @Test("Waking after several missed moments switches once, then on the next aligned moment", .timeLimit(.minutes(1)))
    func wakeAfterMissedMomentsSwitchesOnce() async throws {
        let harness = try #require(Harness(minutes: 15))
        defer { harness.coordinator.stop() }
        harness.start()
        await harness.tick("2026-12-03T10:00:20Z")
        await harness.tick("2026-12-03T11:02:00Z")
        await harness.tick("2026-12-03T11:03:00Z")
        #expect(harness.rotations == 1)
        await harness.tick("2026-12-03T11:15:05Z")
        #expect(harness.rotations == 2)
    }

    @Test("After a time zone change the next switch is the next aligned moment in the new local time", .timeLimit(.minutes(1)))
    func timeZoneChangeWaitsForNewLocalMoment() async throws {
        let harness = try #require(Harness(minutes: 60))
        defer { harness.coordinator.stop() }
        harness.start()
        await harness.tick("2026-12-03T10:00:30Z")
        harness.timeZone = try #require(TimeZone(secondsFromGMT: 45 * 60))
        // 11:06 local: the old anchor's next local hour (11:00) has already gone by, but nothing switches retroactively.
        await harness.tick("2026-12-03T10:21:00Z")
        await harness.tick("2026-12-03T11:14:00Z")
        #expect(harness.rotations == 0)
        await harness.tick("2026-12-03T11:15:10Z")
        #expect(harness.rotations == 1)
    }

    @MainActor
    private final class Harness {
        let screen: Screen
        var timeZone = TimeZone(identifier: "UTC")!
        private(set) var rotations = 0
        private let configuration: ScreenConfiguration
        /// Made before each start so ticks yielded before the task first iterates are buffered.
        private let ticks = OSAllocatedUnfairLock(initialState: AsyncStream<Date>.makeStream())
        private(set) var coordinator: WallpaperAutomationCoordinator!

        init?(minutes: Int) {
            guard let nsScreen = NSScreen.screens.first else {
                Issue.record("No NSScreen available for test")
                return nil
            }
            screen = Screen(nsScreen: nsScreen)
            var configuration = ScreenConfiguration(
                screenID: screen.id,
                videoBookmarkData: Data([0x01]),
                playlistBookmarks: [Data([0x02])],
                playlistRotationMinutes: minutes
            )
            configuration.playlistAlignsToClock = true
            self.configuration = configuration
            let ticks = ticks
            coordinator = WallpaperAutomationCoordinator(
                tickStreamFactory: { ticks.withLock { $0.stream } },
                calendar: { [unowned self] in PlaylistClockAlignmentTests.calendar(timeZone) }
            )
        }

        func start() {
            ticks.withLock { $0 = AsyncStream<Date>.makeStream() }
            coordinator.start(
                screenProvider: { [screen] in [screen] },
                configurationProvider: { [configuration] _ in configuration },
                scheduleHandler: { _ in },
                playlistHandler: { [unowned self] _ in rotations += 1 },
                runInitialScheduleCheck: false
            )
        }

        func tick(_ iso: String) async {
            let now = ISO8601DateFormatter().date(from: iso)!
            ticks.withLock { _ = $0.continuation.yield(now) }
            // processTick runs synchronously on the main actor, so the handler has run once currentTime moves.
            while coordinator.currentTime != now {
                await Task.yield()
            }
        }
    }
}
