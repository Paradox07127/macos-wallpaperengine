#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("SteamCMD streamed output boundaries", .serialized)
struct SteamCMDOutputStreamTests {
    @Test("Eight MiB from a real child cannot grow an unfinished output line")
    func realChildLongLine() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        child.arguments = ["-e", "print 'x' x (8*1024*1024); print qq(Logging in using cached credentials. Logging in user 'fixture' [U:1:123] to Steam Public...OK\\n); print qq(Steam Console Client (c) Valve Corporation - version 1700000000\\n)"]
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            if child.isRunning {
                child.terminate()
            }; child.waitUntilExit()
        }
        var output = SteamCMDOutputAccumulator()
        var peak = 0
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 16384), !chunk.isEmpty {
            _ = output.append(chunk)
            peak = max(peak, output.pendingByteCount)
        }
        output.finish()
        child.waitUntilExit()
        #expect(child.terminationStatus == 0)
        #expect(peak <= 65536)
        #expect(output.retainedByteCount <= 1 << 20)
        #expect(output.discardedLineByteCount >= 8 * 1024 * 1024)
        #expect(SteamCachedLoginParser.parse(stdout: output.output).outcome != .sessionValid)
        #expect(output.output.contains("version 1700000000"))
    }

    @Test("A success-shaped unfinished line cannot become terminal before its size is known")
    func terminalWaitsForLineBoundary() {
        var login = SteamCMDLoginOutputAccumulator()
        login.append(Data("Logged in OK".utf8))
        #expect(login.event == nil)
        login.append(Data(repeating: 0x78, count: 65536))
        login.append(Data([10]))
        #expect(login.event == nil)
        login.append(Data("ERROR (No Connection)".utf8))
        login.finish()
        #expect(login.event == .noConnection)
    }

    @Test("Unterminated refusals remain immediate while success waits for a complete line")
    func unterminatedRefusals() {
        for (text, expected) in [
            ("ERROR (No Connection)", SteamCMDLoginOutputClassifier.Event.noConnection),
            ("FAILED (Account Disabled)", .refused(reason: "Account Disabled")),
            ("FAILED (Invalid Password)", .invalidPassword),
            ("FAILED (Invalid Login Auth Code)", .invalidGuardCode),
            ("FAILED (Rate Limit Exceeded)", .rateLimited),
        ] {
            var login = SteamCMDLoginOutputAccumulator()
            for byte in text.utf8 {
                login.append(Data([byte]))
            }
            #expect(login.event == expected)
        }
    }
}
#endif
