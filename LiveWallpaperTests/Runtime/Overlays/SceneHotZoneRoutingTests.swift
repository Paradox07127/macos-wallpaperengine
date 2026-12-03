#if !LITE_BUILD
import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Metal
import Testing

@MainActor
@Suite("Scene hot-zone routing", .serialized, .timeLimit(.minutes(1)))
struct SceneHotZoneRoutingTests {
    private func event(_ kind: SceneHotZoneEvent.Kind, _ x: CGFloat, _ y: CGFloat) -> SceneHotZoneEvent {
        SceneHotZoneEvent(kind: kind, screenLocation: CGPoint(x: x, y: y), timestamp: 1)
    }

    @Test("Scene cleanup stops the surface pointer publisher")
    func cleanupStopsPointerPublisher() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let surface = WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        let window = VideoWallpaperWindow(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        window.contentView = surface.mtkView
        let actor = WPEDisplayRenderActor(backing: .main)
        surface.attach(client: WPERenderSurfaceClientShim(renderActor: actor, backing: .main))
        let session = SceneWallpaperSession(window: window, renderActor: actor, surface: surface)
        let geometry = WPEPointerPublisher.geometry(of: surface.mtkView)
        try #require(geometry != .none)
        let center = CGPoint(x: geometry.viewFrameInScreen.midX, y: geometry.viewFrameInScreen.midY)

        session.cleanup()

        var republished = true
        for _ in 0 ..< 100 {
            surface.mailbox.publishGeometry(.none)
            NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: window)
            try await Task.sleep(for: .milliseconds(20))
            republished = surface.mailbox.sample(screenLocation: center).isInsideView
            if !republished {
                break
            }
        }
        #expect(!republished, "a torn-down scene would keep its geometry observers and mouse monitors")
    }

    @Test("A press dragged past the threshold releases as one dragged gesture")
    func dragPastThreshold() {
        var router = SceneHotZoneRouter()
        let down = router.pointerFrame(for: event(.down, 50, 50), uv: SIMD2(0.1, 0.1))
        let dragged = router.pointerFrame(for: event(.dragged, 60, 50), uv: SIMD2(0.2, 0.1))
        let up = router.pointerFrame(for: event(.up, 60, 50), uv: SIMD2(0.2, 0.1))

        #expect(down.isDown && down.gesture != 0 && !down.dragged)
        #expect(down.clickPosition == SIMD2(0.1, 0.1))
        #expect(dragged.isDown && dragged.dragged)
        #expect(!up.isDown)
        #expect(up.gesture == down.gesture)
        #expect(up.dragged, "the scene would synthesize a click for a drag")
        #expect(up.position == SIMD2(0.2, 0.1))
    }

    private func sceneView() -> WPEInteractiveMTKView {
        WPEInteractiveMTKView(frame: CGRect(x: 0, y: 0, width: 200, height: 100), device: nil)
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 1,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    @Test("Turning Interaction off mid-press releases the scene's button for a mouse and a touch")
    func sceneViewInteractionOffReleasesPress() throws {
        let mouseView = sceneView()
        let touchView = sceneView()
        var mouseFrames: [WPEPointerFrame] = []
        var touchFrames: [WPEPointerFrame] = []
        mouseView.onPointerFrameChange = { mouseFrames.append($0) }
        touchView.onPointerFrameChange = { touchFrames.append($0) }
        mouseView.clickCaptureEnabled = true
        touchView.clickCaptureEnabled = true

        try mouseView.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 50, y: 25)))
        touchView.touchPan(.began, atWindowLocation: CGPoint(x: 50, y: 25))
        mouseView.clickCaptureEnabled = false
        touchView.clickCaptureEnabled = false

        for (view, frames) in [(mouseView, mouseFrames), (touchView, touchFrames)] {
            #expect(!view.pointerFrame.isDown, "the scene would keep the button held after Interaction turned off")
            #expect(frames.map(\.isDown) == [true, false], "the scene would never hear the release")
            #expect(frames.last?.gesture == frames.first?.gesture && frames.last?.position == SIMD2(0.25, 0.75))
        }
    }
}
#endif
