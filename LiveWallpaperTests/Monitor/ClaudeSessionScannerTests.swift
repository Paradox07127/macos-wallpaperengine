import Foundation
import Testing
@testable import LiveWallpaper

@Suite("ClaudeSessionScanner: discovery + liveness")
struct ClaudeSessionScannerTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeSessionScannerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("projects/-Users-me-proj", isDirectory: true),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("sessions", isDirectory: true),
            withIntermediateDirectories: true)
        return root
    }

    private func writeTranscript(root: URL, projectDir: String, sessionId: String, ageHours: Double) throws {
        let dir = root.appendingPathComponent("projects/\(projectDir)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(sessionId).jsonl")
        try "{\"type\":\"user\",\"sessionId\":\"\(sessionId)\"}\n".data(using: .utf8)!.write(to: url)
        let mtime = Date().addingTimeInterval(-ageHours * 3600)
        try FileManager.default.setAttributes([.modificationDate: mtime],
                                              ofItemAtPath: url.path(percentEncoded: false))
    }

    private func writeDescriptor(root: URL, pid: Int32, sessionId: String, startedAt: Date?) throws {
        var dict: [String: Any] = ["pid": Int(pid), "sessionId": sessionId, "cwd": "/Users/me/proj", "kind": "interactive"]
        if let startedAt { dict["startedAt"] = startedAt.timeIntervalSince1970 * 1000 }
        let data = try JSONSerialization.data(withJSONObject: dict)
        try data.write(to: root.appendingPathComponent("sessions/\(pid).json"))
    }

    @Test("PID-reuse guard rejects a live PID whose recorded start time is wrong")
    func pidReuseGuardRejectsMismatchedStart() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let bogusStart = Date(timeIntervalSince1970: 1_000)
        try writeDescriptor(root: root, pid: selfPID, sessionId: "reused", startedAt: bogusStart)

        let scanner = ClaudeSessionScanner(rootURL: root)
        let descriptors = scanner.loadPIDDescriptors()
        if ClaudeSessionScanner.processStartTime(pid: selfPID) != nil {
            #expect(scanner.isAlive(descriptors[0]) == false)
        }
    }

    private func directoryModifiedAt(_ url: URL) throws -> Date {
        try #require(
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        )
    }

    private func appendLine(root: URL, projectDir: String, sessionId: String, mtime: Date) throws {
        let url = root
            .appendingPathComponent("projects/\(projectDir)", isDirectory: true)
            .appendingPathComponent("\(sessionId).jsonl")
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"type\":\"assistant\"}\n".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: mtime],
                                              ofItemAtPath: url.path(percentEncoded: false))
    }

    @Test("an append to an already-listed transcript is seen although its directory never changed")
    func appendedTranscriptIsRediscovered() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let projectDir = root.appendingPathComponent("projects/-Users-me-proj", isDirectory: true)

        // Beyond the lookback on the first pass: listed, but not reported.
        try writeTranscript(root: root, projectDir: "-Users-me-proj", sessionId: "resumed", ageHours: 100)
        var scanner = ClaudeSessionScanner(rootURL: root)
        #expect(!(try scanner.discoverTranscripts().map(\.sessionId).contains("resumed")))

        let directoryMTimeBefore = try directoryModifiedAt(projectDir)
        try appendLine(root: root, projectDir: "-Users-me-proj", sessionId: "resumed", mtime: Date())

        #expect(try directoryModifiedAt(projectDir) == directoryMTimeBefore,
                "precondition: an append must not move the directory mtime, or this test proves nothing")
        #expect(try scanner.discoverTranscripts().map(\.sessionId).contains("resumed"),
                "a live session appending to an old transcript must come back into view")
    }

    @Test("a deleted transcript stops being reported")
    func deletedTranscriptDisappears() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        try writeTranscript(root: root, projectDir: "-Users-me-proj", sessionId: "doomed", ageHours: 1)
        var scanner = ClaudeSessionScanner(rootURL: root)
        #expect(try scanner.discoverTranscripts().map(\.sessionId).contains("doomed"))

        try FileManager.default.removeItem(
            at: root.appendingPathComponent("projects/-Users-me-proj/doomed.jsonl"))
        #expect(!(try scanner.discoverTranscripts().map(\.sessionId).contains("doomed")))
    }

    @Test("a project folder that could not be listed is listed again once readable, though its mtime never moved")
    func failedListingIsRetried() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let projectDir = root.appendingPathComponent("projects/-Users-me-proj", isDirectory: true).path(percentEncoded: false)
        try writeTranscript(root: root, projectDir: "-Users-me-proj", sessionId: "hidden", ageHours: 1)
        var scanner = ClaudeSessionScanner(rootURL: root)

        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: projectDir)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: projectDir) }
        let whileUnreadable = try scanner.discoverTranscripts().map(\.sessionId)
        #expect(!whileUnreadable.contains("hidden"),
                "precondition: an unreadable folder must fail its listing, or this test proves nothing")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: projectDir)
        #expect(try scanner.discoverTranscripts().map(\.sessionId).contains("hidden"))
    }

    @Test("only regular files count as transcripts: folders and symlinks named .jsonl are skipped")
    func nonRegularTranscriptsAreSkipped() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let projectDir = root.appendingPathComponent("projects/-Users-me-proj", isDirectory: true)
        try writeTranscript(root: root, projectDir: "-Users-me-proj", sessionId: "real", ageHours: 1)
        try FileManager.default.createDirectory(at: projectDir.appendingPathComponent("folder.jsonl"), withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: projectDir.appendingPathComponent("link.jsonl"),
                                                   withDestinationURL: projectDir.appendingPathComponent("real.jsonl"))
        let subagents = projectDir.appendingPathComponent("real/subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: subagents.appendingPathComponent("child.jsonl"), withIntermediateDirectories: true)

        var scanner = ClaudeSessionScanner(rootURL: root)
        #expect(try scanner.discoverTranscripts().map(\.sessionId) == ["real"])
    }
}
