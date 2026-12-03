import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Preview work gate")
struct PreviewWorkGateTests {
    @Test("Waiting for a slot is itself cancellable work")
    func waitingForASlotIsCancellable() async {
        let gate = PreviewWorkGate(limit: 1)
        let occupied = Counter()

        let holder = Task { await gate.run { try? await Task.sleep(for: .milliseconds(120)) } }
        try? await Task.sleep(for: .milliseconds(20))
        let queued = Task {
            await gate.run {
                guard !Task.isCancelled else { return }
                await occupied.bump()
            }
        }
        queued.cancel()
        await holder.value
        await queued.value

        #expect(await occupied.value == 0)
        #expect(await gate.activeCount == 0)
    }

    @Test("Cancellation bookkeeping does not accumulate")
    func cancellationBookkeepingStaysBounded() async {
        let gate = PreviewWorkGate(limit: 1)
        // Churn admitted-then-cancelled callers: the cancel lands after the slot
        // was already handed out.
        for _ in 0 ..< 40 {
            let task = Task { await gate.run { try? await Task.sleep(for: .milliseconds(1)) } }
            task.cancel()
            await task.value
        }
        #expect(await gate.activeCount == 0)
        #expect(await gate.queuedCount == 0)
        #expect(await gate.retainedCancellationIDs == 0, "Cancellation bookkeeping leaked.")
    }

    private actor Counter {
        private(set) var value = 0
        func bump() {
            value += 1
        }
    }
}

@MainActor
@Suite("Shared preview requests", .serialized)
struct PreviewRequestPoolTests {
    private final class Probe {
        var started = 0
        var active = 0
        var peak = 0
        var release: CheckedContinuation<Void, Never>?
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(condition())
    }

    @Test func lateCancelledProducerCannotCompleteReplacement() async {
        let pool = PreviewRequestPool<Int>(gate: PreviewWorkGate(limit: 2))
        let old = Probe()
        let next = Probe()
        let first = Task {
            await pool.value(for: "same") {
                await withCheckedContinuation { old.release = $0 }
                return 1
            }
        }
        await waitUntil { old.release != nil }
        pool.invalidate("same")
        #expect(await first.value == nil)
        let replacement = Task {
            await pool.value(for: "same") {
                await withCheckedContinuation { next.release = $0 }
                return 2
            }
        }
        await waitUntil { next.release != nil }
        old.release?.resume()
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        #expect(pool.requestCount == 1)
        next.release?.resume()
        #expect(await replacement.value == 2)
        #expect(pool.requestCount == 0)
    }

    @Test func lastQueuedConsumerLeavesWithoutStartingProducer() async {
        let gate = PreviewWorkGate(limit: 1)
        let pool = PreviewRequestPool<Int>(gate: gate)
        let probe = Probe()
        let holder = Task {
            await pool.value(for: "holder") {
                await withCheckedContinuation { probe.release = $0 }
                return 1
            }
        }
        await waitUntil { probe.release != nil }
        let abandoned = Task { await pool.value(for: "queued") { probe.started += 1; return 2 } }
        await waitUntil { pool.requestCount == 2 }
        abandoned.cancel()
        #expect(await abandoned.value == nil)
        probe.release?.resume()
        #expect(await holder.value == 1)
        #expect(probe.started == 0)
        #expect(pool.requestCount == 0)
    }
}

@MainActor
@Suite("Preview filesystem work", .serialized)
struct PreviewFilesystemWorkTests {
    @Test func cancellationWithdrawsQueuedFilesystemWork() async throws {
        let gate = PreviewWorkGate(limit: 1)
        let holder = Task { await gate.run { try? await Task.sleep(for: .seconds(30)) } }
        defer { holder.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await gate.activeCount == 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(await gate.activeCount == 1)
        let queued = Task { await gate.runDetached { 42 } }
        defer { queued.cancel() }
        while await gate.queuedCount == 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(await gate.queuedCount == 1)
        queued.cancel()
        #expect(await queued.value == nil)
        #expect(await gate.activeCount == 1)
        #expect(await gate.queuedCount == 0)
        holder.cancel()
        await holder.value
    }
}
