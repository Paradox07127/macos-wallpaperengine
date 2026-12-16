import AppKit
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

// MARK: - Monitor board

/// 800×600 with `referenceWidth` 0, so the geometry scale is exactly 1 and every
/// rect below is arithmetic on Apple's own cell pitch (194×206, inset 12/18).
private enum PointerBoard {
    static let size = CGSize(width: 800, height: 600)

    /// CPU, small (1×1) at normalized (0.5, 0.5).
    /// raw (400, 300, 194, 206) → render (412, 318, 170, 170).
    static let cpuRenderCenter = CGPoint(x: 497, y: 403)
    static let emptySpot = CGPoint(x: 700, y: 550)

    static func configuration(mouseInteractionEnabled: Bool = false) -> MonitorBoardConfiguration {
        var board = MonitorBoardConfiguration(widgets: [
            MonitorWidgetPlacement(kind: .cpu, size: .small, x: 0.5, y: 0.5),
        ])
        board.mouseInteractionEnabled = mouseInteractionEnabled
        return board
    }

    /// SwiftUI lays the board out y-down; the unflipped host view is y-up.
    static func local(_ boardPoint: CGPoint) -> NSPoint {
        NSPoint(x: boardPoint.x, y: size.height - boardPoint.y)
    }

    @MainActor
    static func makeHost(mouseInteractionEnabled: Bool = false) -> HostView {
        let host = HostView(
            frame: NSRect(origin: .zero, size: size),
            configuration: configuration(mouseInteractionEnabled: mouseInteractionEnabled)
        )
        // A superview so `hitTest` exercises its real coordinate conversion.
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.addSubview(host)
        return host
    }
}

@Suite("Monitor board pointer scope")
struct BoardPointerScopeTests {
    @MainActor
    @Test("opting in cannot capture an empty or entirely hidden desktop board")
    func emptyAndHiddenBoardsPassThrough() {
        var config = PointerBoard.configuration(mouseInteractionEnabled: true)
        config.widgets.removeAll()
        #expect(HostView.pointerScope(for: config, isEditing: false) == .none)
        let host = PointerBoard.makeHost(mouseInteractionEnabled: true)
        host.apply(configuration: config)
        #expect(!host.acceptsPointer(atLocalPoint: PointerBoard.local(PointerBoard.emptySpot)))
        config = PointerBoard.configuration(mouseInteractionEnabled: true)
        config.widgets[0].isHidden = true
        host.apply(configuration: config)
        #expect(host.pointerScope == .none)
        #expect(!host.acceptsPointer(atLocalPoint: PointerBoard.local(PointerBoard.cpuRenderCenter)))
    }

    @MainActor
    @Test("wallpaper controls take their own rect on a board that leaves the pointer to the wallpaper")
    func wallpaperControlsTakeOnlyTheirRect() {
        var config = PointerBoard.configuration()
        config.widgets.append(MonitorWidgetPlacement(kind: .wallpaperControl, size: .small, x: 0, y: 0))
        let host = PointerBoard.makeHost()
        host.apply(configuration: config)
        #expect(host.pointerScope == .widgetsOnly)
        #expect(host.acceptsPointer(atLocalPoint: PointerBoard.local(CGPoint(x: 97, y: 103))))
        #expect(!host.acceptsPointer(atLocalPoint: PointerBoard.local(PointerBoard.cpuRenderCenter)))
        #expect(!host.acceptsPointer(atLocalPoint: PointerBoard.local(PointerBoard.emptySpot)))
    }

    @MainActor
    @Test("the pointer marks the wallpaper control it rests on and clears when it leaves")
    func pointerMarksWallpaperControl() {
        var config = PointerBoard.configuration()
        let control = MonitorWidgetPlacement(kind: .wallpaperControl, size: .small, x: 0, y: 0)
        config.widgets.append(control)
        let host = PointerBoard.makeHost()
        host.apply(configuration: config)
        host.setPointer(atLocalPoint: PointerBoard.local(CGPoint(x: 97, y: 103)))
        #expect(host.interactionModel.pointerWidgetID == control.id)
        host.setPointer(atLocalPoint: PointerBoard.local(PointerBoard.cpuRenderCenter))
        #expect(host.interactionModel.pointerWidgetID == nil)
        host.setPointer(atLocalPoint: PointerBoard.local(CGPoint(x: 97, y: 103)))
        host.setPointer(atLocalPoint: nil)
        #expect(host.interactionModel.pointerWidgetID == nil)
    }

