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
        sink.record(category: .wpeRender, level: .error, message: Logger.SanitizedMessage("new entry"), file: "/s/Test.swift", line: 1)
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
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: firstRotated.path)

        Self.recordError(LogFileSink(fileURL: file))

        let current = try String(contentsOf: file, encoding: .utf8)
        #expect(current.hasPrefix("history marker\n"))
        #expect(current.contains("new entry"))
    }

    @Test("Two writers on one log keep each other's lines")
    func interleavedWritersKeepEveryLine() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("runtime.log")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let first = LogFileSink(fileURL: file)
        let second = LogFileSink(fileURL: file)

        first.record(category: .wpeRender, level: .error, message: Logger.SanitizedMessage("first-one"), file: "/s/Test.swift", line: 1)
        second.record(category: .wpeRender, level: .error, message: Logger.SanitizedMessage("second-one"), file: "/s/Test.swift", line: 2)
        first.record(category: .wpeRender, level: .error, message: Logger.SanitizedMessage("first-two"), file: "/s/Test.swift", line: 3)

        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines.map { $0.hasSuffix("first-one") || $0.hasSuffix("second-one") || $0.hasSuffix("first-two") } == [true, true, true])
    }

    @Test("A writer follows a rotation another writer performed")
    func writerFollowsForeignRotation() throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("runtime.log")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let first = LogFileSink(fileURL: file)
        let second = LogFileSink(fileURL: file)

        first.record(category: .wpeRender, level: .error, message: Logger.SanitizedMessage("before"), file: "/s/Test.swift", line: 1)
        second.record(category: .wpeRender, level: .error, message: Logger.SanitizedMessage(String(repeating: "x", count: 1_100_000)), file: "/s/Test.swift", line: 2)
        first.record(category: .wpeRender, level: .error, message: Logger.SanitizedMessage("after"), file: "/s/Test.swift", line: 3)

        #expect(try String(contentsOf: file, encoding: .utf8).hasSuffix("after\n"))
        let rotated = try String(contentsOf: directory.appendingPathComponent("runtime.1.log"), encoding: .utf8)
        #expect(rotated.contains("before") && !rotated.contains("after"))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("runtime.2.log").path))
    }

    @Test("A test host logs to the temporary directory, never the user's Logs folder")
    func hostUnderTestLogsElsewhere() {
        let library = URL(fileURLWithPath: "/Users/someone/Library", isDirectory: true)
        let temporary = URL(fileURLWithPath: "/private/tmp/scratch", isDirectory: true)
        let app = LogFileSink.logDirectory(
            arguments: ["Loomscreen"], environment: ["HOME": "/Users/someone"], isXCTestLoaded: false,
            library: library, temporary: temporary
        )
        #expect(app.path == "/Users/someone/Library/Logs/LiveWallpaper")
        for (arguments, environment, isXCTestLoaded) in [
            (["Loomscreen", "--ui-testing"], [:], false),
            (["Loomscreen"], ["XCTestConfigurationFilePath": "/x"], false),
            (["Loomscreen"], ["LIVEWALLPAPER_TESTING": "1"], false),
            (["Loomscreen"], ["HOME": "/Users/someone"], true),
        ] as [([String], [String: String], Bool)] {
            let host = LogFileSink.logDirectory(
                arguments: arguments, environment: environment, isXCTestLoaded: isXCTestLoaded,
                library: library, temporary: temporary
            )
            #expect(host.path.hasPrefix("/private/tmp/scratch/"))
        }
    }

    @Test("The tail hint single-quotes the whole path")
    func tailHintQuotesShellMetacharacters() {
        let sink = LogFileSink(fileURL: URL(fileURLWithPath: "/Users/o'neil/$HOME (x)/runtime.log"))
        #expect(sink.tailCommandHint == #"tail -f '/Users/o'\''neil/$HOME (x)/runtime.log'"#)
    }
}
