import AppKit
import SwiftUI

struct LibraryScrollBridge: NSViewRepresentable {
    let stage: EditDeskStageModel
    let preview: LibraryGridPreview

    func makeNSView(context _: Context) -> Anchor {
        Anchor(frame: .zero)
    }

    func updateNSView(_ view: Anchor, context _: Context) {
        view.tracker.bind(stage: stage, preview: preview, scroll: view.enclosingScrollView)
    }

    static func dismantleNSView(_ view: Anchor, coordinator _: ()) {
        view.tracker.detach()
    }

    final class Anchor: NSView {
        let tracker = LibraryScrollTracker()

        override func hitTest(_: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tracker.observe(window == nil ? nil : enclosingScrollView)
        }
    }
}

@MainActor final class LibraryScrollTracker: NSObject {
    private weak var scroll: NSScrollView?
    private weak var stage: EditDeskStageModel?
    private weak var preview: LibraryGridPreview?

    func bind(stage: EditDeskStageModel, preview: LibraryGridPreview, scroll: NSScrollView?) {
        if self.stage !== stage || self.preview !== preview {
            detach()
            self.stage = stage
            self.preview = preview
        }
        observe(scroll)
    }

    func observe(_ scroll: NSScrollView?) {
        guard self.scroll !== scroll else { return }
        detach()
        guard let scroll, let stage else { return }
        self.scroll = scroll
        stage.gridScrollTracker = self
        endScroll()
        let center = NotificationCenter.default
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(trackOffset), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(beginScroll), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        center.addObserver(self, selector: #selector(endScroll), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        trackOffset()
    }

    func detach() {
        if let scroll {
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            center.removeObserver(self, name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            center.removeObserver(self, name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }
        if stage?.gridScrollTracker === self {
            endScroll()
            stage?.gridScrollTracker = nil
        }
        scroll = nil
    }

    @objc private func trackOffset() {
        guard let scroll, let stage, stage.gridScrollTracker === self else { return }
        let clip = scroll.contentView
        stage.gridScrollOffset = max(0, clip.bounds.minY + clip.contentInsets.top)
    }

    @objc private func beginScroll() {
        if stage?.gridScrollTracker === self, preview?.isScrolling == false { preview?.isScrolling = true }
    }

    @objc private func endScroll() {
        if stage?.gridScrollTracker === self, preview?.isScrolling == true { preview?.isScrolling = false }
    }
}
