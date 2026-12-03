import AppKit
import Foundation
import LiveWallpaperCore
import SwiftUI
import Testing
@testable import LiveWallpaper

@Suite("Monitor suspend — energy regression")
struct SuspendEnergyTests {
    @Test("Pausing the only lease tears the pipeline down, sources and all")
    func pauseStopsPipeline() async {
        let runtime = Runtime()
        let lease = runtime.makeLeaseSlot().acquire(options: quietSystemOptions())
        await lease.waitUntilSettled()

        #expect(await runtime.debugActiveSourceCount == 1)
        #expect(await runtime.debugActiveOptions != nil)

        await lease.setPaused(true).value

        #expect(await runtime.debugActiveSourceCount == 0)
        #expect(await runtime.debugActiveOptions == nil)

        await lease.release().value
    }

    @Test("One suspended display never starves another that is still visible")
    func pausedLeaseDoesNotStopOtherDisplays() async {
        let runtime = Runtime()
        let suspended = runtime.makeLeaseSlot().acquire(options: quietSystemOptions(kinds: [.processes]))
        let visible = runtime.makeLeaseSlot().acquire(options: quietSystemOptions(kinds: [.network]))
        await suspended.waitUntilSettled()
        await visible.waitUntilSettled()

        await suspended.setPaused(true).value

        #expect(await runtime.debugActiveSourceCount == 1)
        let options = await runtime.debugActiveOptions
        #expect(options?.activeWidgetKinds == [.network])
        #expect(Runtime.systemOptions(for: options?.activeWidgetKinds ?? []).topProcesses == false)

        await suspended.release().value
        await visible.release().value
    }

    @Test("A pause trailing its own release cannot poison the next lease on that ID")
    func pauseAfterReleaseCannotPoisonReuse() async {
        let runtime = Runtime()
        let slot = runtime.makeLeaseSlot()
        let oldLease = slot.acquire(options: quietSystemOptions())
        await oldLease.release().value

        await oldLease.setPaused(true).value

        let newLease = slot.acquire(options: quietSystemOptions())
        await newLease.waitUntilSettled()
        #expect(await runtime.debugPausedLeaseCount == 0)
        #expect(await runtime.debugActiveSourceCount == 1)
        #expect(await runtime.debugActiveOptions != nil)

        await newLease.release().value
    }

    @Test("Releasing the last lease while it is paused still closes the grants")
    func releaseWhilePausedClosesGrants() async {
        let spy = GrantSpy()
        let runtime = Runtime(grants: spy.access)
        let lease = runtime.makeLeaseSlot().acquire(options: agentOptions())
        await lease.setPaused(true).value
        #expect(await spy.releaseCount == 0)

        await lease.release().value
        #expect(await spy.releaseCount == 1)
    }

    @Test("A suspended board clock stops after one entry")
    func boardClockStopsWhenSuspended() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let entries = MonitorBoardClock(suspended: true).entries(from: start, mode: .normal)

        #expect(entries.next() == start)
        #expect(entries.next() == nil)
        #expect(entries.next() == nil)
    }

    private func quietSystemOptions(kinds: Set<MonitorWidgetKind> = []) -> MonitorRuntimeOptions {
        var options = MonitorRuntimeOptions(system: true)
        options.activeWidgetKinds = kinds
        return options
    }

    private func agentOptions() -> MonitorRuntimeOptions {
        MonitorRuntimeOptions(system: false, agents: true)
    }

    private actor GrantSpy {
        private(set) var resolveCount = 0
        private(set) var releaseCount = 0

        private static let root = URL(fileURLWithPath: "/dev/null/monitor-grant-spy")

        private func resolve() -> (claude: URL?, codex: URL?) {
            resolveCount += 1
            return (Self.root, nil)
        }

        private func noteRelease() { releaseCount += 1 }

        nonisolated var access: MonitorGrantAccess {
            MonitorGrantAccess(
                resolveRoots: { await self.resolve() },
                release: { await self.noteRelease() }
            )
        }
    }

}
