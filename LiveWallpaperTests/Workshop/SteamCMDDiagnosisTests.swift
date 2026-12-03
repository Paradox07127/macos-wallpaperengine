import Foundation
import Testing
@testable import LiveWallpaper

private func launch(
    _ outcome: SteamCMDLaunchProbe.Outcome,
    arguments: [String] = SteamCMDDiagnosisProbe.arguments,
    exitCode: Int32 = 0,
    timeout: TimeInterval = SteamCMDDiagnosisProbe.defaultLaunchTimeout,
    tail: String = ""
) -> SteamCMDLaunchProbe {
    SteamCMDLaunchProbe(
        outcome: outcome,
        arguments: arguments,
        exitCode: exitCode,
        timeout: timeout,
        outputTail: tail
    )
}

private func diagnosis(
    source: SteamCMDBinarySource = .homebrew,
    path: String? = "/opt/homebrew/bin/steamcmd",
    resolutionFailure: String? = nil,
    signature: SteamCMDSignatureVerdict? = SteamCMDSignatureVerdict(
        isValid: true,
        teamIdentifier: SteamCMDBootstrapPackage.expectedTeamIdentifier,
        isHardenedRuntime: true
    ),
    quarantined: Bool = false,
    launch probe: SteamCMDLaunchProbe? = launch(.succeeded),
    unavailableReason: String? = nil
) -> SteamCMDDiagnosis {
    SteamCMDDiagnosis(
        source: source,
        canonicalPath: path,
        resolutionFailure: resolutionFailure,
        sha256: String(repeating: "a", count: 64),
        signature: signature,
        isQuarantined: quarantined,
        launch: probe,
        unavailableReason: unavailableReason
    )
}

@Suite("SteamCMD diagnosis remedies")
struct SteamCMDDiagnosisRemedyTests {
    @Test("A foreign signature is explained before asking to clear quarantine")
    func foreignSignaturePreventsLaunch() {
        let advice = diagnosis(
            signature: SteamCMDSignatureVerdict(isValid: true, teamIdentifier: "ABCDE12345", isHardenedRuntime: true),
            quarantined: true, launch: nil
        ).remedy
        #expect(advice?.contains("Valve") == true)
        #expect(advice?.contains("Set up SteamCMD") == true)
        #expect(advice?.contains("xattr") == false)
    }
}

@Suite("SteamCMD diagnosis resolution plan")
struct SteamCMDDiagnosisPlanTests {
    /// Passed explicitly so the ordering pinned here does not depend on what the
    /// machine running the tests happens to have under `/opt/homebrew`.
    private static let discovered = [
        URL(fileURLWithPath: "/opt/homebrew/bin/steamcmd"),
        URL(fileURLWithPath: "/usr/local/bin/steamcmd"),
        URL(fileURLWithPath: "/opt/local/bin/steamcmd")
    ]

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

    private enum Fixture {
        static func home() throws -> URL {
            let url = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("steamcmd-manual-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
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
        #expect(decoded.remedy?.contains("Set up SteamCMD") == true)
    }

    private enum Fixture {
        /// 64-bit little-endian Mach-O magic — enough for `isMachO`.
        static let machOMagic = Data([0xcf, 0xfa, 0xed, 0xfe])

        static func directory() throws -> URL {
            let url = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("steamcmd-discovery-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        static func homebrewPrefix(versions: [String], withMetadata: Bool = false) throws -> URL {
            let prefix = try directory()
            let cask = prefix.appendingPathComponent("Caskroom/steamcmd", isDirectory: true)
            for version in versions {
                let macOS = cask.appendingPathComponent("\(version)/MacOS", isDirectory: true)
                try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
                let binary = macOS.appendingPathComponent("steamcmd")
                try machOMagic.write(to: binary)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
            }
            if withMetadata {
                try FileManager.default.createDirectory(
                    at: cask.appendingPathComponent(".metadata", isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            return prefix
        }

        static func touch(_ prefix: URL, version: String, daysAgo: Int) throws {
            let url = prefix.appendingPathComponent("Caskroom/steamcmd/\(version)")
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -Double(daysAgo) * 86_400)],
                ofItemAtPath: url.path
            )
        }

        static func script(_ body: String, at url: URL) throws {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data(body.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        static func remove(_ url: URL) {
            try? FileManager.default.removeItem(at: url)
        }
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
    @Test("The connector gates the spawn on signature and quarantine")
    func spawnIsGatedInSource() throws {
        let source = try RepositoryRoot.source("SteamConnector/SteamConnector.swift")
        let method = try #require(source.components(separatedBy: "\n    func ").first { $0.hasPrefix("diagnoseSteamCMD(") })
        let launch = try #require(method.range(of: "Self.runSteamCMD("))
        let beforeLaunch = method[..<launch.lowerBound]
        let signature = try #require(beforeLaunch.range(of: "case .success = SteamCMDManagedInstaller.verifySignature"))
        #expect(beforeLaunch[..<signature.lowerBound].contains("guard quarantined == nil"))
        #expect(beforeLaunch[signature.upperBound...].contains("continue candidates"))
    }
}

@Suite("Trusted candidate walk")
struct SteamCMDTrustedCandidateWalkTests {
    private func walk(
        _ candidates: [String],
        trusted: Set<String>,
        unresolvable: Set<String> = []
    ) -> String? {
        SteamCMDDiagnosisPlan.firstTrusted(
            in: candidates,
            resolve: { unresolvable.contains($0) ? nil : $0 },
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
