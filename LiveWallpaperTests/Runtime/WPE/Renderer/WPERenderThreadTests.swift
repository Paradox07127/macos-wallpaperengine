import Foundation
@testable import LiveWallpaper
import Testing

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var order: [Int] = []
    private var threads: [ObjectIdentifier] = []

    func record(index: Int) {
        lock.lock()
        defer { lock.unlock() }
        order.append(index)
        threads.append(ObjectIdentifier(Thread.current))
    }

    var recordedOrder: [Int] {
        lock.lock(); defer { lock.unlock() }; return order
    }

    var distinctThreads: Set<ObjectIdentifier> {
        lock.lock(); defer { lock.unlock() }; return Set(threads)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() {
        lock.lock(); value += 1; lock.unlock()
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }; return value
    }
}

/// Counter set from the C callout, so the test can wait with `eventually` instead of blocking a cooperative thread.
private final class BlockingSourceProbe: @unchecked Sendable {
    let entered = Counter()
    let release = DispatchSemaphore(value: 0)
}

/// A source0 callout that parks the render loop mid-pass until the test releases it.
private func blockingSourceCallout(_ info: UnsafeMutableRawPointer?) {
    guard let info else { return }
    let probe = Unmanaged<BlockingSourceProbe>.fromOpaque(info).takeUnretainedValue()
    probe.entered.increment()
    probe.release.wait()
}

private final class LoopSourceHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var pair: (source: CFRunLoopSource, loop: CFRunLoop)?

    func store(source: CFRunLoopSource, loop: CFRunLoop) {
        lock.lock(); pair = (source, loop); lock.unlock()
    }

    var stored: (source: CFRunLoopSource, loop: CFRunLoop)? {
        lock.lock(); defer { lock.unlock() }; return pair
    }
}

struct WPERenderThreadTests {
    @Test("perform runs work serially, FIFO, all on the one render thread")
    func serialFIFOSingleThread() async {
        let thread = WPERenderThread(label: "test.serial")
        defer { thread.requestStop() }

        let recorder = Recorder()
        let done = Counter()
        let n = 200

        for i in 0 ..< n {
            thread.perform { recorder.record(index: i) }
        }
        thread.perform { done.increment() }
        let completed = await eventually { done.count == 1 }
        #expect(completed)

        #expect(recorder.recordedOrder == Array(0 ..< n))
        #expect(recorder.distinctThreads.count == 1)
        #expect(!recorder.distinctThreads.contains(synchronousCurrentThreadIdentifier()))
    }

    @Test("a stop posted while the loop is inside a source callout still exits the thread")
    func stopPostedDuringSourceCalloutStillExits() async {
        let thread = WPERenderThread(label: "test.stop.during-source")
        let probe = BlockingSourceProbe()
        let holder = LoopSourceHolder()

        thread.perform {
            var context = CFRunLoopSourceContext()
            context.info = Unmanaged.passUnretained(probe).toOpaque()
            context.perform = blockingSourceCallout
            guard let source = CFRunLoopSourceCreate(nil, 0, &context) else { return }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
            holder.store(source: source, loop: CFRunLoopGetCurrent())
        }
        #expect(await eventually { holder.stored != nil })
        guard let (source, loop) = holder.stored else { return }

        // Park the loop inside a source callout: this pass already counts as "source handled".
        CFRunLoopSourceSignal(source)
        CFRunLoopWakeUp(loop)
        #expect(await eventually { probe.entered.count == 1 })

        let joined = Counter()
        Thread.detachNewThread {
            if thread.stopAndJoin(timeout: 3) {
                joined.increment()
            }
        }
        try? await Task.sleep(for: .milliseconds(100))
        // The callout returns and CoreFoundation finishes this pass as "source handled".
        probe.release.signal()

        let exited = await eventually(timeout: .seconds(4)) { joined.count == 1 }
        #expect(exited, "render thread never exited: the stop was lost to a source handled in the same pass")
        #expect(thread.hasExited)
    }

