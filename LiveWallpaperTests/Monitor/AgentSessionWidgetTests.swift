@testable import LiveWallpaper
import LiveWallpaperCore
import XCTest

final class AgentSessionWidgetTests: XCTestCase {
    private static let now: Double = 1_000_000

    private func session(
        _ id: String,
        _ status: MonitorAgentStatus,
        provider: MonitorAgentProvider = .claude,
        name: String = "proj",
        lastEventAt: Double = now,
        startedAt: Double? = nil,
        waitSince: Double? = nil,
        warning: String? = nil,
        tokensIn: Int = 0,
        tokensOut: Int = 0,
        statusDetail: String? = nil
    ) -> MonitorAgentSessionState {
        var s = MonitorAgentSessionState(
            id: id, provider: provider, projectName: name,
            status: status, lastEventAt: lastEventAt, processAlive: status != .ended
        )
        s.startedAt = startedAt
        s.turnStartedAt = startedAt
        s.waitSince = waitSince
        s.warning = warning
        s.tokens = MonitorTokenTotals(input: tokensIn, output: tokensOut)
        s.statusDetail = statusDetail
        return s
    }

    func testSortOrdersByAttentionThenRecency() {
        let sessions = [
            session("a", .ended, lastEventAt: 500),
            session("b", .running, lastEventAt: 100),
            session("c", .needsInput, lastEventAt: 50),
            session("d", .idle, lastEventAt: 900),
            session("e", .running, lastEventAt: 400),
        ]
        let ids = AgentSessionWidgetView.sorted(sessions).map(\.id)
        XCTAssertEqual(ids, ["c", "e", "b", "d", "a"])
    }

    func testRunningTimerUsesCurrentTurnInsteadOfSessionAge() {
        var s = session("r", .running, lastEventAt: Self.now - 3, startedAt: Self.now - 5000)
        s.turnStartedAt = Self.now - 125
        let timer = AgentSessionWidgetView.timerText(for: s, now: Self.now)
        XCTAssertEqual(timer?.source, .running)
        XCTAssertEqual(timer?.text, "02:05")
    }

    func testNeedsInputTimerSourcesFromWaitSince() {
        let s = session("n", .needsInput, waitSince: Self.now - 34)
        let timer = AgentSessionWidgetView.timerText(for: s, now: Self.now)
        XCTAssertEqual(timer?.source, .waiting)
        XCTAssertTrue(timer?.text.contains("00:34") ?? false, "waiting timer should read since waitSince")
    }
}
