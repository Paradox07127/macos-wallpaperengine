import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Steam connector request handling")
struct SteamConnectorRequestHandlingTests {
    /// `SteamConnector.swift` is only compiled into the XPC target, so its handlers are pinned at source level.
    private static func connectorFunctionBody(of name: String) throws -> String {
        let source = try String(
            contentsOf: RepositoryRoot.url("SteamConnector/SteamConnector.swift"), encoding: .utf8
        )
        let start = try #require(source.range(of: "func \(name)("))
        let tail = source[start.upperBound...]
        let end = try #require(tail.range(of: "\n    }\n")?.lowerBound)
        return String(tail[..<end])
    }

    private static func scratchHome() throws -> URL {
        let home = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("manual-binding-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    @Test("A probe's caller-supplied timeout is clamped before it holds the SteamCMD queue")
    func probeTimeoutIsClamped() throws {
        let body = try Self.connectorFunctionBody(of: "runSteamCMDProbe")
        #expect(body.contains("timeout: SteamCMDDiagnosisProbe.clampedLaunchTimeout(probe.timeout)"))
        #expect(!body.contains("timeout: probe.timeout"))
    }

    @Test("Clearing a manual binding whose record cannot be removed throws")
    func clearFailureThrows() throws {
        let home = try Self.scratchHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try SteamCMDManualBinding.store("/opt/homebrew/bin/steamcmd", home: home)
        let parent = SteamCMDManualBinding.recordURL(home: home).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path) }

        #expect(throws: (any Error).self) { try SteamCMDManualBinding.clear(home: home) }
        #expect(SteamCMDManualBinding.load(home: home) != nil)
    }

    @Test("Clearing when nothing was ever bound succeeds")
    func clearWithoutRecordSucceeds() throws {
        let home = try Self.scratchHome()
        defer { try? FileManager.default.removeItem(at: home) }

        try SteamCMDManualBinding.clear(home: home)
        #expect(SteamCMDManualBinding.load(home: home) == nil)
    }

    @Test("A failed clear replies refused with the record-failure code, not bound")
    func clearFailureRepliesRefused() throws {
        let body = try Self.connectorFunctionBody(of: "clearManualSteamCMDBinary")
        let failure = try #require(body.range(of: "} catch {"))
        let failurePath = body[failure.upperBound...]
        #expect(failurePath.contains("outcome: .refused"))
        #expect(failurePath.contains("failureCode: .couldNotRecordChoice"))
        #expect(!failurePath.contains("outcome: .bound"))
    }

    @Test("Hardened runtime is read from the CodeDirectory flags only")
    func hardenedRuntimeReadsFlags() {
        let hardened = """
        Executable=/opt/homebrew/Caskroom/steamcmd/latest/MacOS/steamcmd
        CodeDirectory v=20500 size=1234 flags=0x10000(runtime) hashes=30+7 location=embedded
        """
        #expect(SteamCMDCodeSignatureParser.isHardenedRuntime(in: hardened))

        let pathOnly = """
        Executable=/Users/probe/runtime/steamcmd
        CodeDirectory v=20400 size=1234 flags=0x0(none) hashes=30+7 location=embedded
        """
        #expect(!SteamCMDCodeSignatureParser.isHardenedRuntime(in: pathOnly))
    }
}
