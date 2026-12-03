#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Steam cached-login verdicts")
struct SteamCachedLoginVerdictTests {
    @Test("A probe result is bound to the account and generation that started it")
    @MainActor
    func staleProbeResultsAreIgnored() throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.StaleProbeResult")
        defer { scratch.discard() }
        let doctor = SteamCMDDoctorService(defaults: scratch.defaults)
        let binary = URL(fileURLWithPath: "/opt/homebrew/bin/steamcmd")
        let valid = SteamCachedLoginResult(outcome: .sessionValid, steamID64: nil, diagnosticTail: "")
        try doctor.setUsername("alice")
        let aliceGeneration = doctor.accountGeneration

        try doctor.setUsername("bob")
        doctor.applyCachedLoginOutcome(valid, username: "alice", binary: binary, generation: aliceGeneration)
        #expect(doctor.probes[.cachedLogin]?.status == .notRun)

        try doctor.setUsername("alice")
        #expect(doctor.accountGeneration == aliceGeneration + 2)
        doctor.applyCachedLoginOutcome(valid, username: "alice", binary: binary, generation: aliceGeneration)
        #expect(doctor.probes[.cachedLogin]?.status == .notRun)

        doctor.applyCachedLoginOutcome(valid, username: "alice", binary: binary, generation: doctor.accountGeneration)
        #expect(doctor.isGreen(.cachedLogin))
        #expect(doctor.cachedLoginVerdict == .sessionValid)
    }

    @Test("a payload from a connector without failureReason still decodes")
    func legacyPayloadDecodes() throws {
        let login = try JSONDecoder().decode(SteamCachedLoginResult.self, from: Data("""
        {"outcome":"sessionValid","steamID64":"76561197960265728","diagnosticTail":""}
        """.utf8))
        #expect(login.failureReason == nil)
        #expect(login.outcome == .sessionValid)
    }
}
#endif
