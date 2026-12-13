#if DEBUG
import AppKit
import LiveWallpaperCore
import Observation

final class LibraryNativeCard: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("Loomscreen.NativeCard")

    struct Content {
        let thumbnail: LibraryGridTile.Thumbnail?
        let cache: ShelfThumbnailCache
        let badges: LibraryCardBadges
        let preview: LibraryGridPreview
        let drag: LibraryDragController
        let payload: @MainActor () -> LibraryDragController.Payload?
        let menu: @MainActor () -> [[StageMenuItem]]
        let probe: @MainActor () async -> Void
        let activate: @MainActor (Bool) -> Void
    }

    private let card = CardView()
    private var imageTask: Task<Void, Never>?
    private var metadataTask: Task<Void, Never>?
    private var source: LibraryItem.Source?
    private var request: LibraryGridTile.Thumbnail?

    override func loadView() {
        card.owner = self
        view = card
    }

    private func moveFocus(key: UInt16) {
        guard let grid = collectionView, let path = grid.indexPath(for: self),
              let layout = grid.collectionViewLayout as? LibraryCollectionLayout else { return }
        let stride = layout.columns
        let delta = switch key {
        case 123: -1
        case 124: 1
        case 125: stride
        default: -stride
        }
        let next = path.item + delta
        guard next >= 0, next < grid.numberOfItems(inSection: path.section) else { return }
        let destination = IndexPath(item: next, section: path.section)
        guard let frame = layout.layoutAttributesForItem(at: destination)?.frame else { return }
        // Grown by the bands under the bars, so the card lands where it can be seen and clicked.
        grid.scrollToVisible(CGRect(
            x: frame.minX, y: frame.minY - layout.top, width: frame.width, height: frame.height + layout.top + layout.bottom
        ))
        grid.layoutSubtreeIfNeeded()
        if let target = grid.item(at: destination)?.view {
            grid.window?.makeFirstResponder(target)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        metadataTask?.cancel()
        imageTask = nil
        metadataTask = nil
        request = nil
        source = nil
        card.reset()
    }

    func configure(item: LibraryItem, content: Content) {
        card.configure(item: item, content: content)
        if source != item.source {
            source = item.source
            metadataTask?.cancel()
            metadataTask = Task { [probe = content.probe] in await probe() }
        }
        guard request != content.thumbnail else { return }
        imageTask?.cancel()
        request = content.thumbnail
        guard let thumbnail = request else {
            card.showPoster(nil)
            return
        }
        let cache = content.cache
        if let hit = cache.cached(thumbnail.request, pixelSize: thumbnail.pixelSize, scale: thumbnail.scale) {
            card.showPoster(hit)
            return
        }
        card.showPoster(HomePage.gridImage(thumbnail, in: cache))
        imageTask = Task { [weak self] in
            guard !Task.isCancelled,
                  let image = await cache.image(thumbnail.request, pixelSize: thumbnail.pixelSize, scale: thumbnail.scale),
                  !Task.isCancelled, let self, request == thumbnail else { return }
            card.showPoster(image)
        }
    }

    private final class CardView: NSView {
        weak var owner: LibraryNativeCard?
        let poster = CALayer()
        let shade = CAGradientLayer()
        let title = CATextLayer()
        let status = CATextLayer()
        let badge = CATextLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            let surface = CALayer()
            layer = surface
            surface.masksToBounds = true
            surface.cornerRadius = DesignTokens.Corner.lg
            surface.cornerCurve = .continuous
            surface.backgroundColor = NSColor.darkGray.cgColor
            poster.contentsGravity = .resizeAspectFill
            shade.colors = [NSColor.black.withAlphaComponent(0.8).cgColor, NSColor.clear.cgColor]
            for text in [title, status, badge] {
                text.foregroundColor = NSColor.white.cgColor
                text.truncationMode = .end
                text.fontSize = text === title ? 13 : 11
                text.font = NSFont.systemFont(ofSize: text.fontSize, weight: .medium)
            }
            status.foregroundColor = NSColor.systemYellow.cgColor
            badge.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
            badge.cornerRadius = 5
            badge.alignmentMode = .center
            for child in [poster, shade, title, status, badge] {
                child.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "string": NSNull()]
                surface.addSublayer(child)
            }
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: String(localized: "Apply", bundle: .appLanguage)) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.canActivate, let content = self.content else { return false }
                        content.activate(true)
                        return true
                    }
                },
            ])
            addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
            let drag = NSPanGestureRecognizer(target: self, action: #selector(pan(_:)))
            drag.buttonMask = 1
            addGestureRecognizer(drag)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            poster.frame = bounds
            shade.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height * 0.55)
            let width = max(0, bounds.width - 16)
            title.frame = CGRect(x: 8, y: status.isHidden ? 7 : 23, width: width, height: 18)
            status.frame = CGRect(x: 8, y: 7, width: width, height: 15)
            badge.frame = CGRect(x: 8, y: bounds.height - 26, width: min(68, width), height: 17)
            for text in [title, status, badge] {
                text.contentsScale = window?.backingScaleFactor ?? 2
            }
        }

        func configure(item: LibraryItem, content: Content) {
            let changed = rowID != item.id || self.content?.thumbnail != content.thumbnail
                || self.content?.preview !== content.preview || self.content?.drag !== content.drag
            if changed { stopInteraction() }
            rowID = item.id
            self.content = content
            let name = item.title.translatedWallpaperName
            title.string = name
            let detail = item.statusBadge
            status.string = detail
            status.isHidden = detail == nil
            let nextMarks = [
                content.badges.nowPlaying == nil ? "" : "▶",
                content.badges.needsUpdate ? "↻" : "",
            ].filter { !$0.isEmpty }
            if changed || marks != nextMarks {
                marks = nextMarks
                observe()
            }
            // Ending the interaction ended the hover too, and a pointer that stays put sends no new mouseEntered.
            if changed, pointerInside {
                scheduleHover()
            }
            setAccessibilityLabel(content.badges.accessibilityLabel(title: name, kind: item.kind))
            setAccessibilityValue(detail)
            needsLayout = true
        }

        private var rowID: String?
        private var content: Content?
        private var hoverTask: Task<Void, Never>?
        private var playback: Task<Void, Never>?
        private var observation = 0
        private var tracking: NSTrackingArea?
        private var dragging = false
        private var still: CGImage?
        private var displayingFrame = false
        private var visible = false
        private var pointerInside = false
        private var marks: [String] = []

        /// Activation and quick apply wait out a drag: the drag's own drop decides what happens.
        private var canActivate: Bool {
            visible && !dragging && content?.drag.payload == nil
        }

        func showPoster(_ image: CGImage?) {
            still = image
            if !displayingFrame { poster.contents = image }
        }

        func reset() {
            stopInteraction()
            pointerInside = false
            rowID = nil
            content = nil
            showPoster(nil)
        }

        private func stopInteraction() {
            observation &+= 1
            visible = false
            leave()
            stopPlayback()
            if dragging {
                content?.drag.cancel()
                dragging = false
            }
            alphaValue = 1
        }

        private func stopPlayback() {
            playback?.cancel()
            playback = nil
            displayingFrame = false
            poster.contents = still
        }

        private func observe() {
            guard window != nil, let rowID, let content else { return }
            visible = true
            observation &+= 1
            let generation = observation
            withObservationTracking {
                let bookmarked = LibraryBookmarkStore.shared.contains(rowID)
                let text = (marks + (bookmarked ? ["★"] : [])).joined(separator: "  ")
                if badge.string as? String != text {
                    badge.string = text
                    badge.isHidden = text.isEmpty
                }
                let dim = content.drag.payload?.item?.id == rowID
                alphaValue = dim ? DesignTokens.Opacity.quietStroke : 1
                let origin = content.thumbnail?.request.scenePreviewOrigin
                let gif = ShelfPreviewPlayback.displaysGIF(showsPicture: true, previewOrigin: origin)
                if content.preview.plays(rowID, displaysGIF: gif), let thumbnail = content.thumbnail {
                    if playback == nil {
                        playback = Task { [weak self, preview = content.preview] in
                            await preview.animate(thumbnail) { [weak self] frame in
                                self?.displayingFrame = true
                                self?.poster.contents = frame
                            }
                        }
                    }
                } else if playback != nil {
                    stopPlayback()
                }
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard self?.observation == generation else { return }
                    self?.observe()
                }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                stopInteraction()
                pointerInside = false
            } else if !visible {
                observe()
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited], owner: self)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with _: NSEvent) {
            pointerInside = true
            scheduleHover()
        }

        private func scheduleHover() {
            hoverTask?.cancel()
            hoverTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self, visible, let rowID else { return }
                content?.preview.settle(rowID, hovering: true)
            }
        }

        private func leave() {
            hoverTask?.cancel()
            hoverTask = nil
            if let rowID { content?.preview.settle(rowID, hovering: false) }
        }

        override func mouseExited(with _: NSEvent) {
            pointerInside = false
            leave()
        }

        override func menu(for _: NSEvent) -> NSMenu? {
            guard let content else { return nil }
            let sections = StageMenuItem.visible(content.menu())
            return sections.isEmpty ? nil : StageContextMenu(sections: sections)
        }

        @objc private func pan(_ sender: NSPanGestureRecognizer) {
            guard let content, let root = window?.contentView else { return }
            let location = sender.location(in: root)
            let point = CGPoint(x: location.x, y: root.isFlipped ? location.y : root.bounds.maxY - location.y)
            switch sender.state {
            case .began, .changed:
                if dragging {
                    content.drag.move(to: point)
                } else if let payload = content.payload() {
                    dragging = true
                    content.drag.begin(payload, at: point, watchesEscape: true)
                }
            case .ended:
                guard dragging else { return }
                dragging = false
                content.drag.end(at: point)
            case .cancelled, .failed:
                if dragging { content.drag.cancel() }
                dragging = false
            default: break
            }
        }

        override var acceptsFirstResponder: Bool { true }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            layer?.borderColor = NSColor.keyboardFocusIndicatorColor.cgColor
            layer?.borderWidth = 2
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            layer?.borderWidth = 0
            return true
        }

        override func keyDown(with event: NSEvent) {
            let flags = event.modifierFlags.intersection([.option, .command, .control, .shift])
            if flags.isEmpty, (123 ... 126).contains(event.keyCode) {
                owner?.moveFocus(key: event.keyCode)
                return
            }
            guard [36, 49, 76].contains(event.keyCode), flags.isEmpty || flags == .option, let content else {
                super.keyDown(with: event)
                return
            }
            if !event.isARepeat, canActivate { content.activate(flags == .option) }
        }

        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

        @objc private func clicked() {
            window?.makeFirstResponder(self)
            guard canActivate else { return }
            let event = NSApp.currentEvent
            content?.activate(event?.type == .leftMouseUp && event?.modifierFlags.contains(.option) == true)
        }

        override func accessibilityPerformPress() -> Bool {
            guard canActivate, let content else { return false }
            content.activate(false)
            return true
        }
    }
}
#endif
