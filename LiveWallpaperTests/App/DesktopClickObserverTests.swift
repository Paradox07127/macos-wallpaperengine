#if !LITE_BUILD
import AppKit
@testable import LiveWallpaper
import Testing

@MainActor
private final class RecordingReceiver: SceneDesktopClickReceiving {
    struct Edge: Equatable {
        let location: CGPoint
        let pressLocation: CGPoint
        let isDown: Bool
        let gesture: UInt64
        let dragged: Bool
    }

    var acceptsDesktopClicks = true
    private(set) var edges: [Edge] = []

    func publishDesktopButton(location: CGPoint, pressLocation: CGPoint, isDown: Bool, gesture: UInt64, dragged: Bool) {
        edges.append(Edge(location: location, pressLocation: pressLocation, isDown: isDown,
                          gesture: gesture, dragged: dragged))
    }
}

@MainActor
@Suite("Desktop clicks are observed, judged and routed to the scene under them")
struct DesktopClickObserverTests {
    private static let left = CGRect(x: 0, y: 0, width: 100, height: 100)
    private static let right = CGRect(x: 100, y: 0, width: 100, height: 100)
    private let onDesktop: @MainActor (CGPoint) -> Bool = { _ in true }

    private func makeObserver(_ targets: [(CGRect, RecordingReceiver)]) -> DesktopClickObserver {
        DesktopClickObserver(targets: {
            targets.map { DesktopClickTarget(frame: $0.0, receiver: $0.1) }
        })
    }

    @Test("A release far from the press counts as dragged even with no drag event in between")
    func releaseFarFromPressIsDragged() {
        let receiver = RecordingReceiver()
        let observer = makeObserver([(Self.left, receiver)])
        observer.handle(.down, at: CGPoint(x: 50, y: 50), isDesktop: onDesktop)
        observer.handle(.up, at: CGPoint(x: 60, y: 50), isDesktop: onDesktop)

        #expect(receiver.edges.last?.dragged == true, "the scene would synthesize a click for a drag")
    }

    @Test("The release goes to the screen that took the press, even when it lands on another screen")
    func routesByPressScreen() {
        let first = RecordingReceiver()
        let second = RecordingReceiver()
        let observer = makeObserver([(Self.left, first), (Self.right, second)])
        observer.handle(.down, at: CGPoint(x: 150, y: 50), isDesktop: onDesktop)
        observer.handle(.up, at: CGPoint(x: 50, y: 50), isDesktop: onDesktop)

        #expect(first.edges.isEmpty)
        #expect(second.edges.map(\.isDown) == [true, false])
        #expect(second.edges.last?.location == CGPoint(x: 50, y: 50))
    }

    @Test("A release from a hot-zone press, with no desktop press open, publishes no desktop edge")
    func hotZoneReleaseIgnored() {
        let receiver = RecordingReceiver()
        let observer = makeObserver([(Self.left, receiver)])
        // The hot-zone press lands in this app's own panel, so only the local release monitor ever sees it.
        observer.handle(.up, at: CGPoint(x: 10, y: 20), isDesktop: onDesktop)

        #expect(receiver.edges.isEmpty)
    }
}
#endif
