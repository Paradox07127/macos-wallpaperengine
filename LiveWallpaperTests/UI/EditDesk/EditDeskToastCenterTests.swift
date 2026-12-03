import Foundation
@testable import LiveWallpaper
import Testing

private final class TestClock: @unchecked Sendable { // single `Date`, guarded by `lock`
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        current = start
    }

    func read() -> Date {
        lock.withLock { current }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current += seconds }
    }
}

@MainActor
@Suite("EditDeskToastCenter")
struct EditDeskToastCenterTests {
    @Test("Later successes push out each other, never a failure the user hasn't closed")
    func successesNeverEvictAnOpenFailure() {
        let center = EditDeskToastCenter()
        let failure = center.post("Couldn't apply", style: .failure, action: .init(title: "Retry") {})
        center.post("Applied to 1", style: .success)
        center.post("Applied to 2", style: .success)
        center.post("Applied to 3", style: .info)
        #expect(center.toasts.map(\.text) == ["Couldn't apply", "Applied to 3"])
        #expect(center.toasts.first?.id == failure)
    }

    @Test("A new Undo toast replaces only the older Undo toast, lasts 8s and holds while hovered; others keep 1.8s")
    func undoToastReplacesTheOlderOneAndHoldsWhileHovered() throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1000))
        let center = EditDeskToastCenter(now: clock.read)
        center.post("Left span mode", style: .info)
        center.post("Applied to 1", style: .success, undoStepID: UUID())
        let newest = UUID()
        center.post("Applied to 2", style: .success, undoStepID: newest)
        #expect(center.toasts.map(\.text) == ["Left span mode", "Applied to 2"])

        clock.advance(2)
        center.reap(at: clock.read())
        #expect(center.toasts.map(\.undoStepID) == [newest], "the plain toast should go at 1.8s and the Undo toast stay")

        let undo = try #require(center.toasts.first)
        center.setHovering(true, for: undo.id)
        clock.advance(10)
        center.reap(at: clock.read())
        #expect(center.toasts.count == 1, "reaped while the pointer rested on it")

        center.setHovering(false, for: undo.id)
        clock.advance(5)
        center.reap(at: clock.read())
        #expect(center.toasts.count == 1, "the hovered time counted towards its 8s")
        clock.advance(2)
        center.reap(at: clock.read())
        #expect(center.toasts.isEmpty)
    }
}
