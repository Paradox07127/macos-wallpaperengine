import Foundation
@testable import LiveWallpaper
import Testing

@Suite("CodexSessionModel")
struct CodexSessionModelTests {
    @Test("Classifies task_started as running and task_complete as idle while Codex is alive")
    func taskTransitions() {
        var model = CodexSessionModel()
        model.ingest(Self.line(
            timestamp: "1970-01-01T00:00:20.000Z",
            type: "event_msg",
            payload: #"{"type": "task_started"}"#
        ))

        #expect(model.turnCount == 1)
        #expect(model.status(now: Date(timeIntervalSince1970: 25), processAlive: true) == .running)

        model.ingest(Self.line(
            timestamp: "1970-01-01T00:00:30.000Z",
            type: "event_msg",
            payload: #"{"type": "task_complete"}"#
        ))

        #expect(model.status(now: Date(timeIntervalSince1970: 31), processAlive: true) == .idle)
        #expect(model.status(now: Date(timeIntervalSince1970: 240), processAlive: false) == .ended)
    }

    @Test("Approval request makes a live session need input until a newer agent event")
    func approvalNeedsInput() {
        var model = CodexSessionModel()
        model.ingest(Self.line(
            timestamp: "1970-01-01T00:01:00.000Z",
            type: "event_msg",
            payload: #"{"type": "task_started"}"#
        ))
        model.ingest(Self.line(
            timestamp: "1970-01-01T00:01:05.000Z",
            type: "event_msg",
            payload: #"{"type": "exec_approval_request"}"#
        ))

        #expect(model.pendingApproval == true)
        #expect(model.status(now: Date(timeIntervalSince1970: 70), processAlive: true) == .needsInput)

        model.ingest(Self.line(
            timestamp: "1970-01-01T00:01:15.000Z",
            type: "event_msg",
            payload: #"{"type": "agent_message"}"#
        ))

        #expect(model.pendingApproval == false)
        #expect(model.status(now: Date(timeIntervalSince1970: 76), processAlive: true) == .running)
    }

    private static func line(timestamp: String, type: String, payload: String) -> Data {
        Data(#"{"timestamp":"\#(timestamp)","type":"\#(type)","payload":\#(payload)}"#.utf8)
    }
}
