import Testing
import Foundation
@testable import LiveWallpaper

@Suite("Monitor data hub")
struct DataHubTests {
    private func session(
        id: String,
        provider: MonitorAgentProvider,
        status: MonitorAgentStatus,
        lastEventAt: Double
    ) -> MonitorAgentSessionState {
        MonitorAgentSessionState(
            id: id,
            provider: provider,
            projectName: "proj",
            status: status,
            lastEventAt: lastEventAt,
            processAlive: true
        )
    }

    private func waitForPublish(
        _ broker: SnapshotBroker,
        after generation: UInt64,
        timeout: TimeInterval = 2.0
    ) async -> MonitorSnapshot? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let result = broker.latest(after: generation) {
                return result.snapshot
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return broker.latest(after: generation)?.snapshot
    }

    @Test("Re-enabling a module clears prior state until fresh data arrives")
    func reEnableClearsState() async throws {
        let broker = SnapshotBroker()
        let hub = DataHub(broker: broker, throttleInterval: 0.01)

        await hub.updateAgents(sourceID: "claude", sessions: [
            session(id: "claude:a", provider: .claude, status: .running, lastEventAt: 100)
        ])
        let initialPublish = await waitForPublish(broker, after: 0)
        let initial = try #require(initialPublish)
        #expect(initial.agents?.map(\.id) == ["claude:a"])
        let before = broker.currentGeneration

        await hub.setModuleEnabled(agents: false)
        let disabledPublish = await waitForPublish(broker, after: before)
        let disabled = try #require(disabledPublish)
        #expect(disabled.agents == nil)

        let beforeReEnable = broker.currentGeneration
        await hub.setModuleEnabled(agents: true)
        let reEnabledPublish = await waitForPublish(broker, after: beforeReEnable)
        let reEnabled = try #require(reEnabledPublish)
        #expect(reEnabled.agents == nil)

        let beforeFreshData = broker.currentGeneration
        await hub.updateAgents(sourceID: "codex", sessions: [
            session(id: "codex:fresh", provider: .codex, status: .running, lastEventAt: 200),
        ])
        let freshPublish = await waitForPublish(broker, after: beforeFreshData)
        let fresh = try #require(freshPublish)
        #expect(fresh.agents?.map(\.id) == ["codex:fresh"])
    }

    @Test("Burst of updates coalesces into a leading plus a trailing publish")
    func throttleCoalesces() async {
        let broker = SnapshotBroker()
        let hub = DataHub(broker: broker, throttleInterval: 0.3)

        for index in 0..<20 {
            await hub.updateSystem(MonitorSystemSnapshot(cpuTotal: Double(index) / 100))
        }

        try? await Task.sleep(nanoseconds: 50_000_000)
        let afterBurst = broker.currentGeneration
        #expect(afterBurst >= 1)
        #expect(afterBurst <= 2)

        let final = await waitForPublish(broker, after: afterBurst, timeout: 1.0)
        #expect(final?.system?.cpuTotal == 0.19)
        #expect(broker.currentGeneration <= afterBurst + 1)
    }
}
