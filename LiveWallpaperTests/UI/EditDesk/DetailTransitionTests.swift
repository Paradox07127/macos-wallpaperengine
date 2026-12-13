import CoreGraphics
@testable import LiveWallpaper
import Testing

@MainActor
@Suite("Detail transition coordinator")
struct DetailTransitionTests {
    @Test("A rapid third display request supersedes the old switch without releasing the new session")
    func rapidSwitchUsesLatestDisplay() async throws {
        let stage = FakeStage()
        let coordinator = DetailTransitionCoordinator(stage: stage)
        let hero = CGRect(x: 0, y: 0, width: 160, height: 90)
        coordinator.request(1)
        try await settle { coordinator.shownDisplayID == 1 }
        coordinator.heroDidLayout(display: 1, frame: hero)
        try await settle { stage.log == ["fly 1"] }
        stage.land()
        try await settle { coordinator.phase == .shown }
        coordinator.request(2)
        try await settle { stage.log.last == "return 1" }
        coordinator.request(3)
        coordinator.heroDidLayout(display: 3, frame: hero)
        try await settle { stage.log.last == "return 2" }
        stage.land()
        try await settle { stage.log.last == "fly 3" }
        #expect(coordinator.shownDisplayID == 3 && coordinator.heroVisible)
        #expect(!stage.log.contains("fly 2"))
        stage.land()
        try await settle { coordinator.phase == .shown }
        #expect(stage.concealed[3] == true && !coordinator.busy)
    }

    @Test("Abandoning a detail still waiting for layout frees the coordinator")
    func abandonWhileWaitingForLayout() async throws {
        weak var released: DetailTransitionCoordinator?
        do {
            let coordinator = DetailTransitionCoordinator(stage: FakeStage())
            released = coordinator
            coordinator.request(1)
            try await settle { coordinator.shownDisplayID == 1 }
            coordinator.abandon()
        }
        try await settle { released == nil }
        #expect(released == nil, "the waiting transition kept the coordinator alive")
    }

    @Test("A close in the same turn as an open from idle leaves nothing presented")
    func sameTurnOpenAndCloseShowsNothing() async throws {
        let stage = FakeStage()
        let coordinator = DetailTransitionCoordinator(stage: stage)
        var shown: [CGDirectDisplayID] = []
        coordinator.onShow = { shown.append($0) }
        coordinator.request(1)
        coordinator.request(nil)
        try await settle { !coordinator.busy }
        #expect(coordinator.shownDisplayID == nil && coordinator.phase == .idle, "the queued open survived the close")
        #expect(shown.isEmpty)
    }

    private func settle(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 200 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("condition never held")
    }
}

@MainActor
private final class FakeStage: DetailStageFlying {
    var log: [String] = []
    var concealed: [CGDirectDisplayID: Bool] = [:]
    var destinations: [CGDirectDisplayID: CGRect] = [:]
    private var parked: [CheckedContinuation<Void, Never>] = []

    func flyTile(display: CGDirectDisplayID, to rect: CGRect) async {
        destinations[display] = rect
        log.append("fly \(display)")
        await park()
    }

    func updateFlightDestination(display: CGDirectDisplayID, to rectInWindow: CGRect) {
        destinations[display] = rectInWindow
    }

    func returnTile(display: CGDirectDisplayID) async {
        log.append("return \(display)")
        await park()
    }

    func setTileConcealed(display: CGDirectDisplayID, _ concealed: Bool) {
        self.concealed[display] = concealed
        log.append("conceal \(display) \(concealed)")
    }

    /// Kept off `log`, whose exact sequences the flight tests pin.
    var covering = false
    /// Runs as the coordinator changes the covering, so a test can read the coordinator at that moment.
    var onCover: (Bool) -> Void = { _ in }

    func setDetailCovering(_ covering: Bool) {
        self.covering = covering
        onCover(covering)
    }

    /// Resumes every awaiting flight, like the engine settling all springs at once.
    func land() {
        let waiting = parked
        parked = []
        waiting.forEach { $0.resume() }
    }

    private func park() async {
        await withCheckedContinuation { parked.append($0) }
    }
}