    @MainActor
    @Test("a wallpaper control on a display with no wallpaper draws nothing and leaves the desktop clickable")
    func unconfiguredWallpaperControlPassesThrough() {
        final class Controller: WallpaperControlling {
            var state: WallpaperControlState?
            func controlState(for _: CGDirectDisplayID) -> WallpaperControlState? { state }
            func perform(_: WallpaperControlAction, on _: CGDirectDisplayID) {}
        }
        var config = PointerBoard.configuration()
        config.widgets.append(MonitorWidgetPlacement(kind: .wallpaperControl, size: .small, x: 0, y: 0))
        let host = PointerBoard.makeHost()
        host.apply(configuration: config)
        let controller = Controller()
        host.setWallpaperControl(WallpaperControlLink(controller: controller, displayID: 1))
        let control = PointerBoard.local(CGPoint(x: 97, y: 103))
        #expect(!host.acceptsPointer(atLocalPoint: control))
        controller.state = .sample
        #expect(host.acceptsPointer(atLocalPoint: control))
    }
}

// MARK: - Music layer

@Suite("Music layer pointer gate")
struct MusicLayerPointerGateTests {
    private static let size = CGSize(width: 800, height: 600)
    /// Medium (3×1 cells) at the origin: raw (0, 0, 582, 206) → render
    /// (12, 18, 558, 170), so its centre is (291, 103) in board coordinates.
    private static let layerCenter = CGPoint(x: 291, y: 103)
    private static let outside = CGPoint(x: 700, y: 550)

    private static func local(_ boardPoint: CGPoint) -> NSPoint {
        NSPoint(x: boardPoint.x, y: size.height - boardPoint.y)
    }

    @MainActor
    private func makeHost(
        options: NowPlayingOptions = NowPlayingOptions(),
        phase: MonitorNowPlayingPhase? = .playing
    ) -> MusicHostView {
        let host = MusicHostView(
            frame: NSRect(origin: .zero, size: Self.size),
            configuration: MusicOverlayConfiguration(
                enabled: true, size: .medium, x: 0, y: 0, options: options.applied(to: [:])
            )
        )
        if let phase {
            var snapshot = MonitorSnapshot()
            snapshot.nowPlaying = MonitorNowPlayingState(
                phase: phase,
                title: phase.hasTrack ? "Weightless Horizon" : ""
            )
            host.push(snapshot)
        }
        let container = NSView(frame: NSRect(origin: .zero, size: Self.size))
        container.addSubview(host)
        return host
    }

    @MainActor
    @Test("the transport controls take the pointer, the rest of the display does not")
    func controlsTakeOnlyTheirOwnRect() {
        let host = makeHost()
        #expect(host.wantsPointer)
        #expect(host.acceptsPointer(atLocalPoint: Self.local(Self.layerCenter)))
        #expect(!host.acceptsPointer(atLocalPoint: Self.local(Self.outside)))
    }

    @MainActor
    @Test("a layer with nothing to draw holds no hit region")
    func noTrackReleasesThePointer() {
        for phase in [MonitorNowPlayingPhase.noPlayer, .awaitingFirstEvent] {
            let host = makeHost(phase: phase)
            #expect(!host.wantsPointer, "\(phase) draws nothing")
            #expect(!host.acceptsPointer(atLocalPoint: Self.local(Self.layerCenter)))
        }

        // Never pushed a snapshot at all: same answer, no crash.
        let silent = makeHost(phase: nil)
        #expect(!silent.acceptsPointer(atLocalPoint: Self.local(Self.layerCenter)))

        // A paused track is still on screen and still controllable.
        let paused = makeHost(phase: .paused)
        #expect(paused.acceptsPointer(atLocalPoint: Self.local(Self.layerCenter)))
    }

    @MainActor
    @Test("moving the layer moves its hit region with it")
    func hitRegionFollowsTheConfiguration() {
        let host = makeHost()
        #expect(host.acceptsPointer(atLocalPoint: Self.local(Self.layerCenter)))

        host.apply(configuration: MusicOverlayConfiguration(
            enabled: true, size: .medium, x: 0.5, y: 0.5
        ))
        #expect(!host.acceptsPointer(atLocalPoint: Self.local(Self.layerCenter)))
        #expect(host.acceptsPointer(atLocalPoint: Self.local(CGPoint(x: 400 + 291, y: 300 + 103))))
    }
}