    @Test("perform during the stop window never blocks the poster and still runs the job on the render thread")
    func performDuringStopWindowDoesNotBlock() async {
        let thread = WPERenderThread(label: "test.stop.window.nonblocking")
        let aRunning = Counter()
        let aMayFinish = DispatchSemaphore(value: 0)
        thread.perform {
            aRunning.increment()
            aMayFinish.wait()
        }
        #expect(await eventually { aRunning.count == 1 })

        thread.requestStop()
        try? await Task.sleep(for: .milliseconds(100))

        let posted = Counter()
        let ranOnRenderThread = Counter()
        let bDone = Counter()
        Thread.detachNewThread {
            thread.perform {
                if thread.isCurrent {
                    ranOnRenderThread.increment()
                }
                bDone.increment()
            }
            posted.increment()
        }
        let returnedPromptly = await eventually(timeout: .seconds(1)) { posted.count == 1 }
        aMayFinish.signal()
        #expect(returnedPromptly, "perform blocked its caller during the stop window")
        #expect(await eventually { bDone.count == 1 })
        #expect(ranOnRenderThread.count == 1)
        #expect(await thread.waitUntilStopped(timeout: .seconds(3)))
    }

    @Test("cancelling a stop waiter returns promptly without cancelling the drain")
    func cancelledStopWaiterDoesNotSpinOrAbandonDrain() async {
        let thread = WPERenderThread(label: "test.stop.cancelled-wait")
        let gate = DispatchSemaphore(value: 0)
        let entered = Counter()
        let drained = Counter()
        thread.perform {
            entered.increment()
            gate.wait()
            drained.increment()
        }
        #expect(await eventually { entered.count == 1 })
        thread.requestStop()
        let waiting = Counter()
        let returned = Counter()
        let waiter = Task {
            waiting.increment()
            let stopped = await thread.waitUntilStopped(timeout: .seconds(5))
            returned.increment()
            return stopped
        }
        #expect(await eventually { waiting.count == 1 })
        waiter.cancel()
        let returnedPromptly = await eventually(timeout: .milliseconds(500)) { returned.count == 1 }
        #expect(returnedPromptly, "cancelled sleep must not busy-spin until the five-second timeout")
        #expect(!thread.hasExited)
        // Always release the owned test job, including when the cancellation assertion fails.
        gate.signal()
        let cancelledResult = await waiter.value
        if returnedPromptly {
            #expect(!cancelledResult)
        }
        #expect(await thread.waitUntilStopped(timeout: .seconds(2)))
        #expect(drained.count == 1)
    }

    @Test("waitUntilStopped reports a wedged thread as false and true once it finally exits")
    func waitUntilStoppedTimesOutOnWedgedThread() async {
        let thread = WPERenderThread(label: "test.stop.wedged")
        let wedge = DispatchSemaphore(value: 0)
        thread.perform { wedge.wait() }
        thread.requestStop()

        let clock = ContinuousClock()
        let start = clock.now
        let exitedInTime = await thread.waitUntilStopped(timeout: .milliseconds(200))
        #expect(!exitedInTime)
        #expect(clock.now - start < .seconds(2), "timeout must bound the wait, not the wedged job")
        #expect(!thread.hasExited)

        wedge.signal()
        #expect(await thread.waitUntilStopped(timeout: .seconds(3)))
        #expect(thread.hasExited)
    }

    @Test("a stopped and released render thread frees its lifecycle state (no source/context cycle)")
    func stoppedThreadFreesLifecycle() async {
        var thread: WPERenderThread? = WPERenderThread(label: "test.lifecycle.release")
        weak var lifecycle = thread?.lifecycleForTesting
        let ran = Counter()
        thread?.perform { ran.increment() }
        #expect(await eventually { ran.count == 1 })
        #expect(thread?.stopAndJoin() == true)
        withExtendedLifetime(thread) {
            #expect(lifecycle != nil)
        }

        thread = nil
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while lifecycle != nil, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(lifecycle == nil, "lifecycle state leaked after the thread exited and its owner was released")
    }

