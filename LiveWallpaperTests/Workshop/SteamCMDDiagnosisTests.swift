import Foundation
import Testing
@testable import LiveWallpaper

@Suite("SteamCMD diagnosis remedies")
struct SteamCMDDiagnosisRemedyTests {
    @Test("A foreign signature is explained before asking to clear quarantine")
    func foreignSignaturePreventsLaunch() {
        let advice = SteamCMDDiagnosis(
            source: .homebrew,
            canonicalPath: "/opt/homebrew/bin/steamcmd",
            resolutionFailure: nil,
            sha256: nil,
            signature: SteamCMDSignatureVerdict(isValid: true, teamIdentifier: "ABCDE12345", isHardenedRuntime: true),
            isQuarantined: true, launch: nil, unavailableReason: nil
        ).remedy
        #expect(advice?.contains("Valve") == true)
        #expect(advice?.contains(String(localized: "Set up SteamCMD", bundle: .appLanguage)) == true)
        #expect(advice?.contains("xattr") == false)
    }

    @Test("The Terminal command quotes a path with a space")
    func terminalCommandQuotesPath() {
        let path = "/Users/p/Library/Application Support/Loomscreen/SteamCMD/MacOS/steamcmd"
        let advice = SteamCMDDiagnosis(
            source: .homebrew,
            canonicalPath: path,
            resolutionFailure: nil,
            sha256: nil,
            signature: SteamCMDSignatureVerdict(
                isValid: true, teamIdentifier: SteamCMDBootstrapPackage.expectedTeamIdentifier, isHardenedRuntime: true
            ),
            isQuarantined: true, launch: nil, unavailableReason: nil
        ).remedy
        #expect(advice?.contains("com.apple.quarantine '\(path)'") == true, "the suggested command splits the path at the space")
    }
}

@Suite("SteamCMD diagnosis resolution plan")
struct SteamCMDDiagnosisPlanTests {
    @Test("The request carries no path of any kind")
    func requestCannotNameAnExecutable() throws {
        let wire = try JSONEncoder().encode(SteamCMDDiagnosisRequest())
        let fields = try #require(
            try JSONSerialization.jsonObject(with: wire) as? [String: Any]
        )
        #expect(fields["pickedPath"] == nil)
        #expect(fields["managedInstallPath"] == nil)
        #expect(fields.keys.sorted() == ["launchTimeout"])
    }
}

@Suite("SteamCMD manual binding")
struct SteamCMDManualBindingTests {
    private static let manual = URL(fileURLWithPath: "/Volumes/Tools/steamcmd/steamcmd")
    private static let managed = URL(fileURLWithPath: "/Users/p/Library/Application Support/Loomscreen/SteamCMD/MacOS/steamcmd")
    private static let discovered = [URL(fileURLWithPath: "/opt/homebrew/bin/steamcmd")]

    @Test("A manual pick that fails its gates falls through to the next candidate")
    func untrustedManualPickFallsThrough() {
        let plan = SteamCMDDiagnosisPlan.candidates(
            managedInstall: Self.managed, manual: Self.manual, discovered: Self.discovered
        ).map(\.path)

        let picked = SteamCMDDiagnosisPlan.firstTrusted(
            in: plan,
            resolve: { $0 },
            isTrusted: { $0 != Self.manual.path(percentEncoded: false) }
        )
        #expect(picked == Self.managed.path(percentEncoded: false))
    }
}

@Suite("SteamCMD Homebrew discovery")
struct SteamCMDHomebrewDiscoveryTests {
    @Test("A diagnosis without the new field still decodes, with no rejected paths")
    func legacyDiagnosisDecodes() throws {
        let legacy = """
        {"source":"notFound","isQuarantined":false,"resolutionFailure":"not a Mach-O"}
        """
        let decoded = try JSONDecoder().decode(
            SteamCMDDiagnosis.self, from: Data(legacy.utf8)
        )
        #expect(decoded.rejectedExistingPaths.isEmpty)
        #expect(decoded.remedy?.contains(String(localized: "Set up SteamCMD", bundle: .appLanguage)) == true)
    }
}

