#if !LITE_BUILD
import AppKit
import Foundation
import LiveWallpaperCore
import Observation

enum DoctorProbeKind: String, Sendable, CaseIterable, Identifiable {
    case binaryIdentity
    case codeSignature
    case gatekeeperQuarantine
    case workingDirectory
    case cachedLogin
    case workshopContent
    case sceneResources
    case connector

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .binaryIdentity: return String(localized: "SteamCMD binary identity", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
        case .codeSignature: return String(localized: "Code signature", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
        case .gatekeeperQuarantine: return String(localized: "Gatekeeper / quarantine", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
        case .workingDirectory: return String(localized: "Steam Library access", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
        case .cachedLogin: return String(localized: "Steam sign-in", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
        case .workshopContent: return String(localized: "Workshop content folder", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
        case .sceneResources: return String(localized: "Scene resources", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
        case .connector: return String(localized: "Background Steam connector", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
        }
    }

    var isAdvisory: Bool {
        switch self {
        case .codeSignature, .workshopContent, .sceneResources, .connector: return true
        default: return false
        }
    }
}

enum DoctorProbeStatus: Equatable, Sendable {
    case notRun
    case running
    case green(detail: String?)
    case yellow(message: String, command: String?)
    case red(message: String, command: String?)
}

struct DoctorProbeReport: Identifiable, Sendable {
    let id: DoctorProbeKind
    let status: DoctorProbeStatus
    let lastRun: Date
}

struct DoctorGreenFingerprint: Codable, Equatable, Sendable {
    let binaryPath: String
    let sha256: String
    let isHardenedRuntime: Bool
    /// When the probes that earned this actually ran. Carried into the restored
    /// reports so exported diagnostics never claim a check that did not happen.
    let recordedAt: Date
}

enum DoctorState: Sendable, Equatable {
    case idle
    case probing
    case done(allGreen: Bool, blockingFailures: Int)
}

enum SteamCMDDoctorError: Error, Equatable, Sendable, LocalizedError {
    case binaryResolution
    case bookmarkCreation(String)
    case missingBinaryBinding
    case missingWorkdirBinding
    case bookmarkResolution(String)
    case invalidUsername
    case steamLibraryMissingConfig(URL)
    case steamLibraryInsideContainer(URL)
    case untrustedBinary
    case connectorBusy
    case connectorUnavailable(SteamConnectorFailure)

    var errorDescription: String? {
        switch self {
        case .binaryResolution:
            return String(localized: "Loomscreen couldn't use that file as SteamCMD.", bundle: .appLanguage, comment: "Workshop setup error when a manually chosen SteamCMD is refused.")
        case .bookmarkCreation(let reason):
            return String(localized: "Couldn't keep access to the chosen folder: \(reason)", bundle: .appLanguage, comment: "Workshop diagnostics error; %@ is the failure reason.")
        case .missingBinaryBinding:
            return String(localized: "No SteamCMD binary is selected.", bundle: .appLanguage, comment: "Workshop diagnostics error.")
        case .missingWorkdirBinding:
            return String(localized: "No Steam Library is authorized.", bundle: .appLanguage, comment: "Workshop diagnostics error.")
        case .bookmarkResolution(let reason):
            return String(localized: "Access to the chosen folder has expired. Choose it again: \(reason)", bundle: .appLanguage, comment: "Workshop diagnostics error; %@ is the failure reason.")
        case .invalidUsername:
            return String(localized: "Steam username must match ^[A-Za-z0-9_]{1,32}$.", bundle: .appLanguage, comment: "Workshop diagnostics error for an invalid Steam username.")
        case .steamLibraryMissingConfig(let url):
            let path = url.path(percentEncoded: false)
            return String(localized: "Steam Library must contain config/config.vdf: \(path)", bundle: .appLanguage, comment: "Workshop diagnostics error; %@ is the offending path.")
        case .steamLibraryInsideContainer(let url):
            let path = url.path(percentEncoded: false)
            return String(localized: "That folder is inside Loomscreen's own sandbox container, not your Steam installation: \(path)", bundle: .appLanguage, comment: "Workshop diagnostics error when the picked Steam Library is the app's private container copy; %@ is the offending path.")
        case .untrustedBinary:
            return String(localized: "SteamCMD is not a verified Valve build.", bundle: .appLanguage, comment: "Workshop diagnostics error when the SteamCMD binary is not trusted.")
        case .connectorBusy:
            return String(localized: "Loomscreen's Steam connector is busy with another SteamCMD task. Try again in a moment.", bundle: .appLanguage, comment: "Workshop setup error when binding SteamCMD while the connector is busy with another SteamCMD operation.")
        case let .connectorUnavailable(failure):
            return failure.userFacingReason
        }
    }

    var isTransientConnectorFailure: Bool {
        switch self {
        case .connectorUnavailable, .connectorBusy: true
        default: false
        }
    }
}

enum WorkshopItemDownloadResult<Imported: Sendable>: Sendable {
    case imported(Imported)
    case notConfigured(reason: String)
    case loginRequired
    case untrustedBinary
    case steamUnreachable
    case removedFromSteam
    case timedOut
    case failed(reason: String)
}

@MainActor
@Observable
final class SteamCMDDoctorService {

    private enum Keys {
        /// `.v2` because `.v1` could be any path the user picked, and those are no longer executed.
        static let binaryPath = "loomscreen.workshop.doctor.binaryPath.v2"
        static let workdirBookmark = "loomscreen.workshop.doctor.workdirBookmark"
        static let binarySHA256 = "loomscreen.workshop.doctor.binarySHA256"
        static let username = "loomscreen.workshop.doctor.username"
        static let greenFingerprint = "loomscreen.workshop.doctor.greenFingerprint.v1"
    }

    @MainActor
    static func relocatedWorkshopSourceBookmark(
        workshopID: String,
        resolver: SecurityScopedBookmarkResolver = .shared,
        fileManager: FileManager = .default,
        defaults: UserDefaults = .appScoped()
    ) -> Data? {
        // The connector's digits-only rule, not the looser path-component one:
        // this id is about to become a path under the user's Steam library.
        guard SteamLibraryPaths.isSafeWorkshopID(workshopID),
              let workdirData = defaults.data(forKey: Keys.workdirBookmark),
              case .success(let root) = resolver.resolve(workdirData, target: .transient) else {
            return nil
        }
        return SecurityScopedBookmarkResolver.withScopedAccess(root.url) { didStart in
            guard didStart else { return nil }
            var folder = root.url
            for component in SteamLibraryPaths.workshopContentComponents {
                folder.appendPathComponent(component, isDirectory: true)
            }
            folder.appendPathComponent(workshopID, isDirectory: true)
            guard fileManager.fileExists(atPath: folder.path(percentEncoded: false)) else { return nil }
            return try? folder.bookmarkData(
                options: SecurityScopedBookmarkResolver.creationOptions([.withSecurityScope]),
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }
    }

    nonisolated static let valveTeamIdentifier = "MXGJJ98X76"
    private static let identityBannerPattern = #"Steam Console Client \(c\) Valve Corporation - version \d+"#
    /// Self-update output is transient and must not be classified as an identity failure.
    private static let selfUpdatePattern =
        #"(Checking for available updates|Downloading update|Verifying installation)"#

    private static func matches(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static let identityFailureExplainers: [DoctorProbeKind] =
        [.codeSignature, .gatekeeperQuarantine]
    @ObservationIgnored let operationCoordinator: SteamCMDDoctorOperationCoordinator
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let fileManager: FileManager
    @ObservationIgnored private let bookmarkResolver: SecurityScopedBookmarkResolver
    @ObservationIgnored private let workshopFileInventory: SteamCMDWorkshopFileInventory

    typealias WorkshopDownloadOperation = @MainActor @Sendable (
        String, String, String, @escaping @Sendable (SteamOperationProgress) -> Void
    ) async -> Result<SteamWorkshopDownloadResult, SteamConnectorFailure>

    @ObservationIgnored private let downloadOperation: WorkshopDownloadOperation
    @ObservationIgnored private let diagnoseBinary: @MainActor @Sendable () async -> Result<SteamCMDDiagnosis, SteamConnectorFailure>

    var probes: [DoctorProbeKind: DoctorProbeReport]
    /// Probes whose current failure is the connector's, not SteamCMD's; the next page visit re-checks them.
    private(set) var connectorFailedProbes: Set<DoctorProbeKind> = []
    var state: DoctorState = .idle
    var binaryDisplayPath: String?
    var workdirDisplayPath: String?
    /// Stored fact that the bookmark exists but last resolution failed. `downloadBlocker` must stay IO-free.
    var workdirResolutionFailed = false
    private(set) var cachedLoginDiagnosticTail = ""
    private(set) var cachedLoginExitCode: Int32?
    /// Bumped whenever `username` changes so a download begun as account A cannot colour account B's probe.
    private(set) var accountGeneration = 0
    /// What Steam last said about the selected account's session. Only the
    /// credential verdicts gate downloads; network trouble does not.
    private(set) var cachedLoginVerdict: SteamCachedLoginOutcome?

    /// Execution receipt from the connector, not the app-side binding. nil until an operation that ran SteamCMD reports back.
    private(set) var lastExecutedBinaryPath: String?

    /// `@Observable` only tracks stored properties; these three live in `UserDefaults`, so this bump is what makes views that read only `binaryPath`/`workdirBookmarkData` update.
    private var defaultsRevision: UInt64 = 0

    var binaryPath: String? {
        get {
            _ = defaultsRevision
            return defaults.string(forKey: Keys.binaryPath)
        }
        set {
            setOptional(newValue, forKey: Keys.binaryPath)
            defaultsRevision &+= 1
            refreshDisplayPaths()
        }
    }

    var hasBoundBinary: Bool { binaryPath != nil }

    var workdirBookmarkData: Data? {
        get {
            _ = defaultsRevision
            return defaults.data(forKey: Keys.workdirBookmark)
        }
        set {
            setOptional(newValue, forKey: Keys.workdirBookmark)
            defaultsRevision &+= 1
            refreshDisplayPaths()
        }
    }

    var lastBinarySHA256: String? {
        get { defaults.string(forKey: Keys.binarySHA256) }
        set { setOptional(newValue, forKey: Keys.binarySHA256) }
    }

    var username: String? {
        get {
            _ = defaultsRevision
            return defaults.string(forKey: Keys.username)
        }
        set {
            setOptional(newValue, forKey: Keys.username)
            defaultsRevision &+= 1
        }
    }

    init(
        defaults: UserDefaults = .appScoped(),
        fileManager: FileManager = .default,
        bookmarkResolver: SecurityScopedBookmarkResolver = .shared,
        operationCoordinator: SteamCMDDoctorOperationCoordinator = .shared,
        diagnoseBinary: @escaping @MainActor @Sendable () async -> Result<SteamCMDDiagnosis, SteamConnectorFailure> = { await SteamConnectorClient.diagnoseSteamCMD() },
        downloadOperation: @escaping WorkshopDownloadOperation = { @Sendable item, account, library, progress in
            await SteamConnectorClient.downloadWorkshopItem(
                workshopID: item, accountName: account, libraryPath: library, onProgress: progress
            )
        }
    ) {
        self.operationCoordinator = operationCoordinator
        self.downloadOperation = downloadOperation
        self.diagnoseBinary = diagnoseBinary
        self.defaults = defaults
        self.fileManager = fileManager
        self.bookmarkResolver = bookmarkResolver
        workshopFileInventory = SteamCMDWorkshopFileInventory(fileManager: fileManager)
        self.probes = Dictionary(uniqueKeysWithValues: DoctorProbeKind.allCases.map { kind in
            (kind, DoctorProbeReport(id: kind, status: .notRun, lastRun: .distantPast))
        })
        refreshDisplayPaths()
    }

    // MARK: - Binding

    func bindResolvedBinary(_ path: String) async throws(SteamCMDDoctorError) {
        beginProbeRun()
        let inspection = await inspect(path: path)
        if let refusal = Self.bindRefusal(for: inspection) {
            if case let .success(answer) = inspection, let reason = answer.unavailableReason {
                Logger.notice("SteamCMD bind refused, connector busy: \(reason)", category: .workshop)
            }
            throw refusal
        }
        binaryPath = path
        // A receipt from before the rebind describes a binary the user just
        // replaced; showing it would undo the rebind on screen.
        lastExecutedBinaryPath = nil
        lastBinarySHA256 = try? inspection.get().sha256
        verifiedBinarySHA256 = nil
        greenFingerprint = nil
        for kind in DoctorProbeKind.allCases where kind != .workingDirectory {
            setProbe(kind, status: .notRun)
        }
        Logger.info("Bound SteamCMD binary", category: .workshop)
        await runProbe(.binaryIdentity)
        if !isGreen(.binaryIdentity) {
            for kind in Self.identityFailureExplainers {
                await runProbe(kind)
            }
        }
    }

    nonisolated static func bindRefusal(
        for reply: Result<SteamCMDBinaryInspection, SteamConnectorFailure>
    ) -> SteamCMDDoctorError? {
        let inspection: SteamCMDBinaryInspection
        switch reply {
        case let .success(answer): inspection = answer
        case let .failure(failure): return .connectorUnavailable(failure)
        }
        if inspection.unavailableReason != nil {
            // Busy is not "bad binary": refusing the bind with a resolution error
            // would tell the user to pick a different file for no reason.
            return .connectorBusy
        }
        guard inspection.exists, inspection.sha256 != nil else {
            return .binaryResolution
        }
        return nil
    }

    func unbindBinary() {
        binaryPath = nil
        lastExecutedBinaryPath = nil
        lastBinarySHA256 = nil
        verifiedBinarySHA256 = nil
        greenFingerprint = nil
        for kind in DoctorProbeKind.allCases where kind != .workingDirectory {
            setProbe(kind, status: .notRun)
        }
    }

    private(set) var lastAutoDetectDiagnosis: SteamCMDDiagnosis?
    private(set) var lastAutoDetectDate: Date?
    /// Why binding the copy the diagnosis found as usable was refused; nil when no such bind was attempted.
    private(set) var lastAutoDetectBindError: SteamCMDDoctorError?

    @discardableResult
    func autoDetectBinary() async -> (found: Bool, diagnosis: SteamCMDDiagnosis, bindError: SteamCMDDoctorError?) {
        lastAutoDetectDiagnosis = nil
        lastAutoDetectDate = nil
        lastAutoDetectBindError = nil
        let diagnosis: SteamCMDDiagnosis
        switch await diagnoseBinary() {
        case let .success(answer):
            diagnosis = answer
            lastAutoDetectDiagnosis = diagnosis
            lastAutoDetectDate = Date()
            if diagnosis.launch != nil, let executed = diagnosis.canonicalPath {
                noteExecutionReceipt(executed)
            }
            // A reached verdict is the answer. Falling through to locate/bind on a negative one would bind a path just proved unable to launch.
            guard diagnosis.isUsable, let resolved = diagnosis.canonicalPath else {
                for kind in Self.binaryProbeKinds {
                    _ = reportUnboundBinaryProbe(kind)
                }
                return (false, diagnosis, nil)
            }
            do {
                try await bindResolvedBinary(resolved)
                return (true, diagnosis, nil)
            } catch {
                lastAutoDetectBindError = error
                return (false, diagnosis, error)
            }
        case let .failure(failure):
            // Only an unreachable connector falls through.
            diagnosis = .unavailable(failure.userFacingReason)
            lastAutoDetectDiagnosis = diagnosis
            lastAutoDetectDate = Date()
        }
        guard case let .success(located) = await SteamConnectorClient.locateSteamCMDBinary(),
              let path = located.canonicalPath else { return (false, diagnosis, nil) }
        do {
            try await bindResolvedBinary(path)
            return (true, diagnosis, nil)
        } catch {
            lastAutoDetectBindError = error
            return (false, diagnosis, error)
        }
    }

    func autoConfigureIfNeeded() async {
        if !hasBoundBinary {
            await autoDetectBinary()
        } else if probes[.binaryIdentity]?.status == .notRun || connectorFailedProbes.contains(.binaryIdentity) {
            // The binding survives relaunch; the probe result does not. Without this, an already-configured SteamCMD stays "unverified" for the whole session.
            await runProbe(.binaryIdentity)
        }
        // A red that SteamCMD itself earned is not re-run here: each visit would launch it again.
        for kind in DoctorProbeKind.allCases where kind != .binaryIdentity && connectorFailedProbes.contains(kind) {
            await runProbe(kind)
        }
        await autoConfigureWorkdirIfNeeded()
    }

    private func autoConfigureWorkdirIfNeeded() async {
        guard workdirBookmarkData != nil, let access = try? beginWorkdirAccess() else { return }
        defer { access.end() }
        guard !WPEEngineAssetsLibrary.isContainerInternal(access.url) else {
            forgetWorkdirBinding(reason: "binding pointed inside the app container, not the shared Steam profile")
            return
        }
        guard Self.isLibraryRoot(access.url) else {
            forgetWorkdirBinding(reason: "retired non-Steam Workshop repository binding")
            return
        }
    }

    private func forgetWorkdirBinding(reason: String) {
        workdirBookmarkData = nil
        workdirDisplayPath = nil
        workdirResolutionFailed = false
        setProbe(.workingDirectory, status: .notRun)
        setProbe(.cachedLogin, status: .notRun)
        Logger.notice("Forgot Steam library binding — \(reason)", category: .workshop)
    }

    func bindSteamLibrary(_ url: URL) async throws {
        let canonicalURL = url.resolvingSymlinksInPath().standardizedFileURL
        var isDirectory = ObjCBool(false)
        let exists = fileManager.fileExists(atPath: canonicalURL.path(percentEncoded: false), isDirectory: &isDirectory)

        let configURL = canonicalURL
            .appendingPathComponent("config", isDirectory: true)
            .appendingPathComponent("config.vdf", isDirectory: false)
        guard exists,
              isDirectory.boolValue,
              Self.isLibraryRoot(canonicalURL)
        else {
            throw SteamCMDDoctorError.steamLibraryMissingConfig(configURL)
        }
        guard !WPEEngineAssetsLibrary.isContainerInternal(canonicalURL) else {
            throw SteamCMDDoctorError.steamLibraryInsideContainer(canonicalURL)
        }

        let bookmark = try Self.makeBookmark(for: canonicalURL, readOnly: false)
        workdirBookmarkData = bookmark
        workdirDisplayPath = canonicalURL.path(percentEncoded: false)
        workdirResolutionFailed = false
        Logger.info("Bound official Steam library", category: .workshop)
        await runProbe(.workingDirectory)
    }

    func setUsername(_ name: String) throws {
        guard SteamCMDUsernameRule.isValid(name) else {
            throw SteamCMDDoctorError.invalidUsername
        }
        let changed = username != name
        username = name
        // A different account name means cached-login green is no longer about
        // this user.
        if changed {
            accountGeneration += 1
            cachedLoginVerdict = nil
            cachedLoginDiagnosticTail = ""
            cachedLoginExitCode = nil
            setProbe(.cachedLogin, status: .notRun)
        }
    }

    @discardableResult
    func removeSignedInSession() async -> Bool {
        guard let username else { return false }
        let generation = accountGeneration
        let result = await SteamConnectorClient.removeAccountSession(accountName: username)
        // The account can change while the connector works; a removal that
        // finished for the previous one must not clear this one's verdict.
        guard generation == accountGeneration else { return false }
        let reason: String
        switch result {
        case let .success(removal):
            switch removal.outcome {
            case .removed, .notFound:
                forgetSignedInSession()
                return true
            case .refused:
                reason = removal.failureReason ?? "no reason given"
            }
        case let .failure(failure):
            reason = "connector call failed: \(failure.kind.label)"
        }
        // Leaving the probe untouched is accurate: the session is still there.
        Logger.warning("Removing the saved Steam session was refused: \(reason)", category: .workshop)
        return false
    }

    func forgetSignedInSession() {
        // Bumping the generation is the point: an in-flight operation must not colour the probe green against a session that no longer exists.
        accountGeneration += 1
        cachedLoginVerdict = nil
        cachedLoginDiagnosticTail = ""
        cachedLoginExitCode = nil
        setProbe(.cachedLogin, status: .notRun)
    }

    // MARK: - Probes

    nonisolated static let binaryProbeKinds: [DoctorProbeKind] =
        [.binaryIdentity, .codeSignature, .gatekeeperQuarantine]

    private static func identityVerifiedDetail() -> String {
        String(localized: "SteamCMD identity verified.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
    }

    private static func verifiedValveBuildDetail(isHardenedRuntime: Bool) -> String {
        isHardenedRuntime
            ? String(localized: "Verified Valve build (TeamIdentifier=MXGJJ98X76, Hardened Runtime).", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
            : String(localized: "Verified Valve build (TeamIdentifier=MXGJJ98X76).", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
    }

    private static func gatekeeperClearDetail() -> String {
        String(localized: "SteamCMD launches without Gatekeeper interference.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
    }

    /// Not time-based: an unchanged fingerprint is an unchanged verdict, and a TTL would only burn a SteamCMD launch on a schedule.
    nonisolated static func canRestoreGreen(
        fingerprint: DoctorGreenFingerprint?,
        boundBinaryPath: String?,
        inspection: SteamCMDBinaryInspection?
    ) -> Bool {
        guard let fingerprint,
              boundBinaryPath == fingerprint.binaryPath,
              // No verdict is not a green light. A busy or unreachable connector
              // falls through to the probes, which say so in their own words.
              let inspection,
              inspection.unavailableReason == nil,
              inspection.exists,
              inspection.sha256 == fingerprint.sha256,
              inspection.signatureValid,
              inspection.teamIdentifier == valveTeamIdentifier,
              !inspection.isQuarantined
        else { return false }
        return true
    }

    func prepareAtLaunch() async {
        beginProbeRun()
        state = .probing
        var restored = false
        if let binary = try? resolveBinaryURL() {
            let didStart = binary.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    binary.stopAccessingSecurityScopedResource()
                }
            }
            let path = binary.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
            let inspection = try? await inspect(path: path).get()
            if let fingerprint = greenFingerprint,
               Self.canRestoreGreen(
                   fingerprint: fingerprint, boundBinaryPath: binaryPath, inspection: inspection
               ) {
                restoreGreen(from: fingerprint)
                restored = true
            }
        }
        if !restored {
            for kind in Self.binaryProbeKinds {
                await performProbe(kind)
            }
        }
        // After the restore, so that its own `.notRun` identity re-probe does not
        // re-run what we just settled.
        await autoConfigureIfNeeded()
        await performProbe(.workingDirectory)
        finishProbeRun()
    }

    private func restoreGreen(from fingerprint: DoctorGreenFingerprint) {
        setProbe(
            .binaryIdentity,
            status: .green(detail: redacted(Self.identityVerifiedDetail())),
            lastRun: fingerprint.recordedAt
        )
        setProbe(
            .codeSignature,
            status: .green(detail: redacted(
                Self.verifiedValveBuildDetail(isHardenedRuntime: fingerprint.isHardenedRuntime)
            )),
            lastRun: fingerprint.recordedAt
        )
        setProbe(
            .gatekeeperQuarantine,
            status: .green(detail: Self.gatekeeperClearDetail()),
            lastRun: fingerprint.recordedAt
        )
        verifiedBinarySHA256 = fingerprint.sha256
        // Nothing was probed, so nothing may re-date the record.
        lastInspection = nil
    }

    func runAll() async {
        if !hasBoundBinary {
            await autoDetectBinary()
        }
        beginProbeRun()
        state = .probing
        for kind in DoctorProbeKind.allCases {
            await performProbe(kind)
        }
        finishProbeRun()
    }

    func runProbe(_ kind: DoctorProbeKind) async {
        if !hasBoundBinary, Self.binaryProbeKinds.contains(kind) {
            await autoDetectBinary()
        }
        beginProbeRun()
        state = .probing
        await performProbe(kind)
        finishProbeRun()
    }

    private func performProbe(_ kind: DoctorProbeKind) async {
        if reportUnboundBinaryProbe(kind) {
            return
        }
        setProbe(kind, status: .running)
        switch kind {
        case .binaryIdentity: await runBinaryIdentityProbe()
        case .codeSignature: await runCodeSignatureProbe()
        case .gatekeeperQuarantine: await runGatekeeperProbe()
        case .workingDirectory: runWorkingDirectoryProbe()
        case .cachedLogin: await runCachedLoginProbe()
        case .workshopContent: runWorkshopContentProbe()
        case .sceneResources: runSceneResourcesProbe()
        case .connector: await runConnectorProbe()
        }
    }

    private func runBinaryIdentityProbe() async {
        do {
            let binary = try resolveBinaryURL()
            let didStart = binary.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    binary.stopAccessingSecurityScopedResource()
                }
            }
            var executionAuthorization: SteamCMDBinaryExecutionAuthorization
            switch await trustedExecutionAuthorization(for: binary) {
            case let .success(authorization):
                executionAuthorization = authorization
            case .failure(.untrustedBinary):
                setProbe(.binaryIdentity, status: .red(
                    message: String(localized: "SteamCMD isn't a verified Valve build, so it wasn't run. Choose the official SteamCMD again.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."),
                    command: nil
                ))
                return
            case let .failure(error):
                if resetIfCancelled(.binaryIdentity) {
                    return
                }
                setProbe(
                    .binaryIdentity,
                    status: .yellow(message: error.localizedDescription, command: nil),
                    connectorFailed: error.isTransientConnectorFailure
                )
                return
            }

            var result = await launchSteamCMD(executionAuthorization, args: ["+quit"])
            var retriedAfterSelfUpdate = false
            if !result.timedOut,
               !Self.matches(Self.identityBannerPattern, in: result.stdout),
               Self.matches(Self.selfUpdatePattern, in: result.stdout) {
                // That run may have replaced the binary on disk, so re-establish
                // trust before launching whatever is there now.
                switch await trustedExecutionAuthorization(for: binary) {
                case let .success(refreshedAuthorization):
                    executionAuthorization = refreshedAuthorization
                case .failure(.untrustedBinary):
                    setProbe(.binaryIdentity, status: .red(
                        message: String(localized: "SteamCMD isn't a verified Valve build, so it wasn't run. Choose the official SteamCMD again.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."),
                        command: nil
                    ))
                    return
                case let .failure(error):
                    if resetIfCancelled(.binaryIdentity) {
                        return
                    }
                    setProbe(
                        .binaryIdentity,
                        status: .yellow(message: error.localizedDescription, command: nil),
                        connectorFailed: error.isTransientConnectorFailure
                    )
                    return
                }
                retriedAfterSelfUpdate = true
                result = await launchSteamCMD(executionAuthorization, args: ["+quit"])
            }
            if result.killed, resetIfCancelled(.binaryIdentity) {
                return
            }
            if let failure = result.connectorFailure {
                setProbe(
                    .binaryIdentity,
                    status: .yellow(message: failure.userFacingReason, command: nil),
                    connectorFailed: true
                )
                return
            }
            if result.timedOut {
                setProbe(.binaryIdentity, status: .red(
                    message: redacted(String(localized: "SteamCMD identity probe timed out after \(Int(Self.probeLaunchTimeout)) seconds.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message; %lld is the timeout in seconds.")),
                    command: redacted(command(binary: binary, args: ["+quit"]))
                ))
                return
            }
            guard Self.matches(Self.identityBannerPattern, in: result.stdout) else {
                setProbe(.binaryIdentity, status: .red(
                    message: retriedAfterSelfUpdate
                        ? String(localized: "SteamCMD is still updating itself and hasn't printed the Valve identity banner yet. Wait for the update to finish, then run this probe again.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
                        : String(localized: "SteamCMD did not print the expected Valve identity banner. Use Export diagnostics for the raw output.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."),
                    command: redacted(command(binary: binary, args: ["+quit"]))
                ))
                return
            }

            var detail = Self.identityVerifiedDetail()
            let rehashPath = binary.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
            if let currentSHA = try? await inspect(path: rehashPath).get().sha256 {
                if let previous = lastBinarySHA256, previous != currentSHA {
                    detail = String(localized: "SteamCMD updated itself (SHA-256 changed). This is expected.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
                }
                lastBinarySHA256 = currentSHA
            }
            setProbe(.binaryIdentity, status: .green(detail: redacted(detail)))
        } catch {
            setProbe(.binaryIdentity, status: .red(message: redacted(error.localizedDescription), command: nil))
        }
    }

    private func runCodeSignatureProbe() async {
        do {
            let binary = try resolveBinaryURL()
            let didStart = binary.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    binary.stopAccessingSecurityScopedResource()
                }
            }
            let path = binary.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
            let result: SteamCMDBinaryInspection
            switch await inspect(path: path) {
            case let .failure(failure):
                if resetIfCancelled(.codeSignature) {
                    return
                }
                setProbe(
                    .codeSignature, status: .yellow(message: failure.userFacingReason, command: nil), connectorFailed: true
                )
                return
            case let .success(answer) where answer.unavailableReason != nil:
                setProbe(.codeSignature, status: .yellow(
                    message: String(localized: "Loomscreen's Steam connector was busy, so the signature wasn't checked. Try again.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."),
                    command: nil
                ), connectorFailed: true)
                return
            case let .success(answer):
                result = answer
            }
            guard result.exists else {
                setProbe(.codeSignature, status: .red(
                    message: String(localized: "SteamCMD is no longer where Loomscreen found it. Run Locate automatically again.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."),
                    command: nil
                ))
                return
            }
            if result.signatureValid, result.teamIdentifier == Self.valveTeamIdentifier {
                let detail = Self.verifiedValveBuildDetail(isHardenedRuntime: result.isHardenedRuntime)
                setProbe(.codeSignature, status: .green(detail: redacted(detail)))
            } else {
                let team = result.teamIdentifier ?? "none"
                let reason = result.signatureValid
                    ? String(localized: "SteamCMD is signed by an unverified team (TeamIdentifier=\(team)).", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
                    : String(localized: "SteamCMD signature is missing or could not be verified.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")
                setProbe(.codeSignature, status: .yellow(
                    message: redacted(String(localized: "Unverified build. \(reason)", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")),
                    command: redacted(command(
                        binary: URL(fileURLWithPath: "/usr/bin/codesign"),
                        args: ["-dv", "--verbose=4", binary.path(percentEncoded: false)]
                    ))
                ))
            }
        } catch {
            setProbe(.codeSignature, status: .yellow(message: redacted(error.localizedDescription), command: nil))
        }
    }

    private func runGatekeeperProbe() async {
        do {
            let binary = try resolveBinaryURL()
            let didStart = binary.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    binary.stopAccessingSecurityScopedResource()
                }
            }
            let path = binary.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
            let quarantineCheck: SteamCMDBinaryInspection
            switch await inspect(path: path) {
            case let .failure(failure):
                if resetIfCancelled(.gatekeeperQuarantine) {
                    return
                }
                setProbe(
                    .gatekeeperQuarantine,
                    status: .yellow(message: failure.userFacingReason, command: nil),
                    connectorFailed: true
                )
                return
            // Unavailable replies default isQuarantined=false — don't treat as clean.
            case let .success(answer) where answer.unavailableReason != nil:
                setProbe(.gatekeeperQuarantine, status: .yellow(
                    message: String(localized: "Loomscreen's Steam connector was busy, so the quarantine attribute wasn't checked. Try again.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."),
                    command: nil
                ), connectorFailed: true)
                return
            case let .success(answer):
                quarantineCheck = answer
            }
            if quarantineCheck.isQuarantined {
                setProbe(.gatekeeperQuarantine, status: .red(
                    message: redacted(String(localized: "SteamCMD has the Gatekeeper quarantine attribute. macOS may block it on launch.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")),
                    command: redacted(xattrCommand(for: binary))
                ))
                return
            }

            if isGreen(.binaryIdentity) {
                setProbe(.gatekeeperQuarantine, status: .green(detail: Self.gatekeeperClearDetail()))
                return
            }

            let executionAuthorization: SteamCMDBinaryExecutionAuthorization
            switch await trustedExecutionAuthorization(for: binary) {
            case let .success(authorization):
                executionAuthorization = authorization
            case .failure(.untrustedBinary):
                setProbe(.gatekeeperQuarantine, status: .red(
                    message: String(localized: "SteamCMD isn't a verified Valve build, so it wasn't run.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."),
                    command: nil
                ))
                return
            case let .failure(error):
                if resetIfCancelled(.gatekeeperQuarantine) {
                    return
                }
                setProbe(
                    .gatekeeperQuarantine,
                    status: .yellow(message: error.localizedDescription, command: nil),
                    connectorFailed: error.isTransientConnectorFailure
                )
                return
            }
            let result = await launchSteamCMD(
                executionAuthorization, args: ["+login", "anonymous", "+quit"]
            )
            if result.killed, resetIfCancelled(.gatekeeperQuarantine) {
                return
            }
            if let failure = result.connectorFailure {
                setProbe(
                    .gatekeeperQuarantine,
                    status: .yellow(message: failure.userFacingReason, command: nil),
                    connectorFailed: true
                )
                return
            }
            let combined = "\(result.stdout)\n\(result.stderr)"
            if !result.timedOut,
               !result.killed,
               combined.contains("Steam Console Client") || result.exitCode == 0 {
                setProbe(.gatekeeperQuarantine, status: .green(detail: Self.gatekeeperClearDetail()))
            } else {
                setProbe(.gatekeeperQuarantine, status: .red(
                    message: String(localized: "SteamCMD failed the launch sanity check. If macOS blocked it, clear the quarantine attribute.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."),
                    command: redacted(xattrCommand(for: binary))
                ))
            }
        } catch {
            setProbe(.gatekeeperQuarantine, status: .red(message: redacted(error.localizedDescription), command: nil))
        }
    }

    private func runWorkingDirectoryProbe() {
        do {
            let access = try beginWorkdirAccess()
            defer { access.end() }
            let workdir = access.url

            var isDirectory = ObjCBool(false)
            guard fileManager.fileExists(atPath: workdir.path(percentEncoded: false), isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                setProbe(.workingDirectory, status: .red(
                    message: redacted(String(localized: "Steam Library folder is missing.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")),
                    command: nil
                ))
                return
            }
            // Read-only library probe; a write probe would leave litter on green.
            guard Self.isLibraryRoot(workdir), fileManager.isReadableFile(atPath: workdir.path(percentEncoded: false)) else {
                setProbe(.workingDirectory, status: .red(
                    message: redacted(String(localized: "Steam Library is not readable.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")),
                    command: nil
                ))
                return
            }
            setProbe(.workingDirectory, status: .green(detail: redacted(String(localized: "Steam Library is readable.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."))))
        } catch {
            setProbe(.workingDirectory, status: .red(message: redacted(error.localizedDescription), command: nil))
        }
    }

    private func runCachedLoginProbe() async {
        guard let username, SteamCMDUsernameRule.isValid(username) else {
            setProbe(.cachedLogin, status: .yellow(
                message: String(
                    localized: "Choose which Steam account to use before checking the connection.",
                    bundle: .appLanguage, comment: "Steam sign-in diagnostic when no account has been selected yet."
                ),
                command: nil
            ))
            return
        }
        guard let binary = try? resolveBinaryURL() else {
            setProbe(.cachedLogin, status: .yellow(
                message: String(
                    localized: "Select SteamCMD before checking the connection.",
                    bundle: .appLanguage, comment: "Steam sign-in diagnostic when no SteamCMD binary is bound."
                ),
                command: nil
            ))
            return
        }

        guard lastBinarySHA256 != nil else {
            // A bound binary always records its digest at bind time; missing
            // digest means the binding is incomplete — same remedy as unbound.
            setProbe(.cachedLogin, status: .yellow(
                message: String(
                    localized: "Select SteamCMD before checking the connection.",
                    bundle: .appLanguage, comment: "Steam sign-in diagnostic when no SteamCMD binary is bound."
                ),
                command: nil
            ))
            return
        }

        let generation = accountGeneration
        let result = await SteamConnectorClient.probeCachedLogin(accountName: username)
        guard generation == accountGeneration else { return }
        switch result {
        case let .success(login):
            applyCachedLoginOutcome(login, username: username, binary: binary, generation: generation)
        case let .failure(failure):
            if resetIfCancelled(.cachedLogin) {
                return
            }
            setProbe(.cachedLogin, status: .red(message: failure.userFacingReason, command: nil), connectorFailed: true)
        }
    }

    static var steamUnreachableMessage: String {
        String(
            localized: "Steam reported that it couldn't connect. If you use a VPN or proxy: SteamCMD reaches Steam directly rather than through the system proxy, so try TUN (enhanced) mode or a direct connection.",
            bundle: .appLanguage, comment: "Steam sign-in failure when SteamCMD reported it could not open a connection to Steam."
        )
    }

    static var connectorRefusedMessage: String {
        String(
            localized: "Loomscreen's Steam connector refused the request because the account name, Workshop item, or Steam library folder it received isn't valid.",
            bundle: .appLanguage, comment: "Steam operation failure when the connector rejected its arguments before running SteamCMD."
        )
    }

    func applyCachedLoginOutcome(
        _ result: SteamCachedLoginResult,
        username: String,
        binary: URL,
        generation: Int
    ) {
        guard generation == accountGeneration, username == self.username else { return }
        noteExecutionReceipt(result.executedBinaryPath)
        cachedLoginVerdict = result.outcome
        cachedLoginDiagnosticTail = redacted(String(result.diagnosticTail.suffix(500)))
        cachedLoginExitCode = result.exitCode
        // Terminal recovery must authenticate the same private profile as XPC.
        // +quit ends the interactive run; that is what persists the session.
        let signIn = command(binary: binary, args: ["+login", username, "+quit"])

        switch result.outcome {
        case .sessionValid:
            setProbe(.cachedLogin, status: .green(
                detail: redacted(String(
                    localized: "Signed in to Steam as \(username).",
                    bundle: .appLanguage, comment: "Steam sign-in diagnostic detail; %@ is the Steam account name."
                ))
            ))
        case .noCachedSession:
            setProbe(.cachedLogin, status: .yellow(
                message: String(
                    localized: "Connect this account to Loomscreen once. Its download session is saved separately from the Steam app.",
                    bundle: .appLanguage, comment: "SteamCMD private profile needs authentication; Steam client login is separate."
                ),
                command: signIn
            ))
        case .sessionExpired:
            setProbe(.cachedLogin, status: .yellow(
                message: String(
                    localized: "Loomscreen's download session is unavailable. Reconnect this account; your Steam app sign-in is separate.",
                    bundle: .appLanguage, comment: "SteamCMD download needs renewed private-profile authentication."
                ),
                command: signIn
            ))
        case .noConnection:
            setProbe(.cachedLogin, status: .red(message: Self.steamUnreachableMessage, command: nil))
        case .rateLimited:
            // No sign-in command: running it again is what caused this, and
            // the throttle lifts on its own.
            setProbe(.cachedLogin, status: .yellow(
                message: String(
                    localized: "Steam is rate-limiting sign-ins from this Mac. Wait a few minutes, then check again.",
                    bundle: .appLanguage, comment: "Steam sign-in diagnostic when Steam is throttling sign-in attempts."
                ),
                command: nil
            ))
        case .loginFailed:
            // A payload with no reason rendered "…the sign-in ()."; an older
            // connector, or a refusal line we could not parse, both land here.
            let reason = result.failureReason.map(redacted) ?? ""
            setProbe(.cachedLogin, status: .red(
                message: reason.isEmpty
                    ? String(
                        localized: "Steam refused the sign-in. Sign in to this account again, then check again.",
                        bundle: .appLanguage, comment: "Steam sign-in diagnostic when Steam refused without giving a reason."
                    )
                    : String(
                        localized: "Steam refused the sign-in (\(reason)). Sign in to this account again, then check again.",
                        bundle: .appLanguage, comment: "Steam sign-in diagnostic when Steam answered with a refusal; %@ is Steam's own reason text."
                    ),
                command: signIn
            ))
        case .timedOut:
            setProbe(.cachedLogin, status: .red(
                message: String(
                    localized: "The Steam sign-in check timed out. Steam's servers may be unreachable from this network.",
                    bundle: .appLanguage, comment: "Steam sign-in diagnostic when SteamCMD did not finish in time."
                ),
                command: nil
            ))
        case .steamCMDUnavailable:
            setProbe(.cachedLogin, status: .red(
                message: String(
                    localized: "SteamCMD could not be launched. Open Settings › Workshop › Steam connection to install it or locate an existing copy.",
                    bundle: .appLanguage, comment: "Steam sign-in diagnostic when the bound SteamCMD binary could not run."
                ),
                command: nil
            ))
        case .refused:
            setProbe(.cachedLogin, status: .red(message: Self.connectorRefusedMessage, command: nil))
        case .unrecognized:
            // Never green on output nobody has seen before — that is how the old
            // Doctor produced confident-but-wrong results.
            let tail = redacted(result.diagnosticTail).replacingOccurrences(of: "\n", with: " ⏎ ")
            setProbe(.cachedLogin, status: .red(
                message: String(
                    localized: "Steam returned an unrecognized response. Raw tail: \(tail)",
                    bundle: .appLanguage, comment: "Steam sign-in diagnostic for unparsed SteamCMD output; %@ is the redacted output tail."
                ),
                command: nil
            ))
        }
    }

    // MARK: - Workshop download

    var isDownloadReady: Bool { downloadBlocker == nil }

    /// Stricter than `isDownloadReady`: the session must have been proven this launch, not merely not refuted.
    var isDownloadConfirmed: Bool {
        downloadBlocker == nil && isGreen(.cachedLogin)
    }

    /// The first setup step a download still lacks.
    enum DownloadBlocker: Equatable {
        case steamCMD
        case library
        case account
        case session
    }

    var downloadBlocker: DownloadBlocker? {
        // Only an actual red identity verdict blocks; `.notRun` stays allowed
        // because probe results are not persisted across launches.
        if case .red? = probes[.binaryIdentity]?.status {
            return .steamCMD
        }
        guard hasBoundBinary else { return .steamCMD }
        guard workdirBookmarkData != nil, !workdirResolutionFailed else { return .library }
        guard username.map(SteamCMDUsernameRule.isValid) ?? false else { return .account }
        // Unknown after launch is not logged out, and a network failure is not a missing account. Only a credential verdict blocks.
        switch cachedLoginVerdict {
        case .noCachedSession?, .sessionExpired?, .loginFailed?:
            return .session
        default:
            return nil
        }
    }

    var downloadBlockerMessage: String? {
        switch downloadBlocker {
        case .none:
            nil
        case .steamCMD:
            String(
                localized: "Set up SteamCMD first — Steam downloads run through it.",
                bundle: .appLanguage, comment: "Reason the automatic scene-resources download is unavailable: no SteamCMD."
            )
        case .library:
            String(
                localized: "Authorize your Steam library folder first.",
                bundle: .appLanguage, comment: "Reason the automatic scene-resources download is unavailable: the Steam library is not authorized."
            )
        case .account:
            String(
                localized: "Sign in to Steam first — the download runs as your own account.",
                bundle: .appLanguage, comment: "Reason the automatic scene-resources download is unavailable: no Steam account."
            )
        case .session:
            String(
                localized: "Loomscreen's download session is unavailable. Reconnect this account; your Steam app sign-in is separate.",
                bundle: .appLanguage, comment: "SteamCMD download needs renewed private-profile authentication."
            )
        }
    }

    /// Invoke onContentReady while workdir security scope is still held.
    func downloadWorkshopItem<Imported: Sendable>(
        _ itemID: UInt64,
        onProgress: SteamCMDProgressHandler? = nil,
        onContentReady: @MainActor @Sendable (URL) async -> Imported
    ) async -> WorkshopItemDownloadResult<Imported> {
        await downloadWorkshopItem(itemID, onProgress: onProgress, onPhase: nil, onContentReady: onContentReady)
    }

    func downloadWorkshopItem<Imported: Sendable>(
        _ itemID: UInt64,
        onProgress: SteamCMDProgressHandler?,
        onPhase: (@Sendable (SteamOperationProgress.Phase) -> Void)?,
        onContentReady: @MainActor @Sendable (URL) async -> Imported
    ) async -> WorkshopItemDownloadResult<Imported> {
        do {
            return try await operationCoordinator.withOperation(.workshopDownload) { [weak self] _ in
                guard let self else {
                    return .failed(reason: String(localized: "Workshop download session ended.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."))
                }
                return await performDownloadWorkshopItem(
                    itemID,
                    onProgress: onProgress,
                    onPhase: onPhase,
                    onContentReady: onContentReady
                )
            }
        } catch is CancellationError {
            return .failed(reason: String(localized: "Download cancelled.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."))
        } catch {
            return .failed(reason: redacted(error.localizedDescription))
        }
    }

    private func performDownloadWorkshopItem<Imported: Sendable>(
        _ itemID: UInt64,
        onProgress: SteamCMDProgressHandler?,
        onPhase: (@Sendable (SteamOperationProgress.Phase) -> Void)?,
        onContentReady: @MainActor @Sendable (URL) async -> Imported
    ) async -> WorkshopItemDownloadResult<Imported> {
        guard let username, SteamCMDUsernameRule.isValid(username) else {
            return .notConfigured(reason: String(localized: "Choose your Steam account in the Steam connection sheet first.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."))
        }
        guard (try? resolveBinaryURL()) != nil else {
            return .notConfigured(reason: SteamCMDDoctorError.missingBinaryBinding.errorDescription ?? "No SteamCMD binary is selected.")
        }
        // The import reads the folder and mints its own per-project bookmark, so the scope stays open across the handoff.
        let access: WorkdirAccess
        do {
            access = try beginWorkdirAccess()
        } catch {
            return .notConfigured(reason: error.localizedDescription)
        }
        defer { access.end() }
        let steamRoot = access.url
        // No digest means the binding never completed its identity probe. This is a readiness check, not an authorization one.
        guard lastBinarySHA256 != nil else { return .untrustedBinary }

        let generation = accountGeneration
        let bindingRevision = defaultsRevision
        let reply = await downloadOperation(
            String(itemID),
            username,
            steamRoot.path(percentEncoded: false),
            { @Sendable update in
                onPhase?(update.phase)
                onProgress?(update.fraction.map { $0 * 100 }, update.downloadedBytes, update.totalBytes)
            }
        )
        let result: SteamWorkshopDownloadResult
        switch reply {
        case let .success(download): result = download
        case let .failure(failure): return .failed(reason: failure.userFacingReason)
        }
        noteExecutionReceipt(result.executedBinaryPath)
        switch result.outcome {
        case .downloaded:
            noteSuccessfulSteamOperation(generation: generation)
            guard isCurrentDownload(generation: generation, bindingRevision: bindingRevision) else {
                return .failed(reason: String(localized: "Download cancelled.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."))
            }
            guard result.itemPath != nil else { return .failed(reason: String(localized: "Download reported no folder.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message.")) }
            let folder = await authorizedDownloadedItemDirectory(
                workshopID: String(itemID),
                steamRoot: steamRoot
            )
            guard isCurrentDownload(generation: generation, bindingRevision: bindingRevision) else {
                return .failed(reason: String(localized: "Download cancelled.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."))
            }
            guard let folder else {
                return .failed(reason: String(
                    localized: "The download wasn't saved to your authorized Steam library, so it wasn't imported.",
                    bundle: .appLanguage, comment: "Workshop download refused: the item directory failed containment revalidation under the authorized Steam library."
                ))
            }
            return await .imported(onContentReady(folder))
        case .loginRequired:
            noteOperationReportedLoginRequired(generation: generation)
            return .loginRequired
        case .steamUnreachable:
            return .steamUnreachable
        case .removedFromSteam:
            return .removedFromSteam
        case .timedOut:
            return .timedOut
        case .steamCMDUnavailable:
            return .notConfigured(reason: String(
                localized: "SteamCMD could not be launched. Open Settings › Workshop › Steam connection to install it or locate an existing copy.",
                bundle: .appLanguage, comment: "Steam sign-in diagnostic when the bound SteamCMD binary could not run."
            ))
        case .refused:
            return .failed(reason: Self.connectorRefusedMessage)
        case .cancelled:
            return .failed(reason: String(localized: "Download cancelled.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."))
        case .unrecognized:
            return .failed(reason: Self.unrecognizedDownloadReason(result, redactedTail: redacted(result.diagnosticTail)))
        }
    }

    nonisolated static func unrecognizedDownloadReason(_ result: SteamWorkshopDownloadResult, redactedTail: String) -> String {
        let summary: String? = switch (result.failureDetail, result.terminationSignal, result.exitCode) {
        case (.leftInPrivateProfile, _, _):
            String(
                localized: "SteamCMD saved the item to its private profile instead of your Steam library.", bundle: .appLanguage,
                comment: "Workshop download failure: SteamCMD ignored the requested install folder. Followed by SteamCMD's raw output."
            )
        case (.invalidCommittedItem, _, _):
            String(
                localized: "SteamCMD reported the download as complete, but the downloaded project or its content is invalid.", bundle: .appLanguage,
                comment: "Workshop download failure: SteamCMD claimed success but the item on disk is missing or unreadable. Followed by SteamCMD's raw output."
            )
        case let (nil, signal?, _):
            String(
                localized: "SteamCMD was terminated by signal \(Int(signal)).", bundle: .appLanguage,
                comment: "Workshop download failure: SteamCMD crashed. Placeholder is the POSIX signal number. Followed by SteamCMD's raw output."
            )
        case let (nil, nil, status?) where status != 0:
            String(
                localized: "SteamCMD exited with status \(Int(status)).", bundle: .appLanguage,
                comment: "Workshop download failure: SteamCMD quit with a non-zero exit code. Placeholder is the exit code. Followed by SteamCMD's raw output."
            )
        default:
            nil
        }
        return [summary, redactedTail].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// `result.itemPath` is a claim from the connector's JSON, not an authorization; revalidate among the library's own items before the importer sees a URL.
    func authorizedDownloadedItemDirectory(workshopID: String, steamRoot: URL) async -> URL? {
        let generation = accountGeneration
        let bindingRevision = defaultsRevision
        let inventory = workshopFileInventory
        let discovery = Task.detached(priority: .utility) { @Sendable in
            guard !Task.isCancelled,
                  let candidate = inventory.projectFolders(
                      under: steamRoot,
                      anchoredTo: steamRoot
                  ).first(where: { $0.url.lastPathComponent == workshopID }),
                  !Task.isCancelled
            else { return nil as URL? }
            return inventory.revalidatedURL(for: candidate, requiringProjectJSON: true)
        }
        let folder = await withTaskCancellationHandler {
            await discovery.value
        } onCancel: {
            discovery.cancel()
        }
        guard isCurrentDownload(generation: generation, bindingRevision: bindingRevision) else { return nil }
        return folder
    }

    private func isCurrentDownload(generation: Int, bindingRevision: UInt64) -> Bool {
        !Task.isCancelled && accountGeneration == generation && defaultsRevision == bindingRevision
    }

    func enumerateDownloadedItemFolders(_ body: @MainActor (URL) async -> Void) async {
        let inventory = workshopFileInventory

        if let access = try? beginWorkdirAccess() {
            defer { access.end() }
            let workdir = access.url
            let projects = await Task.detached(priority: .utility) {
                inventory.projectFolders(
                    under: workdir,
                    anchoredTo: workdir
                )
            }.value
            for candidate in projects {
                let project = await Task.detached(priority: .utility) {
                    inventory.revalidatedURL(
                        for: candidate,
                        requiringProjectJSON: true
                    )
                }.value
                guard let project else { continue }
                await body(project)
            }
        }
    }

    // MARK: - Helpers

    /// A result with no receipt ran nothing; it must not erase the last one.
    func noteExecutionReceipt(_ path: String?) {
        guard let path else { return }
        lastExecutedBinaryPath = path
    }

    /// Last SHA-256 verified as an intact Valve build. Transient — re-verified
    /// each launch and whenever the SHA changes.
    @ObservationIgnored private var verifiedBinarySHA256: String?

    /// The most recent inspection that reached a verdict. Cleared by a restore, which judged nothing.
    @ObservationIgnored private var lastInspection: SteamCMDBinaryInspection?

    /// Valid only from a run's start until the next SteamCMD launch: SteamCMD rewrites its own executable, so `launchSteamCMD` drops it.
    @ObservationIgnored var runScopedInspections: [String: SteamCMDBinaryInspection] = [:]

    func beginProbeRun() {
        runScopedInspections.removeAll()
    }

    func launchSteamCMD(
        _ authorization: SteamCMDBinaryExecutionAuthorization,
        args: [String]
    ) async -> SteamCMDRunResult {
        let result = await Self.probe(authorization, args: args)
        noteExecutionReceipt(result.executedBinaryPath)
        runScopedInspections.removeAll()
        return result
    }

    var greenFingerprint: DoctorGreenFingerprint? {
        get {
            guard let data = defaults.data(forKey: Keys.greenFingerprint) else { return nil }
            return try? JSONDecoder().decode(DoctorGreenFingerprint.self, from: data)
        }
        set {
            setOptional(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Keys.greenFingerprint)
        }
    }

    func inspect(path: String) async -> Result<SteamCMDBinaryInspection, SteamConnectorFailure> {
        if let reused = runScopedInspections[path] {
            return .success(reused)
        }
        let reply = await SteamConnectorClient.inspectSteamCMDBinary(path: path)
        if case let .success(inspection) = reply, inspection.unavailableReason == nil, inspection.exists {
            lastInspection = inspection
            runScopedInspections[path] = inspection
        }
        return reply
    }

    typealias SteamCMDProgressHandler = @Sendable (
        _ percent: Double?, _ downloadedBytes: UInt64?, _ totalBytes: UInt64?
    ) -> Void

    /// `killed` means the connector never produced a verdict, not that a child was signalled.
    struct SteamCMDRunResult: Sendable {
        let exitCode: Int32?
        let stdout: String
        let stderr: String
        let timedOut: Bool
        let killed: Bool
        var executedBinaryPath: String? = nil
        var connectorFailure: SteamConnectorFailure?
    }

    struct SteamCMDBinaryExecutionAuthorization: Equatable, Sendable {
        let canonicalPath: String
        let sha256: String
    }

    /// 120, not 30: a fresh SteamCMD bootstrap self-updates with up to two exit-42 restarts inside one probe, and slow networks need the headroom.
    static let probeLaunchTimeout: TimeInterval = 120

    private static func probe(
        _ authorization: SteamCMDBinaryExecutionAuthorization,
        args: [String],
        timeout: TimeInterval = SteamCMDDoctorService.probeLaunchTimeout
    ) async -> SteamCMDRunResult {
        let run: SteamCMDProbeRun
        switch await SteamConnectorClient.runSteamCMDProbe(arguments: args, timeout: timeout) {
        case let .success(reply):
            run = reply
        case let .failure(failure):
            return SteamCMDRunResult(
                exitCode: nil,
                stdout: "",
                stderr: failure.userFacingReason,
                timedOut: false,
                killed: true,
                connectorFailure: failure
            )
        }
        if let refusal = run.refusalReason {
            return SteamCMDRunResult(
                exitCode: nil, stdout: "", stderr: refusal, timedOut: false, killed: true
            )
        }
        return SteamCMDRunResult(
            exitCode: run.exitCode,
            stdout: run.output,
            stderr: "",
            timedOut: run.timedOut,
            killed: false,
            executedBinaryPath: run.executedBinaryPath
        )
    }

    private func trustedExecutionAuthorization(
        for binary: URL
    ) async -> Result<SteamCMDBinaryExecutionAuthorization, SteamCMDDoctorError> {
        let didStart = binary.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                binary.stopAccessingSecurityScopedResource()
            }
        }
        let path = binary.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let inspection = await inspect(path: path)
        let trust = Self.executionTrust(path: path, inspection: inspection, cachedSHA256: verifiedBinarySHA256)
        verifiedBinarySHA256 = trust.verifiedSHA256
        return trust.result
    }

    /// Busy and unreachable are no verdict, so both keep the cached SHA. A busy reply also reads `exists == false`, so nothing may judge existence ahead of `evaluateTrust`.
    nonisolated static func executionTrust(
        path: String,
        inspection reply: Result<SteamCMDBinaryInspection, SteamConnectorFailure>,
        cachedSHA256: String?
    ) -> (result: Result<SteamCMDBinaryExecutionAuthorization, SteamCMDDoctorError>, verifiedSHA256: String?) {
        let inspection: SteamCMDBinaryInspection
        switch reply {
        case let .success(answer): inspection = answer
        case let .failure(failure): return (.failure(.connectorUnavailable(failure)), cachedSHA256)
        }
        let decision = evaluateTrust(inspection: inspection, cachedSHA256: cachedSHA256)
        guard inspection.unavailableReason == nil else {
            return (.failure(.connectorBusy), decision.verifiedSHA256)
        }
        guard decision.isTrusted, let currentSHA = inspection.sha256 else {
            return (.failure(.untrustedBinary), decision.verifiedSHA256)
        }
        return (.success(SteamCMDBinaryExecutionAuthorization(canonicalPath: path, sha256: currentSHA)), decision.verifiedSHA256)
    }

    /// An unchanged SHA must skip re-verification; a changed SHA must be re-verified against Valve's team identifier before it is trusted again.
    struct TrustDecision: Equatable {
        let isTrusted: Bool
        let verifiedSHA256: String?
    }

    nonisolated static func evaluateTrust(
        inspection: SteamCMDBinaryInspection,
        cachedSHA256: String?
    ) -> TrustDecision {
        // No verdict is not a negative verdict. Dropping the cached digest here would make the next run re-spawn codesign for a binary nothing has said is bad.
        guard inspection.unavailableReason == nil else {
            return TrustDecision(isTrusted: false, verifiedSHA256: cachedSHA256)
        }
        guard inspection.exists, let currentSHA = inspection.sha256 else {
            return TrustDecision(isTrusted: false, verifiedSHA256: nil)
        }
        guard currentSHA != cachedSHA256 else {
            return TrustDecision(isTrusted: true, verifiedSHA256: cachedSHA256)
        }
        guard inspection.signatureValid,
              inspection.teamIdentifier == valveTeamIdentifier else {
            return TrustDecision(isTrusted: false, verifiedSHA256: nil)
        }
        return TrustDecision(isTrusted: true, verifiedSHA256: currentSHA)
    }


    func resolveBinaryURL() throws -> URL {
        guard let path = binaryPath else { throw SteamCMDDoctorError.missingBinaryBinding }
        return URL(fileURLWithPath: path)
    }

    /// The library's sandbox scope, held on the URL of the resolve that produced it until `end()`.
    struct WorkdirAccess {
        let url: URL
        let isOpen: Bool
        /// The resolved URL itself; `url` is a derived copy that cannot open the scope.
        let scopedURL: URL

        init(url: URL, scopedURL: URL) {
            self.url = url
            self.scopedURL = scopedURL
            isOpen = scopedURL.startAccessingSecurityScopedResource()
        }

        func end() {
            if isOpen {
                scopedURL.stopAccessingSecurityScopedResource()
            }
        }
    }

    func resolveWorkdirURL() throws -> URL {
        let access = try beginWorkdirAccess()
        access.end()
        return access.url
    }

    func beginWorkdirAccess() throws -> WorkdirAccess {
        guard let data = workdirBookmarkData else { throw SteamCMDDoctorError.missingWorkdirBinding }
        switch bookmarkResolver.resolve(data, target: .transient) {
        case .success(let resolved):
            let url = resolved.url.resolvingSymlinksInPath().standardizedFileURL
            let access = WorkdirAccess(url: url, scopedURL: resolved.url)
            // Outside the container only a live sandbox extension opens the library; without one every scan reads as empty.
            guard WPEEngineAssetsLibrary.isContainerInternal(url) || (resolved.isSecurityScoped && access.isOpen) else {
                access.end()
                workdirResolutionFailed = true
                Logger.repeatedWarning("Steam library grant resolved without sandbox access; re-authorization needed", source: .steamLibraryGrant, category: .workshop)
                throw SteamCMDDoctorError.bookmarkResolution(url.path(percentEncoded: false))
            }
            if resolved.didRefresh {
                // The shared resolver refreshes with read-only scope, but workdir needs write access — recreate the bookmark with write scope and persist.
                if let refreshed = try? Self.makeBookmark(for: url, readOnly: false) {
                    workdirBookmarkData = refreshed
                }
            }
            workdirDisplayPath = url.path(percentEncoded: false)
            workdirResolutionFailed = false
            return access
        case .failure(let failure):
            workdirResolutionFailed = true
            throw SteamCMDDoctorError.bookmarkResolution(failure.localizedDescription)
        }
    }

    private func refreshDisplayPaths() {
        binaryDisplayPath = defaults.string(forKey: Keys.binaryPath)
        guard let data = defaults.data(forKey: Keys.workdirBookmark) else {
            workdirDisplayPath = nil
            return
        }
        // Bytes that no longer resolve, or resolve without sandbox access, are a broken grant
        // from the first frame, not only after some later probe happens to notice.
        guard case let .success(resolved) = bookmarkResolver.resolve(data, target: .transient) else {
            workdirDisplayPath = nil
            workdirResolutionFailed = true
            return
        }
        let url = resolved.url.resolvingSymlinksInPath().standardizedFileURL
        workdirDisplayPath = url.path(percentEncoded: false)
        if !resolved.isSecurityScoped, !WPEEngineAssetsLibrary.isContainerInternal(url) {
            workdirResolutionFailed = true
        }
    }

    private static func makeBookmark(for url: URL, readOnly: Bool) throws -> Data {
        do {
            let options = SecurityScopedBookmarkResolver.creationOptions(
                readOnly ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess] : [.withSecurityScope]
            )
            return try SecurityScopedBookmarkResolver.withScopedAccess(url) { _ in
                try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
            }
        } catch {
            throw SteamCMDDoctorError.bookmarkCreation(error.localizedDescription)
        }
    }

    private func setOptional(_ value: Data?, forKey key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    private func setOptional(_ value: String?, forKey key: String) {
        if let value, !value.isEmpty {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    func setProbe(
        _ kind: DoctorProbeKind, status: DoctorProbeStatus, lastRun: Date = Date(), connectorFailed: Bool = false
    ) {
        probes[kind] = DoctorProbeReport(id: kind, status: status, lastRun: lastRun)
        if connectorFailed {
            connectorFailedProbes.insert(kind)
        } else {
            connectorFailedProbes.remove(kind)
        }
    }

    /// A nil reply after the caller left is no verdict: the probe goes back to unrun so the next visit runs it again.
    func resetIfCancelled(_ kind: DoctorProbeKind) -> Bool {
        guard Task.isCancelled else { return false }
        setProbe(kind, status: .notRun, connectorFailed: true)
        return true
    }

    private func finishProbeRun() {
        let blockingFailures = probes.values.reduce(0) { partial, report in
            guard case .red = report.status, !report.id.isAdvisory else { return partial }
            return partial + 1
        }
        let allGreen = DoctorProbeKind.allCases.allSatisfy { kind in
            guard let report = probes[kind], case .green = report.status else { return false }
            return true
        }
        state = .done(allGreen: allGreen, blockingFailures: blockingFailures)
        updateGreenFingerprint()
    }

    func updateGreenFingerprint() {
        let contradicted = Self.binaryProbeKinds.contains { kind in
            switch probes[kind]?.status {
            // Yellow is no verdict, or a signature doubt `canRestoreGreen` refuses anyway; only red overturns the record.
            case .red: true
            default: false
            }
        }
        guard !contradicted else {
            greenFingerprint = nil
            return
        }
        guard Self.binaryProbeKinds.allSatisfy(isGreen),
              let path = binaryPath,
              let inspection = lastInspection,
              let sha256 = inspection.sha256
        else { return }
        greenFingerprint = DoctorGreenFingerprint(
            binaryPath: path,
            sha256: sha256,
            isHardenedRuntime: inspection.isHardenedRuntime,
            recordedAt: Date()
        )
    }

    /// Demote the probe when a live operation reports login required so `isDownloadReady` stops saying yes.
    func noteOperationReportedLoginRequired(generation: Int) {
        guard generation == accountGeneration else { return }
        cachedLoginVerdict = .sessionExpired
        // Prefer the receipt: the Terminal command should name the binary that
        // actually failed, not the one the UI happens to have bound.
        let binary = lastExecutedBinaryPath.map { URL(fileURLWithPath: $0) } ?? (try? resolveBinaryURL())
        let signIn = binary.flatMap { binary in
            username.map { command(binary: binary, args: ["+login", $0, "+quit"]) }
        }
        setProbe(.cachedLogin, status: .yellow(
            message: String(
                localized: "Loomscreen's download session is unavailable. Reconnect this account; your Steam app sign-in is separate.",
                bundle: .appLanguage, comment: "SteamCMD download needs renewed private-profile authentication."
            ),
            command: signIn
        ))
    }

    func noteSuccessfulSteamOperation(generation: Int) {
        guard generation == accountGeneration, let username else { return }
        cachedLoginVerdict = .sessionValid
        setProbe(.cachedLogin, status: .green(detail: redacted(String(
            localized: "Signed in to Steam as \(username).",
            bundle: .appLanguage, comment: "Steam sign-in diagnostic detail; %@ is the Steam account name."
        ))))
    }

    func isGreen(_ kind: DoctorProbeKind) -> Bool {
        guard let report = probes[kind], case .green = report.status else { return false }
        return true
    }

    func redacted(_ raw: String) -> String {
        redact(raw, paths: [workdirDisplayPath].compactMap(\.self), placeholder: "<workdir>")
    }

    func redact(_ raw: String, paths: [String], placeholder: String) -> String {
        var output = raw
        for path in paths.sorted(by: { $0.count > $1.count }) where !path.isEmpty {
            output = output.replacingOccurrences(of: path, with: placeholder)
        }
        output = WorkshopDiagnosticRedactor.redact(output)
        if let username, !username.isEmpty {
            output = output.replacingOccurrences(of: username, with: "<steam_username>")
        }
        return output
    }

    private func command(binary: URL, args: [String]) -> String {
        var words = [binary.path(percentEncoded: false)] + args
        if let account = SteamCMDProfile.account(in: args), let home = try? SteamCMDProfile.home(accountName: account) {
            words = ["/usr/bin/env", "HOME=\(home.path(percentEncoded: false))"] + words
        }
        return words.map(Self.shellEscaped).joined(separator: " ")
    }

    /// A SteamCMD-only installation has no client config in the content library.
    /// Its canonical library folder is still valid; SteamCMD credentials live elsewhere.
    static func isLibraryRoot(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().standardizedFileURL == SteamLibraryPaths.steamRoot().resolvingSymlinksInPath().standardizedFileURL
            || FileManager.default.isReadableFile(atPath: url.appendingPathComponent("config/config.vdf").path(percentEncoded: false))
    }

    private func xattrCommand(for binary: URL) -> String {
        "xattr -dr com.apple.quarantine \(Self.shellEscaped(binary.path(percentEncoded: false)))"
    }

    nonisolated static func shellEscaped(_ value: String) -> String {
        if value.range(of: #"[^A-Za-z0-9_@%+=:,./-]"#, options: .regularExpression) == nil {
            return value
        }
        return "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
#endif
