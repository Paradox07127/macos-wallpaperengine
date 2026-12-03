#if !LITE_BUILD
import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Metal
import Testing

@MainActor
@Suite("Scene mirror groups", .serialized, .timeLimit(.minutes(1)))
struct SceneMirrorGroupTests {
    private static let descriptor = SceneDescriptor(workshopID: "mirror-group-\(UUID().uuidString)", cacheRelativePath: "wpe-cache/mirror-group",
                                                    entryFile: "scene.json", capabilityTier: .imageOnly)

    private static func candidate(_ id: CGDirectDisplayID, frame: CGRect, density: CGFloat = 2) -> SceneMirrorCandidate {
        SceneMirrorCandidate(screenID: id, descriptor: descriptor, fitMode: .aspectFill, mouseInteraction: true, clickCapture: false,
                             deviceRegistryID: 7, frame: frame, density: density, wantsHDR: false)
    }

    /// Same 16:9 shape at two resolutions.
    private static let left = candidate(1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    private static let right = candidate(2, frame: CGRect(x: 1920, y: 0, width: 2560, height: 1440))

    private static func plan(_ candidate: SceneMirrorCandidate, with peer: SceneMirrorCandidate, enabled: Bool = true,
                             groups: [(id: UUID, lead: SceneMirrorCandidate, density: CGFloat)] = []) -> SceneMirrorPlan {
        ScreenManager.sceneMirrorPlan(for: candidate, peers: [candidate, peer], groups: groups, enabled: enabled)
    }

    @Test("Two screens showing the same scene with mirroring on share one runtime")
    func sameSceneSharesOneRuntime() {
        #expect(Self.plan(Self.left, with: Self.right) == .create(peers: [Self.right.screenID]),
                "the first screen would build a runtime of its own")
        let id = UUID()
        #expect(Self.plan(Self.right, with: Self.left, groups: [(id, Self.left, 2)]) == .join(id),
                "the second screen would build a second runtime")
    }

    @Test("A screen leaving for another wallpaper leaves the other screen presenting the shared runtime",
          .enabled(if: NSScreen.screens.count >= 2))
    func leavingMemberKeepsOtherPresenting() throws {
        let (owner, _) = try SceneSpanGroupTests.makeOwner()
        defer { owner.cleanup() }
        let screens = NSScreen.screens.prefix(2).map(Screen.init(nsScreen:))
        let group = SceneSpanWallpaperGroup(id: UUID(), descriptor: Self.descriptor, owner: owner, frames: WPESceneSpanFrames(),
                                            density: 1, displayFrames: [:], layout: .mirror)
        var emptied = 0
        group.onEmpty = { emptied += 1 }
        let first = try group.makeMember(for: screens[0], configuration: ScreenConfiguration(screenID: screens[0].id, wallpaper: .scene(Self.descriptor)))
        let second = try group.makeMember(for: screens[1], configuration: ScreenConfiguration(screenID: screens[1].id, wallpaper: .scene(Self.descriptor)))
        defer { second.cleanup() }
        #expect(first.presentation == .init(canvasFrame: screens[0].frame, screenFrame: screens[0].frame),
                "each screen would show only its slice of one wide canvas")
        #expect(second.presentation == .init(canvasFrame: screens[1].frame, screenFrame: screens[1].frame))

        first.cleanup()
        #expect(emptied == 0, "the remaining screen's runtime would be torn down")
        #expect(!second.stopped)
        #expect(group.canvasFrame == screens[1].frame)
    }

    @Test("Changing one mirrored screen's mouse or click setting restores that screen on a runtime of its own")
    func inputChangeDivergesMember() throws {
        let (owner, _) = try SceneSpanGroupTests.makeOwner()
        defer { owner.cleanup() }
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let group = SceneSpanWallpaperGroup(id: UUID(), descriptor: Self.descriptor, owner: owner, frames: WPESceneSpanFrames(),
                                            density: 1, displayFrames: [:], layout: .mirror,
                                            mirrorInput: .init(mouseInteraction: true, clickCapture: true))
        var diverged: [CGDirectDisplayID] = []
        group.onMemberDiverged = { diverged.append($0) }
        let member = try group.makeMember(for: screen, configuration: ScreenConfiguration(screenID: screen.id, wallpaper: .scene(Self.descriptor)))
        defer { member.cleanup() }
        member.setMouseInteractionEnabled(true)
        member.setClickCaptureEnabled(false)
        member.setClickCaptureEnabled(true)
        #expect(diverged.isEmpty, "activation parking click capture off until commit would rebuild the screen in a loop")

        member.setMouseInteractionEnabled(false)
        #expect(diverged == [screen.id], "the screen would keep showing mouse-driven effects driven from the other screen")
        #expect(member.mouseEnabled, "the shared runtime would take the diverging screen's setting")
        member.setClickCaptureEnabled(false)
        #expect(diverged == [screen.id, screen.id], "the screen would keep forwarding clicks into the shared runtime")
        #expect(member.clickEnabled)
    }
}
#endif