@Suite("SteamCMD execution fence")
struct SteamCMDExecutionFenceTests {
    @Test("Paths inside the caller's own writable storage are refused")
    func refusesCallerWritablePaths() {
        #expect(SteamCMDExecutionFence.refusesExecution(
            of: "/Users/probe/Library/Containers/com.loomscreen.pro/Data/steamcmd"
        ))
        #expect(SteamCMDExecutionFence.refusesExecution(
            of: "/Users/probe/Library/Group Containers/group.loomscreen/steamcmd"
        ))
        // The sandbox redirects the app's temporary directory into the
        // container, so that case is the same one.
        #expect(SteamCMDExecutionFence.refusesExecution(
            of: "/Users/probe/Library/Containers/com.loomscreen.pro/Data/tmp/steamcmd"
        ))
    }

    @Test("A symlink is judged by its target, not by where the link sits")
    func followsSymlinksBeforeDeciding() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("fence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Precondition: the fixture really is in caller-writable storage, or
        // neither assertion below means anything.
        try #require(root.path(percentEncoded: false).contains("/Library/Containers/"))

        let planted = root.appendingPathComponent("steamcmd")
        try Data().write(to: planted)
        #expect(SteamCMDExecutionFence.refusesExecution(of: planted.path(percentEncoded: false)))

        // A link the caller can write, aiming at bytes it cannot: judging the
        // link's own path would refuse it.
        let link = root.appendingPathComponent("steamcmd-link")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: URL(fileURLWithPath: "/usr/bin/true")
        )
        #expect(!SteamCMDExecutionFence.refusesExecution(of: link.path(percentEncoded: false)))
    }

    @Test("The connector routes every SteamCMD spawn through the fence")
    func runSteamCMDIsFenced() throws {
        let source = try RepositoryRoot.source("SteamConnector/SteamConnector.swift")
        let start = try #require(source.range(of: "static func runSteamCMD("))
        let body = String(source[start.upperBound...].prefix(3500))
        let gate = try #require(body.range(of: "SteamCMDExecutionFence.refusesExecution"))
        // Formatting-insensitive: this scan cares about order, not line breaks.
        let spawn = try #require(body.range(of: "executable: steamCMDPath"))
        #expect(gate.lowerBound < spawn.lowerBound)
    }
}

@Suite("Diagnosis refuses to launch untrusted binaries")
struct SteamCMDDiagnosisTrustGateTests {
    @Test("Only an unquarantined Valve-signed candidate reaches the process runner")
    func onlyTrustedCandidatesLaunch() {
        let valve = SteamCMDBootstrapPackage.expectedTeamIdentifier
        let cases = [
            (valid: false, team: valve, quarantined: false, launches: 0),
            (valid: true, team: "OTHERTEAM", quarantined: false, launches: 0),
            (valid: true, team: valve, quarantined: true, launches: 0),
            (valid: true, team: valve, quarantined: false, launches: 1),
        ]
        for candidate in cases {
            var launches = 0
            let probe = SteamCMDDiagnosisProbe.launchIfTrusted(
                signature: SteamCMDSignatureVerdict(
                    isValid: candidate.valid, teamIdentifier: candidate.team, isHardenedRuntime: true
                ),
                isQuarantined: candidate.quarantined,
                requestedTimeout: 60
            ) { arguments, timeout in
                launches += 1
                #expect(arguments == ["+quit"])
                #expect(timeout == 60)
                return ("", 0, false)
            }
            #expect(launches == candidate.launches)
            #expect(probe?.outcome == (candidate.launches == 1 ? .succeeded : nil))
        }
    }
}

@Suite("Trusted candidate walk")
struct SteamCMDTrustedCandidateWalkTests {
    private func walk(
        _ candidates: [String],
        trusted: Set<String>
    ) -> String? {
        SteamCMDDiagnosisPlan.firstTrusted(
            in: candidates,
            resolve: { $0 },
            isTrusted: { trusted.contains($0) }
        )
    }

    @Test("A rejected first candidate does not end the search")
    func rejectedCandidateFallsThrough() {
        let picked = walk(
            ["/managed/steamcmd", "/opt/homebrew/bin/steamcmd"],
            trusted: ["/opt/homebrew/bin/steamcmd"]
        )
        #expect(picked == "/opt/homebrew/bin/steamcmd")
    }

    @Test("A candidate resolving into an app container is refused even if trusted")
    func containerCandidateRefused() {
        let picked = walk(
            ["/Users/p/Library/Containers/com.loomscreen.pro/Data/steamcmd", "/opt/homebrew/bin/steamcmd"],
            trusted: [
                "/Users/p/Library/Containers/com.loomscreen.pro/Data/steamcmd",
                "/opt/homebrew/bin/steamcmd"
            ]
        )
        #expect(picked == "/opt/homebrew/bin/steamcmd")
    }
}
