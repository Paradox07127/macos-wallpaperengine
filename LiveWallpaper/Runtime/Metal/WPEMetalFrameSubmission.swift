#if !LITE_BUILD
import Foundation

final class WPEMetalFrameSubmissionPool: @unchecked Sendable { // `freeSlots` is only touched under `lock`; `semaphore` is immutable.
    private let semaphore: DispatchSemaphore
    private let lock = NSLock()
    private var freeSlots: [Int]

    init(slotCount: Int) {
        precondition(slotCount > 0)
        semaphore = DispatchSemaphore(value: slotCount)
        freeSlots = Array(0 ..< slotCount)
    }

    func tryAcquire() -> WPEMetalFrameSubmissionLease? {
        guard semaphore.wait(timeout: .now()) == .success else { return nil }
        lock.lock()
        let slot = freeSlots.removeFirst()
        lock.unlock()
        return WPEMetalFrameSubmissionLease(slot: slot, pool: self)
    }

    fileprivate func release(slot: Int) {
        lock.lock()
        let wasAlreadyFree = freeSlots.contains(slot)
        if !wasAlreadyFree {
            freeSlots.append(slot)
            freeSlots.sort()
        }
        lock.unlock()
        if !wasAlreadyFree {
            semaphore.signal()
        }
    }
}

final class WPEMetalFrameSubmissionLease: @unchecked Sendable { // Mutable counters/flags are only touched under `lock`; `slot` and `pool` are immutable.
    let slot: Int

    private let pool: WPEMetalFrameSubmissionPool
    private let lock = NSLock()
    private var pendingSubmissionCount = 0
    private var isSealed = false
    private var didRelease = false

    fileprivate init(slot: Int, pool: WPEMetalFrameSubmissionPool) {
        self.slot = slot
        self.pool = pool
    }

    func registerSubmission() -> WPEMetalFrameSubmissionCompletion {
        lock.lock()
        precondition(!isSealed, "Cannot register a Metal submission after sealing its logical frame")
        pendingSubmissionCount += 1
        lock.unlock()
        return WPEMetalFrameSubmissionCompletion(lease: self)
    }

    func seal() {
        lock.lock()
        isSealed = true
        let shouldRelease = markReleasedIfReady()
        lock.unlock()
        if shouldRelease {
            pool.release(slot: slot)
        }
    }

    fileprivate func completeSubmission() {
        lock.lock()
        if pendingSubmissionCount > 0 {
            pendingSubmissionCount -= 1
        }
        let shouldRelease = markReleasedIfReady()
        lock.unlock()
        if shouldRelease {
            pool.release(slot: slot)
        }
    }

    private func markReleasedIfReady() -> Bool {
        guard isSealed, pendingSubmissionCount == 0, !didRelease else { return false }
        didRelease = true
        return true
    }

    deinit {
        seal()
    }
}

/// Exactly-once command-buffer token; deinit is its fail-safe.
final class WPEMetalFrameSubmissionCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var lease: WPEMetalFrameSubmissionLease?

    fileprivate init(lease: WPEMetalFrameSubmissionLease) {
        self.lease = lease
    }

    func complete() {
        lock.lock()
        let lease = lease
        self.lease = nil
        lock.unlock()
        lease?.completeSubmission()
    }

    deinit {
        complete()
    }
}

#endif
