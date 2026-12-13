import AppKit
import CoreGraphics
import LiveWallpaperCore
import SwiftUI

/// A library wallpaper on its way to a display, from the modal's preview or a grid tile: the ghost's state, the
/// drop's hit test and the apply. Points are in `EditDeskCoordinateSpace.name`, which `HomePage` defines.
@MainActor
@Observable
final class LibraryDragController {
    /// What a drag carries: the picture its ghost wears and what its drop applies.
    struct Payload {
        /// The library row being dragged; nil for a drag that is not one, such as a scheme.
        let item: LibraryItem?
        let image: CGImage?
        let applyTo: @MainActor (CGDirectDisplayID) -> Void
    }

    /// nil while no drag shows.
    private(set) var payload: Payload?
    /// The ghost's centre; nil while no drag shows.
    private(set) var point: CGPoint?
    private(set) var target: CGDirectDisplayID?
    /// Every change runs the ghost's MOTION 9 miss shake once.
    private(set) var shakeTrigger = 0
    @ObservationIgnored var reduceMotion = false
    /// Each drop target's rect as the panel laid it out this drag; the panel mounts after `begin`, so a frame
    /// arriving under a still pointer re-aims at once.
    @ObservationIgnored var thumbnailFrames: [CGDirectDisplayID: CGRect] = [:] {
        didSet {
            if let point, !cancelled {
                target = dropTarget(at: point)
            }
        }
    }

    @ObservationIgnored private var endTask: Task<Void, Never>?
    /// Set by Escape; the rest of that gesture's events are ignored until its release.
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var escapeMonitor: Any?

    /// `watchesEscape`: the source has no Escape of its own, so the drag takes the key and the pointer while it runs.
    func begin(_ payload: Payload, at point: CGPoint, watchesEscape: Bool = false) {
        endTask?.cancel()
        stopWatchingEscape()
        cancelled = false
        self.payload = payload
        withAnimation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.dragSettle)) {
            self.point = point
        }
        target = dropTarget(at: point)
        if watchesEscape {
            watchEscape()
        }
    }

    func move(to point: CGPoint) {
        guard !cancelled else { return }
        self.point = point
        target = dropTarget(at: point)
    }

    func end(at point: CGPoint) {
        stopWatchingEscape()
        guard !cancelled else {
            cancelled = false
            return
        }
        if let target = dropTarget(at: point), let payload {
            payload.applyTo(target)
            clear()
        } else {
            // MOTION 9: a miss shakes the ghost before it goes.
            shakeTrigger += 1
            endTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled else { return }
                clear()
            }
        }
    }

    func cancel() {
        cancelled = true
        clear()
    }

    func clear() {
        stopWatchingEscape()
        endTask?.cancel()
        endTask = nil
        withAnimation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.dragSettle)) {
            point = nil
            target = nil
            payload = nil
        }
        // The panel unmounts with the drag; the next one reports the displays as they are then.
        thumbnailFrames = [:]
    }

    private func dropTarget(at point: CGPoint) -> CGDirectDisplayID? {
        thumbnailFrames.first { $0.value.contains(point) }?.key
    }

    /// A local monitor sees the key before the library page's own Escape, which would leave the library.
    private func watchEscape() {
        NSCursor.closedHand.push()
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.point != nil, !self.cancelled else { return false }
                self.cancel()
                return true
            }
            return consumed ? nil : event
        }
    }

    private func stopWatchingEscape() {
        guard let escapeMonitor else { return }
        NSEvent.removeMonitor(escapeMonitor)
        self.escapeMonitor = nil
        NSCursor.pop()
    }
}

extension LibraryDragController.Payload {
    init(item: LibraryItem, image: CGImage?, actions: WallpaperModalActions) {
        self.init(item: item, image: image, applyTo: actions.applyTo)
    }
}

struct LibraryDragOverlay: View {
    let drag: LibraryDragController
    let targets: [ModalDisplayTarget]
    /// False where no ⌘1…⌘9 shortcut is registered while the drag runs, so the panel advertises none.
    var showsShortcuts = true

    var body: some View {
        if drag.point != nil {
            DisplayFloatLayer(
                targets: targets,
                showsShortcuts: showsShortcuts,
                highlighted: drag.target,
                preview: drag.payload?.image,
                onTargetFrame: { drag.thumbnailFrames[$0.id] = $0.rect }
            )
            .transition(.opacity.animation(DesignTokens.Motion.modalPresentation(reduceMotion: drag.reduceMotion)))
        }
        if let point = drag.point {
            ModalDragGhost(image: drag.payload?.image, isOverTarget: drag.target != nil, shakeTrigger: drag.shakeTrigger)
                .position(point)
        }
    }
}

extension View {
    /// Drags a grid tile toward the displays past MOTION 7's 6pt; a shorter press stays the tile's click.
    /// `payload` is read when the drag starts; nil starts none.
    func libraryDragSource(
        _ drag: LibraryDragController, enabled: Bool, tileOrigin: (@MainActor () -> CGPoint)? = nil,
        payload: @escaping @MainActor () -> LibraryDragController.Payload?
    ) -> some View {
        modifier(LibraryDragSource(drag: drag, enabled: enabled, tileOrigin: tileOrigin, payload: payload))
    }
}

private struct LibraryDragSource: ViewModifier {
    let drag: LibraryDragController
    let enabled: Bool
    let tileOrigin: (@MainActor () -> CGPoint)?
    let payload: @MainActor () -> LibraryDragController.Payload?
    /// This view's gesture started the drag running now.
    @State private var isDragging = false

    func body(content: Content) -> some View {
        content
            // MOTION 7 asks for .3 under the ghost; the modal's preview dims to the same step.
            .opacity(isDragging && drag.payload != nil ? DesignTokens.Opacity.quietStroke : 1)
            // High priority: a drag that ends back on the tile must not also count as a click.
            .highPriorityGesture(gesture, including: enabled ? .all : .subviews)
            // Scrolled out of a lazy grid or unmounted with its page, the gesture never reports its end.
            .onDisappear {
                if isDragging {
                    isDragging = false
                    drag.cancel()
                }
            }
    }

    /// A finger pan stays the grid's scroll; only the mouse or trackpad button drags a tile.
    private var pointerDrag: DragGesture {
        tileOrigin == nil ? pointerDrag(in: .named(EditDeskCoordinateSpace.name)) : pointerDrag(in: .local)
    }

    private func pointerDrag(in dragSpace: some CoordinateSpaceProtocol) -> DragGesture {
        if #available(macOS 27, *) {
            DragGesture(minimumDistance: 6, coordinateSpace: dragSpace, inputKinds: .pointer)
        } else {
            DragGesture(minimumDistance: 6, coordinateSpace: dragSpace)
        }
    }

    private func deskPoint(_ location: CGPoint) -> CGPoint {
        guard let origin = tileOrigin?() else { return location }
        return CGPoint(x: origin.x + location.x, y: origin.y + location.y)
    }

    private var gesture: some Gesture {
        pointerDrag
            .onChanged { value in
                if isDragging {
                    drag.move(to: deskPoint(value.location))
                } else if let payload = payload() {
                    isDragging = true
                    drag.begin(payload, at: deskPoint(value.location), watchesEscape: true)
                }
            }
            .onEnded { value in
                guard isDragging else { return }
                isDragging = false
                drag.end(at: deskPoint(value.location))
            }
    }
}