    @Test("adaptive QoS actually re-tiers the OS thread: economy → high → economy")
    func adaptiveQoSChangesRealThreadClass() async {
        let thread = WPERenderThread(label: "test.qos.adaptive", adaptiveQoSEnabled: true)

        func qosAfter(feeding durations: [Double]) async -> qos_class_t {
            let box = QoSBox()
            let done = Counter()
            thread.perform {
                for d in durations {
                    thread.noteFrameDuration(d)
                }
                box.set(qos_class_self())
                done.increment()
            }
            _ = await eventually { done.count == 1 }
            return box.value
        }

        let high = await qosAfter(feeding: Array(repeating: 0.012, count: 5))
        let economy = await qosAfter(feeding: Array(repeating: 0.002, count: 120))
        #expect(high == QOS_CLASS_USER_INTERACTIVE)
        #expect(economy == QOS_CLASS_UTILITY)
        await shutdownAtUtility { _ = thread.stopAndJoin() }
    }
}

private final class QoSBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: qos_class_t = QOS_CLASS_UNSPECIFIED

    func set(_ value: qos_class_t) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }

    var value: qos_class_t {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }
}

struct WPEAdaptiveRenderQoSTests {
    @Test("Drawable backpressure does not masquerade as CPU pressure")
    func drawableWaitDoesNotPromote() {
        var corrected = WPEAdaptiveRenderQoS(isEnabled: true)
        var wallOnly = WPEAdaptiveRenderQoS(isEnabled: true)
        for _ in 0 ..< 180 {
            _ = corrected.record(frameDuration: 0.013, drawableWait: 0.012)
            _ = wallOnly.record(frameDuration: 0.013)
        }
        #expect(corrected.level == .economy)
        #expect(wallOnly.level == .high)
        #expect(corrected.record(frameDuration: 0.025, drawableWait: 0.001) == nil)
        for _ in 0 ..< 10 {
            _ = corrected.record(frameDuration: 0.025, drawableWait: 0.001)
        }
        #expect(corrected.level == .high)
    }
}

struct WPEDisplayRenderActorTests {
    @Test("actor work after shutdown is still consumed, not dropped")
    func jobConsumedAfterShutdown() async {
        let actor = WPEDisplayRenderActor(label: "test.actor.postshutdown")
        #expect(await actor.shutdown())

        let value = await actor.run { _ in 42 }
        #expect(value == 42)
    }


    #if !LITE_BUILD

    // MARK: - M2c2 CADisplayLink frame driver

    @Test("display-link lifecycle rejects stale and duplicate generations")
    func displayLinkLifecycleRejectsStaleGenerations() {
        var lifecycle = WPEDisplayLinkLifecycleState()

        let first = lifecycle.admit(generation: 1)
        let duplicate = lifecycle.admit(generation: 1)
        let stale = lifecycle.admit(generation: 0)
        let second = lifecycle.admit(generation: 2)
        #expect(first)
        #expect(!duplicate)
        #expect(!stale)
        #expect(second)
        #expect(lifecycle.latestGeneration == 2)
    }

    @Test("a run-loop callback drives renderFrame on the render thread (link stand-in)")
    func linkCallbackDrivesFrameOnRenderThread() async {
        let actor = WPEDisplayRenderActor(label: "test.link.callback", backing: .renderThread)

        let onThread = Counter()
        let done = Counter()
        let timer = Timer(timeInterval: 0.01, repeats: false) { _ in
            actor.assumeIsolatedOnRenderThread { iso in
                if iso.isOnRenderThread {
                    onThread.increment()
                }
                iso.renderFrame()
            }
            done.increment()
        }
        actor.add(timer)

        let completed = await eventually { done.count == 1 }
        #expect(completed)
        #expect(onThread.count == 1)
        #expect(await actor.shutdown())
    }
    #endif
}

private func eventually(
    timeout: Duration = .seconds(5),
    _ condition: @escaping @Sendable () -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return condition()
}

/// Keeps Foundation's sync-only `Thread.current` API outside async test bodies.
private func synchronousCurrentThreadIdentifier() -> ObjectIdentifier {
    ObjectIdentifier(Thread.current)
}

/// Joining the render thread (utility QoS after cheap frames) from the runner's
/// user-initiated thread trips the priority-inversion checker, so teardown runs at utility.
private func shutdownAtUtility(_ shutdown: @escaping @Sendable () -> Void) async {
    let done = Counter()
    DispatchQueue.global(qos: .utility).async {
        shutdown()
        done.increment()
    }
    _ = await eventually { done.count == 1 }
}
