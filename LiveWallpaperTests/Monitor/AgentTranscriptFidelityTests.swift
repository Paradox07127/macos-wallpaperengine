import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Monitor agent transcript fidelity")
struct AgentTranscriptFidelityTests {
    // MARK: - Helpers

    private func line(_ object: [String: Any]) -> ClaudeTranscriptLine {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return ClaudeTranscriptLine(data: data)!
    }

    private func assistantToolUse(_ pairs: [(name: String, id: String)], at: String) -> ClaudeTranscriptLine {
        line([
            "type": "assistant",
            "timestamp": at,
            "message": [
                "model": "claude-opus-5",
                "stop_reason": "tool_use",
                "content": pairs.map { ["type": "tool_use", "name": $0.name, "id": $0.id] },
            ],
        ])
    }

    private func toolResult(id: String, isError: Bool, at: String) -> ClaudeTranscriptLine {
        line([
            "type": "user",
            "timestamp": at,
            "message": ["content": [["type": "tool_result", "tool_use_id": id, "is_error": isError]]],
        ])
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func stamp(_ offset: Int) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: t0.addingTimeInterval(TimeInterval(offset)))
    }

    // MARK: - Result correlation

    @Test("A tool_result is applied to the call carrying its tool_use_id, not the oldest pending one")
    func resultsMatchByID() {
        var model = ClaudeSessionModel(sessionId: "s")
        model.ingest(assistantToolUse([(name: "Read", id: "tu_read"), (name: "Bash", id: "tu_bash")], at: stamp(0)))
        model.ingest(toolResult(id: "tu_bash", isError: true, at: stamp(1)))

        let tools = model.recentTools
        #expect(tools.count == 2)
        let read = tools.first { $0.name == "Read" }
        let bash = tools.first { $0.name == "Bash" }
        #expect(bash?.ok == false, "the failing result belongs to Bash")
        #expect(read?.ok == nil, "Read has not answered yet and must stay unresolved")
    }

    // MARK: - needsInput

    @Test("An unanswered AskUserQuestion is what makes a session needsInput")
    func askUserQuestionBlocks() {
        var model = ClaudeSessionModel(sessionId: "s")
        model.ingest(assistantToolUse([(name: "AskUserQuestion", id: "tu_ask")], at: stamp(0)))
        #expect(model.status(now: t0.addingTimeInterval(2), processAlive: true) == .needsInput)
    }

    @Test("The same silent tool is ended once the process is gone")
    func longSilentToolEndsWithProcess() {
        var model = ClaudeSessionModel(sessionId: "s")
        model.ingest(assistantToolUse([(name: "Bash", id: "tu_bash")], at: stamp(0)))
        #expect(model.status(now: t0.addingTimeInterval(600), processAlive: false) == .ended)
    }

    /// Codex's `output_tokens` already contains `reasoning_output_tokens`, so summing them
    /// would double-count.
    @Test("Reasoning tokens are not added on top of output tokens")
    func reasoningTokensAreNotDoubleCounted() {
        var model = CodexSessionModel(sessionId: "s")
        model.ingest(decodedLine: [
            "type": "event_msg",
            "timestamp": stamp(0),
            "payload": ["type": "token_count", "info": ["total_token_usage": [
                "input_tokens": 18195,
                "output_tokens": 297,
                "reasoning_output_tokens": 77,
                "total_tokens": 18492,
            ]]],
        ])
        #expect(model.tokens.output == 297)
        #expect(model.tokens.input + model.tokens.output == 18492)
    }

    // MARK: - Leak + resume guards (found reading the diff, not by a failure)

    @Test("A tool whose result never arrives cannot grow the outstanding set without bound")
    func outstandingToolIDsAreBounded() {
        var model = ClaudeSessionModel(sessionId: "s")
        for i in 0 ..< (ClaudeSessionModel.outstandingToolCap + 40) {
            model.ingest(assistantToolUse([(name: "Bash", id: "tu_\(i)")], at: stamp(i)))
        }
        #expect(model.outstandingToolIDs.count == ClaudeSessionModel.outstandingToolCap)
        #expect(model.outstandingToolIDs.last == "tu_\(ClaudeSessionModel.outstandingToolCap + 39)",
                "the cap must drop the oldest, not the newest")
    }

    @Test("An aggregate from the build before id tracking still resumes as running")
    func legacyAggregateResumesRunning() {
        let legacy = SessionAggregateState(
            provider: .claude,
            sessionId: "abc",
            projectName: "proj",
            gitBranch: "main",
            model: "claude-opus-5",
            turnCount: 3,
            tokens: .zero,
            startedAt: t0.timeIntervalSince1970,
            lastEventAt: t0.timeIntervalSince1970,
            lastToolName: "Bash",
            pendingToolUse: true,
            lastAssistantStopReason: "tool_use"
        )
        let restored = ClaudeSessionModel.restore(from: legacy, sessionId: "abc")
        #expect(restored?.pendingToolUse == true, "the legacy boolean must not be silently dropped")
        #expect(restored?.status(now: t0.addingTimeInterval(600), processAlive: true) == .running)
    }

    @Test("A refused cwd lookup falls back instead of declaring the session dead")
    func partialProbeRefusalFallsBack() {
        var model = CodexSessionModel(sessionId: "s")
        model.ingest(decodedLine: ["type": "turn_context", "timestamp": stamp(0),
                                   "payload": ["cwd": "/Users/me/Code/api-server"]])
        #expect(CodexAgentSource.isAlive(model: model, scannerSaysAlive: true,
                                         liveProcessDirectories: (["/Users/me/Code/other"], false)))
    }

    @Test("A restored session can still be retired by an id-less result")
    func restoredSessionRetiresOnIdLessResult() throws {
        let aggregate = SessionAggregateState(
            provider: .claude, sessionId: "abc", projectName: "proj", gitBranch: "main",
            model: "claude-opus-5", turnCount: 1, tokens: .zero,
            startedAt: t0.timeIntervalSince1970, lastEventAt: t0.timeIntervalSince1970,
            lastToolName: "Bash", pendingToolUse: true, lastAssistantStopReason: "tool_use",
            outstandingToolIDs: ["tu_a"]
        )
        var model = try #require(ClaudeSessionModel.restore(from: aggregate, sessionId: "abc"))
        #expect(model.pendingToolUse)
        // recentTools is empty after a restore; the fallback must still work.
        model.ingest(line([
            "type": "user",
            "timestamp": stamp(3),
            "message": ["content": [["type": "tool_result", "is_error": false]]],
        ]))
        #expect(model.outstandingToolIDs.isEmpty, "a restored outstanding call must be retirable")
    }
}
