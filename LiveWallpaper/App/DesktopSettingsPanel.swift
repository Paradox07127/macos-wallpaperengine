import AppKit
import LiveWallpaperCore
import SwiftUI

@MainActor
final class DesktopSettingsPanel {
    static let shared = DesktopSettingsPanel()

    private var window: PanelWindow?
    private var screenID: CGDirectDisplayID?
    private var dragStart: (mouse: NSPoint, top: NSPoint)?
    private var screenObserver: NSObjectProtocol?

    var isOpen: Bool { window != nil }

    func show(for screen: Screen, manager: ScreenManager, anchor: CGRect) {
        let wasShowingThisScreen = window != nil && screenID == screen.id
        close()
        guard !wasShowingThisScreen else { return }
        let width = DesignTokens.Inspector.defaultWidth
        let margin = WallpaperOptionsPanelMode.margin
        let visible = screen.nsScreen.visibleFrame
        let maxHeight = max(0, visible.height - 2 * margin)
        let root = WallpaperOptionsPanelChrome(
            title: Text(verbatim: screen.name), width: width, maxHeight: maxHeight,
            move: DragGesture(minimumDistance: 2).onChanged { [weak self] _ in self?.drag() }.onEnded { [weak self] _ in self?.dragStart = nil },
            isDragging: false
        ) {
            GlassIconButton("xmark", size: .regular) { [weak self] in self?.close() }
                .help(Text("Close"))
                .accessibilityLabel(Text("Close"))
        } content: {
            DisplaySettingsView(screen: screen, width: width)
        }
        .environment(manager)
        .environment(\.featureCatalog, manager.featureCatalog)
        .appLanguageScoped(defaults: .appScoped())

        let host = NSHostingController(rootView: root)
        host.sizingOptions = [.preferredContentSize]
        let window = PanelWindow(contentViewController: host)
        window.onDismiss = { [weak self] in self?.close() }
        let size = host.view.fittingSize
        let bounds = CGRect(
            x: visible.minX - screen.frame.minX, y: screen.frame.maxY - visible.maxY,
            width: visible.width, height: visible.height
        ).insetBy(dx: margin, dy: margin)
        let origin = WallpaperOptionsPanelPlacement.origin(beside: anchor, panel: size, in: bounds)
        window.limits = visible.insetBy(dx: margin, dy: margin)
        window.pinnedTop = NSPoint(x: screen.frame.minX + origin.x, y: screen.frame.maxY - origin.y)
        window.setContentSize(size)
        self.window = window
        screenID = screen.id
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        dragStart = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        guard let window else { return }
        self.window = nil
        screenID = nil
        window.onDismiss = nil
        window.orderOut(nil)
        window.contentViewController = nil
    }

    private func drag() {
        guard let window, let pinned = window.pinnedTop else { return }
        let start = dragStart ?? (NSEvent.mouseLocation, pinned)
        dragStart = start
        let mouse = NSEvent.mouseLocation
        window.pinnedTop = NSPoint(x: start.top.x + mouse.x - start.mouse.x, y: start.top.y + mouse.y - start.mouse.y)
        window.setFrame(window.frame, display: true)
    }
}

private final class PanelWindow: NSPanel {
    var onDismiss: (() -> Void)?
    var pinnedTop: NSPoint?
    var limits: NSRect?
    private var mouseUpMonitor: Any?

    init(contentViewController: NSViewController) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        self.contentViewController = contentViewController
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        isRestorable = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var frame = frameRect
        if abs(frame.width - self.frame.width) < 1, abs(frame.height - self.frame.height) < 1 {
            frame.size = self.frame.size
        }
        if let pinnedTop {
            frame.origin = NSPoint(x: pinnedTop.x, y: pinnedTop.y - frame.height)
        }
        if let limits {
            frame.origin.x = min(max(frame.minX, limits.minX), limits.maxX - frame.width)
            frame.origin.y = max(min(frame.minY, limits.maxY - frame.height), limits.minY)
            pinnedTop = NSPoint(x: frame.minX, y: frame.maxY)
        }
        guard frame != self.frame else { return }
        super.setFrame(frame, display: flag)
    }

    override func resignKey() {
        super.resignKey()
        Task { @MainActor [weak self] in
            guard let self, !isKeyWindow, NSApp.keyWindow?.parent !== self, NSApp.modalWindow == nil,
                  !(NSApp.keyWindow is NSColorPanel), !(NSApp.keyWindow is NSSavePanel) else { return }
            guard NSApp.keyWindow is OverlayWindow, NSEvent.pressedMouseButtons & 1 != 0, mouseUpMonitor == nil else {
                onDismiss?()
                return
            }
            mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [self] event in
                MainActor.assumeIsolated {
                    if let mouseUpMonitor {
                        NSEvent.removeMonitor(mouseUpMonitor)
                        self.mouseUpMonitor = nil
                    }
                    Task { @MainActor [weak self] in
                        guard let self, !isKeyWindow else { return }
                        onDismiss?()
                    }
                }
                return event
            }
        }
    }

    override func cancelOperation(_: Any?) {
        onDismiss?()
    }
}
