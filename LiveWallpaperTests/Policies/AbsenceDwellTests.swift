import Foundation
import Testing
@testable import LiveWallpaper

@Suite("Absence dwell retry contract", .serialized)
struct AbsenceDwellTests {
    @MainActor
    private final class Attempts {
        private(set) var count = 0
        let blockFor: Int
        init(blockFor: Int) { self.blockFor = blockFor }

        func run() -> Bool {
            count += 1
            return count > blockFor
        }
    }

    private static func waitUntil(
        _ label: String,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if await MainActor.run(body: condition) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(label)")
    }

    /// Holds the first attempt right before it would clear the slot; without the gate
    /// the attempt clears it before a test can replace it and the race never happens.
    @MainActor
    private final class Gate {
        var entered = false
        var mayProceed = false

        /// Cancellation-agnostic: `Task.sleep` throws instantly once the task is
        /// cancelled, which is exactly the state under test.
        func waitForProceed() async {
            var spins = 0
            while !mayProceed, spins < 200_000 {
                await Task.yield()
                spins += 1
            }
        }
    }

    @Test("A finishing attempt cannot clear a replacement's slot")
    @MainActor
    func finishingAttemptDoesNotClearReplacement() async throws {
        let dwell = AbsenceDwell()
        let gate = Gate()
        let second = Attempts(blockFor: 99)

        dwell.arm(initial: .milliseconds(20), retry: .milliseconds(20)) {
            gate.entered = true
            await gate.waitForProceed()
            return true
        }
        try await Self.waitUntil("first attempt is parked") { gate.entered }

        dwell.cancel()
        dwell.arm(initial: .seconds(5), retry: .seconds(5)) { second.run() }
        #expect(dwell.isArmed)

        gate.mayProceed = true
        try await Task.sleep(for: .milliseconds(80))

        #expect(dwell.isArmed, "the replacement's handle must survive the old attempt finishing")
        await dwell.drain()
        #expect(!dwell.isArmed)
        #expect(second.count == 0, "drain cancelled it before its countdown elapsed")
    }

    @Test("Draining waits for an in-flight attempt and clears the slot")
    @MainActor
    func drainAwaitsTheAttempt() async throws {
        let dwell = AbsenceDwell()
        let attempts = Attempts(blockFor: 0)

        dwell.arm(initial: .milliseconds(10), retry: .milliseconds(10)) { attempts.run() }
        await dwell.drain()
        #expect(!dwell.isArmed)
    }
}
