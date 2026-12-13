import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("Playlist crate context menu in a window", .serialized)
@MainActor
struct PlaylistCrateContextMenuTests {
    private static let size = CGSize(width: 1000, height: 560)

    private static func record(_ id: String) -> PlaylistCrate.Record {
        PlaylistCrate.Record(id: id, title: id, image: nil)
    }

    private static func onWindow(_ canvasPoint: CGPoint) -> CGPoint {
        let canvas = PlaylistCrate.canvas
        let scale = min(1, size.width / canvas.width, size.height / canvas.height)
        return CGPoint(
            x: (size.width - canvas.width * scale) / 2 + (canvasPoint.x - canvas.minX) * scale,
            y: (size.height - canvas.height * scale) / 2 + (canvasPoint.y - canvas.minY) * scale
        )
    }

    @Test("A right click on a plain card with a context menu finds that menu")
    func plainCardHasMenu() async {
        let window = MenuWindow(size: Self.size, content: PlainCard(size: Self.size))
        defer { window.close() }
        let menu = await window.menuEnabledStates(at: CGPoint(x: Self.size.width / 2, y: Self.size.height / 2))
        #expect(menu == [true], "no context menu under the plain card")
    }

    @Test("A right click on the only record finds its menu, with both moves off")
    func centredRecordHasMenu() async {
        let only = Self.record("only")
        let window = MenuWindow(size: Self.size, content: CrateHost(records: [only], currentID: only.id))
        defer { window.close() }
        let menu = await window.menuEnabledStates(at: Self.onWindow(PlaylistCrate.slot(0).center))
        #expect(menu == [true, false, false, true], "the menu under the record was \(String(describing: menu))")
    }

    @Test("A right click on each of two records finds the menu of the record under the pointer")
    func eachRecordHasItsOwnMenu() async {
        let records = ["first", "second"].map(Self.record)
        let window = MenuWindow(size: Self.size, content: CrateHost(records: records, currentID: records[1].id))
        defer { window.close() }
        let played = await window.menuEnabledStates(at: Self.onWindow(PlaylistCrate.slot(-1).center))
        #expect(played == [true, false, true, true], "the menu under the played record was \(String(describing: played))")
        let centred = await window.menuEnabledStates(at: Self.onWindow(PlaylistCrate.slot(0).center))
        #expect(centred == [true, true, false, true], "the menu under the centred record was \(String(describing: centred))")
    }
}

private struct PlainCard: View {
    let size: CGSize

    var body: some View {
        Button {} label: {
            Color.blue.frame(width: PlaylistCrate.cardSize.width, height: PlaylistCrate.cardSize.height)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {} label: { Text(verbatim: "Probe") }
        }
        .frame(width: size.width, height: size.height)
    }
}

private struct CrateHost: View {
    let records: [PlaylistCrate.Record]
    let currentID: PlaylistCrate.Record.ID
    @State private var selectedID: PlaylistCrate.Record.ID?

    var body: some View {
        PlaylistCrate(
            records: records, currentID: currentID, selectedID: $selectedID,
            onMove: { _, _ in }, onStep: { _, _ in }, onRemove: { _ in }, onPreview: { _ in }, onAdd: {},
            badge: { _ in AnyView(EmptyView()) }
        )
    }
}

@MainActor
private final class MenuWindow {
    let window: NSWindow
    private let size: CGSize

    init(size: CGSize, content: some View) {
        self.size = size
        window = ParkedTestWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
        window.parkOffScreen()
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    func menuEnabledStates(at point: CGPoint) async -> [Bool]? {
        try? await Task.sleep(for: .milliseconds(200))
        guard let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: point.x, y: size.height - point.y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ) else {
            Issue.record("could not build a right mouse down")
            return nil
        }
        return window.contentView?.menu(for: event).map { menu in
            menu.items.filter { !$0.isSeparatorItem }.map(\.isEnabled)
        }
    }
}
