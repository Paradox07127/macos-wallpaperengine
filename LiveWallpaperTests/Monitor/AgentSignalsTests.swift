import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Monitor agent-session signals")
struct AgentSignalsTests {
    private func run(_ name: String, _ count: Int, spacing: Double = 5, base: Double = 1000) -> [MonitorAgentToolEvent] {
        (0 ..< count).map { MonitorAgentToolEvent(name: name, at: base + Double($0) * spacing, ok: false) }
    }

    @Test("Repeated failing tools trigger a warning within 10 min")
    func toolLoopDetected() {
        let tools = run("Bash", AgentSignalDeriver.toolLoopRun, spacing: 5)
        #expect(AgentSignalDeriver.isToolLoop(tools))
        let warning = AgentSignalDeriver.warning(
            recentTools: tools, status: .running, processAlive: true,
            lastEventAt: 1200, now: 1205
        )
        #expect(warning == "toolLoop")
    }

    @Test("no loop when names differ or the window is too wide")
    func toolLoopNegatives() {
        let n = AgentSignalDeriver.toolLoopRun
        let mixed = (0 ..< n).map {
            MonitorAgentToolEvent(name: $0 % 2 == 0 ? "Bash" : "Read", at: 1000 + Double($0), ok: true)
        }
        #expect(!AgentSignalDeriver.isToolLoop(mixed))
        // Past the 10-minute window.
        #expect(!AgentSignalDeriver.isToolLoop(run("Bash", n, spacing: 120)))
    }

    @Test("no stale when idle, dead, or recently active; loop precedes stale")
    func staleNegativesAndPrecedence() {
        let now = 10000.0
        #expect(AgentSignalDeriver.warning(
            recentTools: [], status: .idle, processAlive: true,
            lastEventAt: now - AgentSignalDeriver.staleAfter - 60, now: now
        ) == nil)
        #expect(AgentSignalDeriver.warning(
            recentTools: [], status: .running, processAlive: true, lastEventAt: now - 60, now: now
        ) == nil)
        #expect(AgentSignalDeriver.warning(
            recentTools: [], status: .running, processAlive: false,
            lastEventAt: now - AgentSignalDeriver.staleAfter - 60, now: now
        ) == nil)
        let loop = run("Bash", AgentSignalDeriver.toolLoopRun, spacing: 5, base: now - 300)
        #expect(AgentSignalDeriver.warning(
            recentTools: loop, status: .running, processAlive: true,
            lastEventAt: now - AgentSignalDeriver.staleAfter - 60, now: now
        ) == "toolLoop")
    }

    @Test("waitSince stamps flip into needsInput, carries, then clears")
    func waitSinceLifecycle() {
        var tracker = MonitorAgentWaitTracker()
        #expect(tracker.waitSince(sessionID: "s", status: .running, eventTime: 100) == nil)
        #expect(tracker.waitSince(sessionID: "s", status: .needsInput, eventTime: 200) == 200)
        #expect(tracker.waitSince(sessionID: "s", status: .needsInput, eventTime: 260) == 200)
        #expect(tracker.waitSince(sessionID: "s", status: .running, eventTime: 300) == nil)
        #expect(tracker.waitSince(sessionID: "s", status: .needsInput, eventTime: 400) == 400)
    }

    @Test("recentTools marks ok=false on the paired tool_result is_error")
    func recentToolsErrorPairing() {
        var model = ClaudeSessionModel(sessionId: "s1")
        let base = Date(timeIntervalSince1970: 1_783_000_000)
        model.ingest(assistant(tool: "Bash", at: base, input: 10, cacheRead: 0))
        model.ingest(toolResult(at: base.addingTimeInterval(1), isError: true))
        model.ingest(assistant(tool: "Read", at: base.addingTimeInterval(2), input: 10, cacheRead: 0))
        model.ingest(toolResult(at: base.addingTimeInterval(3), isError: false))

        let snap = model.snapshot(now: base.addingTimeInterval(4), processAlive: true)
        let tools = snap.recentTools ?? []
        #expect(tools.count == 2)
        #expect(tools[0].name == "Bash")
        #expect(tools[0].ok == false)
        #expect(tools[1].name == "Read")
        #expect(tools[1].ok == true)
    }

    private func line(_ dict: [String: Any]) -> ClaudeTranscriptLine {
        ClaudeTranscriptLine(data: try! JSONSerialization.data(withJSONObject: dict))!
    }

    private func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    private func assistant(tool: String, at date: Date, input: Int, cacheRead: Int, model: String = "claude-opus-4-8") -> ClaudeTranscriptLine {
        line([
            "type": "assistant", "isSidechain": false, "timestamp": iso(date),
            "sessionId": "s1", "cwd": "/Users/me/proj",
            "message": [
                "role": "assistant", "model": model, "stop_reason": "tool_use",
                "content": [["type": "tool_use", "name": tool]],
                "usage": ["input_tokens": input, "output_tokens": 5,
                          "cache_read_input_tokens": cacheRead, "cache_creation_input_tokens": 0],
            ],
        ])
    }

    private func toolResult(at date: Date, isError: Bool) -> ClaudeTranscriptLine {
        line([
            "type": "user", "isSidechain": false, "timestamp": iso(date), "sessionId": "s1",
            "message": ["role": "user", "content": [["type": "tool_result", "content": "redacted", "is_error": isError]]],
        ])
    }
}
