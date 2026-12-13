import AppKit
import SwiftUI

/// One swipe's step: `previous` is the display to the left, or home from the leftmost.
enum DetailSwipeStep: Equatable {
    case previous
    case next
}

struct DetailSwipeNavigator: NSViewRepresentable {
    let enabled: Bool
    let excludedLocalFrames: [CGRect]
    let navigate: (DetailSwipeStep) -> Void

    init(enabled: Bool, excluding localFrames: [CGRect] = [], navigate: @escaping (DetailSwipeStep) -> Void) {
        self.enabled = enabled
        excludedLocalFrames = localFrames
        self.navigate = navigate
    }

    func makeNSView(context _: Context) -> SwipeView {
        SwipeView()
    }

    func updateNSView(_ nsView: SwipeView, context _: Context) {
        nsView.enabled = enabled
        nsView.excludedLocalFrames = excludedLocalFrames
        nsView.navigate = navigate
    }

    static func dismantleNSView(_ nsView: SwipeView, coordinator _: ()) {
        nsView.stop()
    }

    final class SwipeView: NSView {
        var enabled = false
        var excludedLocalFrames: [CGRect] = []
        var navigate: (DetailSwipeStep) -> Void = { _ in }
        private var monitor: Any?
        private var tracker = DetailSwipeTracker()
        override var isFlipped: Bool {
            true
        }

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        func startsSwipe(at locationInWindow: NSPoint) -> Bool {
            let point = convert(locationInWindow, from: nil)
            return bounds.contains(point) && !excludedLocalFrames.contains { $0.contains(point) }
        }

        override func viewDidMoveToWindow() {
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let consumed = MainActor.assumeIsolated {
                    guard let self, self.enabled, event.window === self.window, self.window?.attachedSheet == nil,
                          event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return false }
                    let step = self.tracker.handle(
                        hasPhase: !event.phase.isEmpty,
                        began: event.phase.contains(.began) || event.phase.contains(.mayBegin),
                        ended: event.phase.contains(.ended), cancelled: event.phase.contains(.cancelled),
                        timestamp: event.timestamp,
                        startsInside: self.startsSwipe(at: event.locationInWindow),
                        dx: event.scrollingDeltaX * (event.isDirectionInvertedFromDevice ? 1 : -1),
                        dy: event.scrollingDeltaY
                    )
                    guard let step else { return false }
                    self.navigate(step)
                    return true
                }
                return consumed ? nil : event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
            tracker = DetailSwipeTracker()
        }
    }
}

/// One step per gesture: once a step fires, the rest of that gesture is ignored until the next one begins.
struct DetailSwipeTracker {
    private var gesture = DetailSwipeGesture()
    private var tracking = false
    private var lastEventTime: TimeInterval = 0

    mutating func handle(
        hasPhase: Bool, began: Bool, ended: Bool, cancelled: Bool = false, timestamp: TimeInterval, startsInside: Bool,
        dx: CGFloat, dy: CGFloat
    ) -> DetailSwipeStep? {
        // Only phaseless events split on 0.25s of silence: fingers can rest mid-gesture between phased events.
        let begins = began || (!hasPhase && timestamp - lastEventTime > 0.25)
        lastEventTime = timestamp
        if begins {
            tracking = startsInside
            gesture = DetailSwipeGesture()
        }
        guard tracking else { return nil }
        guard !cancelled else {
            tracking = false
            return nil
        }
        let step = gesture.update(dx: dx, dy: dy)
        if ended || step != nil {
            tracking = false
        }
        return step
    }
}

/// Physical finger travel, positive x being the fingers moving right; vertical scrolling and short diagonal jitter never step.
struct DetailSwipeGesture {
    private var x: CGFloat = 0
    private var y: CGFloat = 0
    private var rejected = false
    mutating func update(dx: CGFloat, dy: CGFloat) -> DetailSwipeStep? {
        guard !rejected else { return nil }
        x += dx
        y += dy
        if abs(y) > 16, abs(y) > abs(x) {
            rejected = true
        }
        guard !rejected, abs(x) > 96, abs(x) > abs(y) * 1.6 else { return nil }
        return x > 0 ? .previous : .next
    }
}
