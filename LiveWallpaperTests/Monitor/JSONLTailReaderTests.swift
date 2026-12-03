import Foundation
@testable import LiveWallpaper
import Testing

@Suite("JSONLTailReader: incremental tailing, rotation, resync")
struct JSONLTailReaderTests {
    private func makeTempFile(_ contents: String = "") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("JSONLTailReaderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("transcript.jsonl")
        try contents.data(using: .utf8)!.write(to: url)
        return url
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: text.data(using: .utf8)!)
    }

    private func linesAsStrings(_ outcome: TailPollOutcome) -> [String] {
        outcome.newLines.map { String(data: $0, encoding: .utf8) ?? "" }
    }

    @Test("resume after rotation restarts from zero and reports rotation")
    func resumeAfterRotationRestarts() throws {
        let url = try makeTempFile("{\"old\":1}\n{\"old\":2}\n")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let firstReader = JSONLTailReader(url: url, resumeFrom: nil)
        _ = try firstReader.poll()
        guard let cursor = firstReader.cursorState else {
            Issue.record("Expected cursor after first successful poll")
            return
        }

        try FileManager.default.removeItem(at: url)
        try Data("{\"fresh\":1}\n".utf8).write(to: url)

        let resumedReader = JSONLTailReader(url: url, resumeFrom: cursor)
        let outcome = try resumedReader.poll()

        #expect(outcome.didRotate == true)
        #expect(linesAsStrings(outcome) == ["{\"fresh\":1}"])
    }

    @Test("a partial trailing line is held until its newline arrives")
    func halfLineHeldThenCompleted() throws {
        let url = try makeTempFile("{\"a\":1}\n")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let reader = JSONLTailReader(url: url, resumeFrom: nil)
        _ = try reader.poll()

        try append("{\"partial\":", to: url)
        let mid = try reader.poll()
        #expect(mid.newLines.isEmpty, "partial line must not surface yet")

        try append("true}\n", to: url)
        let done = try reader.poll()
        #expect(linesAsStrings(done) == ["{\"partial\":true}"])
    }

    @Test("inode change (atomic replace) is treated as rotation")
    func rotationOnInodeChange() throws {
        let url = try makeTempFile("{\"a\":1}\n{\"a\":2}\n")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let reader = JSONLTailReader(url: url, resumeFrom: nil)
        _ = try reader.poll()

        try FileManager.default.removeItem(at: url)
        try Data("{\"fresh\":1}\n{\"fresh\":2}\n".utf8).write(to: url)
        let outcome = try reader.poll()
        #expect(outcome.didRotate == true)
        #expect(linesAsStrings(outcome) == ["{\"fresh\":1}", "{\"fresh\":2}"])
    }

    @Test("Small byte budgets drain lines exactly once and preserve the committed cursor")
    func budgetedDrain() throws {
        let expected = (0 ..< 4000).map { "{\"i\":\($0)}" }
        let contents = expected.joined(separator: "\n") + "\n"
        let url = try makeTempFile(contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let reader = JSONLTailReader(url: url, resumeFrom: nil)
        var actual: [String] = []
        repeat {
            try actual += linesAsStrings(reader.poll(byteBudget: 127))
        } while reader.hasUnreadBytes
        #expect(actual == expected)
        #expect(reader.cursorState?.offset == UInt64(contents.utf8.count))
        #expect(try reader.poll().newLines.isEmpty)
    }

    @Test("An oversized unfinished line resynchronizes without leaking its tail as an event")
    func oversizedPartialLineResync() throws {
        let url = try makeTempFile(String(repeating: "x", count: (3 << 20) + 17))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let reader = JSONLTailReader(url: url, resumeFrom: nil)
        repeat {
            #expect(try reader.poll(byteBudget: 128 * 1024).newLines.isEmpty)
        } while reader.hasUnreadBytes
        #expect(reader.cursorState == nil)
        try append("suffix\n{\"valid\":true}\n", to: url)
        #expect(try linesAsStrings(reader.poll()) == ["{\"valid\":true}"])
        #expect(reader.cursorState != nil)
    }
}
