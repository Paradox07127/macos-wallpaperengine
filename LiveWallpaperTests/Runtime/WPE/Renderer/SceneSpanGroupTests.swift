#if !LITE_BUILD
import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import LiveWallpaperProWPE
import Metal
import Testing

@MainActor
@Suite("Scene span group membership", .serialized, .timeLimit(.minutes(1)))
struct SceneSpanGroupTests {
    static func makeOwner() throws -> (SceneWallpaperSession, WPEDisplayRenderActor) {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let surface = WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        let actor = WPEDisplayRenderActor(backing: .renderThread)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 64, height: 64), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return (SceneWallpaperSession(window: window, renderActor: actor, surface: surface), actor)
    }

    private static let descriptor = SceneDescriptor(workshopID: "span-group-\(UUID().uuidString)", cacheRelativePath: "wpe-cache/span-group",
                                                    entryFile: "scene.json", capabilityTier: .imageOnly)

    private static func configuration(for screen: Screen) -> ScreenConfiguration {
        ScreenConfiguration(screenID: screen.id, wallpaper: .scene(descriptor))
    }

    @Test("A joining display re-lays out the members that were already presenting", .enabled(if: NSScreen.screens.count >= 2))
    func joinUpdatesSurvivorLayout() throws {
        let (owner, _) = try Self.makeOwner()
        defer { owner.cleanup() }
        let screens = NSScreen.screens.prefix(2).map(Screen.init(nsScreen:))
        let group = SceneSpanWallpaperGroup(id: UUID(), descriptor: Self.descriptor, owner: owner, frames: WPESceneSpanFrames(),
                                            density: 1, displayFrames: [screens[0].id: screens[0].frame])
        let survivor = try group.makeMember(for: screens[0], configuration: Self.configuration(for: screens[0]))
        defer { survivor.cleanup() }
        let joined = try group.makeMember(for: screens[1], configuration: Self.configuration(for: screens[1]))
        defer { joined.cleanup() }

        let canvas = screens[0].frame.union(screens[1].frame)
        #expect(joined.presentation.canvasFrame == canvas)
        #expect(survivor.presentation.canvasFrame == canvas, "The survivor would keep slicing the one-display canvas")
    }

    @Test("A discarded candidate hands the display back to the member it was going to replace")
    func discardedCandidateRestoresInstalledMember() throws {
        let (owner, _) = try Self.makeOwner()
        defer { owner.cleanup() }
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let group = SceneSpanWallpaperGroup(id: UUID(), descriptor: Self.descriptor, owner: owner, frames: WPESceneSpanFrames(),
                                            density: 1, displayFrames: [screen.id: screen.frame])
        var emptied = 0
        group.onEmpty = { emptied += 1 }
        let installed = try group.makeMember(for: screen, configuration: Self.configuration(for: screen))
        let candidate = try group.makeMember(for: screen, configuration: Self.configuration(for: screen))

        candidate.cleanup()
        #expect(emptied == 0, "Discarding the candidate would tear down the runtime the installed member still shows")
        #expect(group.canvasFrame == screen.frame)

        installed.cleanup()
        #expect(emptied == 1)
    }

    @Test("The hidden owner eases to a hold only when every reason suspending its members allows a ramp")
    func ownerRampFollowsMemberSuspendReasons() throws {
        let (owner, _) = try Self.makeOwner()
        defer { owner.cleanup() }
        let member = try Self.makeStandInMember(owner: owner)
        defer { member.cleanup() }
        let machine = WallpaperPlaybackStateMachine()
        machine.policyChanged(WallpaperPolicyDecision(profile: .suspended, suspendReasons: [.applicationRule]))
        member.adoptPlaybackStateMachine(machine)
        member.applyPerformanceProfile(.suspended)
        #expect(SceneWallpaperSession.pauseRampsDown(owner.playbackMachine.outputs.suspendReasons),
                "an application-rule pause on the span would stop the shared scene at once")

        machine.policyChanged(WallpaperPolicyDecision(profile: .suspended, suspendReasons: [.applicationRule, .thermal]))
        member.applyPerformanceProfile(.suspended)
        #expect(!SceneWallpaperSession.pauseRampsDown(owner.playbackMachine.outputs.suspendReasons),
                "a thermal pause on the span would still ease the shared scene")
    }

    @Test("A zone straddling two clip rects splits into one panel per rect; nil leaves it whole")
    func clippedHotZoneRectsSplitAcrossClips() {
        let zone = CGRect(x: 80, y: 10, width: 40, height: 20)
        let clips = [CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 100, y: 0, width: 100, height: 100)]
        #expect(SceneWallpaperSession.clippedHotZoneRects([zone], to: clips)
            == [CGRect(x: 80, y: 10, width: 20, height: 20), CGRect(x: 100, y: 10, width: 20, height: 20)])
        #expect(SceneWallpaperSession.clippedHotZoneRects([zone], to: [clips[1]]) == [CGRect(x: 100, y: 10, width: 20, height: 20)])
        #expect(SceneWallpaperSession.clippedHotZoneRects([zone], to: nil) == [zone])
        #expect(SceneWallpaperSession.clippedHotZoneRects([zone], to: []).isEmpty)
    }

    /// Canvas (0,0,200,200): a non-member stand-in display (0,0,100,200) plus the member at (100,0,100,100).
    private static func makeStandInMember(owner: SceneWallpaperSession) throws -> SceneSpanWallpaperSession {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let group = SceneSpanWallpaperGroup(id: UUID(), descriptor: Self.descriptor, owner: owner, frames: WPESceneSpanFrames(),
                                            density: 1, displayFrames: [screen.id &+ 1: CGRect(x: 0, y: 0, width: 100, height: 200)])
        let member = try group.makeMember(for: screen, configuration: Self.configuration(for: screen))
        member.updateFrame(to: CGRect(x: 100, y: 0, width: 100, height: 100))
        try #require(group.canvasFrame == CGRect(x: 0, y: 0, width: 200, height: 200))
        return member
    }

    private static func takeEdges(_ mailbox: WPEPointerMailbox) -> [WPEPointerMailbox.ButtonEdge] {
        mailbox.takeButtonEvents(through: mailbox.read().buttonCursor).edges
    }

    @Test("A desktop release on a non-member display maps to its canvas UV and reads as outside")
    func releaseOffMemberMapsToCanvas() throws {
        let (owner, _) = try Self.makeOwner()
        defer { owner.cleanup() }
        let member = try Self.makeStandInMember(owner: owner)
        defer { member.cleanup() }
        member.setClickCaptureEnabled(true)

        member.publishDesktopButton(location: CGPoint(x: 150, y: 50), pressLocation: CGPoint(x: 150, y: 50),
                                    isDown: true, gesture: 4, dragged: false)
        member.publishDesktopButton(location: CGPoint(x: 50, y: 100), pressLocation: CGPoint(x: 150, y: 50),
                                    isDown: false, gesture: 4, dragged: true)
        let edges = Self.takeEdges(owner.spanSurface.mailbox)
        #expect(edges.map(\.isInsideView) == [true, false])
        #expect(edges.last?.frame.position == SIMD2(0.25, 0.5))
        #expect(edges.last?.frame.clickPosition == SIMD2(0.75, 0.75))
    }

    @Test("A member joining a failed shared runtime reloads it instead of inheriting the old error")
    func joiningFailedRuntimeRetriesLoad() async throws {
        let (owner, actor) = try Self.makeOwner()
        let fixture = try ParityLifecycleFixture.make()
        defer { fixture.cleanup(); owner.cleanup() }
        let surface = owner.spanSurface
        owner.wallpaperWindow?.contentView = surface.mtkView
        surface.attach(client: WPERenderSurfaceClientShim(renderActor: actor, backing: .renderThread))

        let frames = WPESceneSpanFrames()
        let scene = fixture.root.appendingPathComponent("scene.json")
        let parked = fixture.root.appendingPathComponent("scene.parked")
        try FileManager.default.moveItem(at: scene, to: parked)
        owner.startAdoptingParityScene(fixture.inputs(surface: surface, actor: actor, frames: frames))
        for _ in 0 ..< 500 where owner.loadError == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(owner.loadError != nil)
        try FileManager.default.moveItem(at: parked, to: scene)

        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let group = SceneSpanWallpaperGroup(id: UUID(), descriptor: fixture.descriptor, owner: owner,
                                            frames: frames, density: 1, displayFrames: [screen.id: screen.frame])
        let member = try group.makeMember(for: screen, configuration: ScreenConfiguration(screenID: screen.id, wallpaper: .scene(fixture.descriptor)))
        defer { member.cleanup() }
        let rendering = Task {
            while !Task.isCancelled {
                await actor.renderFrame()
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        defer { rendering.cancel() }

        let result = await member.prepareForDisplay(timeout: .seconds(5))
        #expect(result == .ready)
        #expect(owner.loadError == nil)
    }
}
#endif
