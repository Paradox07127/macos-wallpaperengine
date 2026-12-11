import AppKit
import SwiftUI

/// A native drag target only behind toolbar whitespace; SwiftUI controls above it keep their hits.
struct WindowDragRegion: NSViewRepresentable {
    func makeNSView(context _: Context) -> DragView {
        let view = DragView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_: DragView, context _: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                switch TitleBarDoubleClickAction(defaults: .standard) {
                case .zoom: window?.performZoom(nil)
                case .minimize: window?.performMiniaturize(nil)
                case .none: break
                }
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}

/// The system's "Double-click a window's title bar to" choice in Desktop & Dock.
enum TitleBarDoubleClickAction: Equatable {
    case zoom
    case minimize
    case none

    /// Fill has no public API, so it zooms like an unset choice.
    init(defaults: UserDefaults) {
        switch defaults.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": self = .minimize
        case "None": self = .none
        default: self = .zoom
        }
    }
}
