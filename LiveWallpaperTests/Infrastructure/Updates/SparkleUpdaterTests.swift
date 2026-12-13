import Foundation
import Testing
@testable import LiveWallpaper

@Suite("Sparkle update surfaces share one updater")
struct SparkleUpdaterOwnershipTests {
    @MainActor
    private final class StartupUpdater: SparkleUpdateStarting {
        var automaticallyChecksForUpdates: Bool
        var failsToStart = false
        var events: [String] = []

        init(automaticallyChecksForUpdates: Bool) {
            self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }

        func start() throws {
            events.append("start")
            if failsToStart {
                throw CocoaError(.fileReadUnknown)
            }
        }

        func checkForUpdatesInBackground() {
            events.append("check")
        }
    }

    @MainActor
    @Test("Launch checks immediately only when automatic checks are enabled", arguments: [true, false])
    func launchCheckRespectsAutomaticChecks(_ enabled: Bool) throws {
        let updater = StartupUpdater(automaticallyChecksForUpdates: enabled)
        var startup = SparkleUpdateStartup()

        try startup.start(updater: updater)

        #expect(startup.hasStarted)
        #expect(updater.events == (enabled ? ["start", "check"] : ["start"]))
        try startup.start(updater: updater)
        #expect(updater.events == (enabled ? ["start", "check"] : ["start"]))
    }

    @MainActor
    @Test("Failed startup cannot check and can be retried")
    func failedStartupDoesNotCheck() throws {
        let updater = StartupUpdater(automaticallyChecksForUpdates: true)
        updater.failsToStart = true
        var startup = SparkleUpdateStartup()

        #expect(throws: CocoaError.self) { try startup.start(updater: updater) }
        #expect(!startup.hasStarted)
        #expect(updater.events == ["start"])

        updater.failsToStart = false
        try startup.start(updater: updater)
        #expect(startup.hasStarted)
        #expect(updater.events == ["start", "start", "check"])
    }

    @Test("A 0.5.7 opt-out carries over, once, and never beats a Sparkle-side choice", arguments: [
        // legacy value, Sparkle already stores a choice, what should be applied
        (false, false, false as Bool?),
        (true, false, true as Bool?),
        (false, true, nil as Bool?),
    ])
    func legacyOptOutMigration(_ legacy: Bool, _ sparkleStored: Bool, _ expected: Bool?) throws {
        // Parameterized: the case's arguments are part of the name, since all three
        // cases share one `#function` and Swift Testing may run them concurrently.
        let scratch = try TestScratch.defaultsSuite(
            "SparkleMigrationTests.legacyOptOut.\(legacy)-\(sparkleStored)"
        )
        let defaults = scratch.defaults
        defer { scratch.discard() }
        defaults.set(legacy, forKey: SparkleUpdaterController.legacyCheckAtLaunchKey)

        let carried = SparkleUpdaterController.legacyOptOutToCarryOver(
            defaults: defaults,
            sparkleChoiceIsStored: sparkleStored
        )

        #expect(carried == expected)
        #expect(defaults.object(forKey: SparkleUpdaterController.legacyCheckAtLaunchKey) == nil)
    }

    @MainActor
    private final class CallbackFlag {
        var fired = false
    }

    /// Sparkle's own `assert` that this lands on the main thread is compiled out of
    /// release and the protocol does not promise it — assuming isolation would crash.
    @Test("The session-finished callback survives arriving off the main thread")
    func sessionFinishedFromBackgroundThreadDoesNotTrap() async throws {
        let delegate = await GentleReminderDelegate()
        let flag = CallbackFlag()
        await MainActor.run {
            delegate.onSessionFinished = {
                MainActor.assertIsolated("the callback must land back on the main actor")
                flag.fired = true
            }
        }

        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                #expect(!Thread.isMainThread)
                delegate.standardUserDriverWillFinishUpdateSession()
                continuation.resume()
            }
        }

        try await Task.sleep(for: .milliseconds(200))
        #expect(await flag.fired)
    }

    @MainActor
    @Test("Skip This Version withdraws the found version; an older skip leaves a newer one standing")
    func skippingTheFoundVersionWithdrawsIt() throws {
        let updater = SparkleUpdaterController.shared
        defer { updater.noteNoUpdateFound() }
        let sparkle = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.SparkleUpdater")
        defer { sparkle.discard() }
        updater.noteUpdateFound(version: "0.6.2")

        sparkle.defaults.set("0.6.1", forKey: "SUSkippedVersion")
        updater.noteUpdateSessionFinished(defaults: sparkle.defaults)
        #expect(updater.availableVersion == "0.6.2", "a skip of an older version withdrew a newer update")

        sparkle.defaults.set("0.6.2", forKey: "SUSkippedVersion")
        updater.noteUpdateSessionFinished(defaults: sparkle.defaults)
        #expect(updater.availableVersion == nil, "the version the user skipped still shows as available")
    }
}

@Suite("Update channel preference")
struct SparkleUpdateChannelTests {
    @Test("Stable sees only the default channel; beta also sees beta items")
    func allowedChannelsMapping() {
        #expect(UpdateAvailabilityDelegate.allowedChannels(for: .stable).isEmpty)
        #expect(UpdateAvailabilityDelegate.allowedChannels(for: .beta) == ["beta"])
    }
}
