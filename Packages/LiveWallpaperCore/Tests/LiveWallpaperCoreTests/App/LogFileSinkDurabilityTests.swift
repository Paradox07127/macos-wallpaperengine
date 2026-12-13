import Foundation
@testable import LiveWallpaperCore
import Testing

@Suite("Log file sink durability")
struct LogFileSinkDurabilityTests {
    private static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LogFileSinkDurability-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func recordError(_ sink: LogFileSink) {
        sink.record(category: .wpeRender, level: .error, message: "new entry", file: "/s/Test.swift", line: 1)
    }

    @Test("A log that cannot be opened for appending keeps its history")
    func unwritableLogIsNotReplaced() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("runtime.log")
        try "earlier history\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)

        Self.recordError(LogFileSink(fileURL: file))

        #expect(try String(contentsOf: file, encoding: .utf8) == "earlier history\n")
    }

    @Test("A missing log is recreated owner-only with the new entry")
    func missingLogIsRecreated() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("runtime.log")

        Self.recordError(LogFileSink(fileURL: file))

        #expect(try String(contentsOf: file, encoding: .utf8).contains("new entry"))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("Rotation that cannot move the active log aside keeps it in place")
    func failedRotationKeepsTheActiveLog() throws {
        let directory = try Self.makeDirectory()
        let file = directory.appendingPathComponent("runtime.log")
        let firstRotated = directory.appendingPathComponent("runtime.1.log")
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: firstRotated.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let history = "history marker\n" + String(repeating: "x", count: 1_100_000) + "\n"
        try history.write(to: file, atomically: true, encoding: .utf8)
        try "older generation\n".write(to: firstRotated, atomically: true, encoding: .utf8)
        // An immutable runtime.1.log can be neither shifted to runtime.2.log nor replaced.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: firstRotated.path)

        Self.recordError(LogFileSink(fileURL: file))

        let current = try String(contentsOf: file, encoding: .utf8)
        #expect(current.hasPrefix("history marker\n"))
        #expect(current.contains("new entry"))
    }

    @Test("The tail hint single-quotes the whole path")
    func tailHintQuotesShellMetacharacters() {
        let sink = LogFileSink(fileURL: URL(fileURLWithPath: "/Users/o'neil/$HOME (x)/runtime.log"))
        #expect(sink.tailCommandHint == #"tail -f '/Users/o'\''neil/$HOME (x)/runtime.log'"#)
    }
}
