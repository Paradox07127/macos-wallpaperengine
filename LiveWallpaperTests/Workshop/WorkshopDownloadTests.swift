#if !LITE_BUILD
import Foundation
import Testing
@testable import LiveWallpaper

@Suite("Workshop download script + output parsing")
struct WorkshopDownloadTests {
    @Test("SteamCMD output tail stays bounded across 100 MiB of streamed chunks")
    func steamCMDOutputTailStaysBoundedForHostileOutput() {
        let limit = 1 << 20
        let chunk = Data(repeating: 0x41, count: limit)
        var tail = SteamCMDOutputTail(maxBytes: limit)

        for _ in 0..<100 {
            tail.append(chunk)
            #expect(tail.retainedByteCount <= limit)
        }
        tail.append(Data("FINAL-DIAGNOSTIC".utf8))

        #expect(tail.retainedByteCount == limit)
        #expect(tail.discardedByteCount > 99 * limit)
        #expect(tail.string.hasSuffix("FINAL-DIAGNOSTIC"))
    }

    @Test("SteamCMD semantic facts survive diagnostic-tail eviction")
    func steamCMDSemanticFactsSurviveTailEviction() {
        var summary = SteamCMDOutputSemanticSummary()
        summary.consume("Steam Console Client (c) Valve Corporation - version 1700000000")
        summary.consume(#"Success. Downloaded item 123 to "/tmp/item""#)
        var tail = SteamCMDOutputTail(maxBytes: 32)
        tail.append(Data(repeating: 0x78, count: 4_096))

        let output = summary.rendered(with: tail)
        #expect(output.contains("Steam Console Client (c) Valve Corporation"))
        #expect(output.contains("Success. Downloaded item 123"))
        #expect(output.contains("output bytes omitted"))
    }
}

@Suite("SteamCMD binary resolution")
struct SteamCMDBinaryResolutionTests {
    private func makeHomebrewLayout() throws -> (root: URL, wrapper: URL, binSymlink: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("lw-steamcmd-\(UUID().uuidString)", isDirectory: true)
        let macOSDir = root.appendingPathComponent("MacOS", isDirectory: true)
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        let machO = macOSDir.appendingPathComponent("steamcmd", isDirectory: false)
        try Data([0xcf, 0xfa, 0xed, 0xfe, 0, 0, 0, 0]).write(to: machO)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: machO.path)

        let wrapper = root.appendingPathComponent("steamcmd.wrapper.sh", isDirectory: false)
        try "#!/bin/sh\nexec '\(macOSDir.path)/steamcmd.sh' \"$@\"\n"
            .write(to: wrapper, atomically: true, encoding: .utf8)

        let binSymlink = binDir.appendingPathComponent("steamcmd", isDirectory: false)
        try fm.createSymbolicLink(at: binSymlink, withDestinationURL: wrapper)
        return (root, wrapper, binSymlink)
    }

    @Test("A bin/steamcmd symlink (Homebrew-style) resolves through the wrapper")
    func resolvesSymlinkThroughWrapper() throws {
        let layout = try makeHomebrewLayout()
        defer { try? FileManager.default.removeItem(at: layout.root) }
        guard case .success(let url) = SteamCMDBinaryResolver.resolveCanonicalBinary(at: layout.binSymlink) else {
            Issue.record("Expected the symlink to resolve through the wrapper to the Mach-O")
            return
        }
        #expect(url.path.hasSuffix("MacOS/steamcmd"))
    }
}
#endif
