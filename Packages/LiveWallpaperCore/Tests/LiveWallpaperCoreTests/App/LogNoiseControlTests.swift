import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("Log noise control")
struct LogNoiseControlTests {
    private static func makeSink() throws -> (LogFileSink, URL, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LogNoiseControl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("runtime.log")
        _ = FileManager.default.createFile(atPath: file.path, contents: nil)
        return (LogFileSink(fileURL: file), file, directory)
    }

    @Test("Identity notices never evict the failure they explain")
    func noticesDoNotCrowdOutFailures() throws {
        let (sink, _, directory) = try Self.makeSink()
        defer { try? FileManager.default.removeItem(at: directory) }

        sink.record(
            category: .wpeRender, level: .error, message: Logger.SanitizedMessage("Scene 999 failed: fileMissing"),
            file: "/s/WPEParitySceneDriver.swift", line: 124
        )
        for index in 0..<10 {
            sink.record(
                category: .screenManager, level: .notice,
                message: Logger.SanitizedMessage("Preparing scene wallpaper (workshop \(index)) for screen 1"),
                file: "/s/ScreenManager+AmbientActivation.swift", line: 360
            )
        }

        let excerpt = sink.recentDiagnosticLines().joined(separator: "\n")
        #expect(excerpt.contains("Scene 999 failed"))
        #expect(excerpt.contains("[NOTICE]"))
    }

    @Test("Authored errors suppress duplicates and retain new diagnostics within a bounded window")
    func authoredErrorsHaveBoundedDistinctBudget() {
        var budget = Logger.AuthoredErrorBudget()
        #expect(budget.admit(key: 0, at: 0) == .message(suppressed: 0))
        #expect(budget.admit(key: 0, at: 1) == .suppressionStarted)
        #expect(budget.admit(key: 0, at: 2) == nil)
        for key in 1 ..< 20 {
            #expect(budget.admit(key: key, at: 2) == .message(suppressed: 0))
        }
        #expect(budget.admit(key: 20, at: 3) == nil)
        #expect(budget.admit(key: 0, at: 10) == .message(suppressed: 3))
        #expect(budget.admit(key: 20, at: 10) == .message(suppressed: 0))
    }

    @Test("Byte-limited legacy tails retain complete UTF-8 entries and redact selected failures")
    func legacyTailSkipsPartialUTF8Line() throws {
        let (sink, file, directory) = try Self.makeSink()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = String(repeating: "墙纸", count: 200)
        let failure = "2026-01-01T00:00:00Z [WPERender] [ERROR] Test.swift:1 — code=42 token=legacy-secret\n"
        try (first + "\n" + failure).write(to: file, atomically: true, encoding: .utf8)
        for byteLimit in [failure.utf8.count, failure.utf8.count + 1] {
            let excerpt = sink.recentDiagnosticLines(maxReadBytes: UInt64(byteLimit))
            #expect(excerpt.count == 1)
            #expect(excerpt[0].contains("code=42"))
            #expect(!excerpt[0].contains("legacy-secret"))
        }
    }

    @Test("Title sanitizer strips carriage returns, tabs and other control characters")
    func titleSanitizerStripsControlCharacters() {
        let sanitized = LogPrivacyRedactor.sanitizedTitle("a\r\nb\tc\u{0007}d\u{200B}e")

        #expect(!sanitized.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
        #expect(sanitized == "a b c d e")
    }
}
