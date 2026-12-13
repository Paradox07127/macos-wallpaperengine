#if !LITE_BUILD
import Foundation
import LiveWallpaperCore

extension SteamCMDDoctorService {
    static var setupRequiredMessage: String {
        String(localized: "SteamCMD was found but needs setup on this Mac. Loomscreen can download and prepare a verified copy automatically.", bundle: .appLanguage, comment: "Recovery after Locate automatically finds a SteamCMD copy that cannot be used.")
    }

    /// Unbound means no launch was accepted; discovery can still have verified
    /// signature/quarantine facts. Do not replace them with "not selected".
    func reportUnboundBinaryProbe(_ kind: DoctorProbeKind) -> Bool {
        guard !hasBoundBinary, let diagnosis = lastAutoDetectDiagnosis,
              Self.binaryProbeKinds.contains(kind) else { return false }
        let status: DoctorProbeStatus
        switch kind {
        case .binaryIdentity:
            let message = diagnosis.needsInAppSetup ? Self.setupRequiredMessage
                : (diagnosis.unavailableReason ?? diagnosis.remedy ?? (lastAutoDetectBindError ?? .binaryResolution).localizedDescription)
            status = diagnosis.unavailableReason == nil
                ? .red(message: message, command: nil) : .yellow(message: message, command: nil)
        case .codeSignature:
            if let signature = diagnosis.signature {
                status = signature.isValveSigned
                    ? .green(detail: String(localized: "Verified Valve build (TeamIdentifier=MXGJJ98X76).", bundle: .appLanguage))
                    : .red(message: String(localized: "SteamCMD is not a verified Valve build.", bundle: .appLanguage), command: nil)
            } else {
                status = .notRun
            }
        case .gatekeeperQuarantine:
            if diagnosis.canonicalPath == nil {
                status = .notRun
            } else if diagnosis.isQuarantined {
                status = .red(message: String(localized: "SteamCMD has the Gatekeeper quarantine attribute. macOS may block it on launch.", bundle: .appLanguage), command: nil)
            } else {
                status = .yellow(message: String(localized: "SteamCMD has no quarantine attribute. Its launch check has not completed.", bundle: .appLanguage), command: nil)
            }
        default: return false
        }
        setProbe(kind, status: status, lastRun: lastAutoDetectDate ?? Date())
        return true
    }

    func diagnosticsJSON() async -> String? {
        // Fetched first so a failure of this very request is in the list below.
        let crashReports = await SteamConnectorClient.recentCrashReports()
        var reports: [String: Any] = [:]
        for kind in DoctorProbeKind.allCases {
            let report = probes[kind]
            var info: [String: Any] = [:]
            switch report?.status ?? .notRun {
            case .notRun: info["status"] = "notRun"
            case .running: info["status"] = "running"
            case let .green(detail):
                info["status"] = "green"
                info["detail"] = sanitizeForExport(detail)
            case let .yellow(message, command), let .red(message, command):
                if case .red? = report?.status {
                    info["status"] = "red"
                } else {
                    info["status"] = "yellow"
                }
                info["message"] = sanitizeForExport(message)
                info["command"] = sanitizeForExport(command)
            }
            if let lastRun = report?.lastRun, lastRun > .distantPast {
                info["lastRun"] = ISO8601DateFormatter().string(from: lastRun)
            }
            if kind == .cachedLogin {
                info["sessionStorage"] = "isolated-per-account-v1"
                info["diagnosticTail"] = sanitizeForExport(cachedLoginDiagnosticTail)
                info["exitCode"] = cachedLoginExitCode
            }
            reports[kind.rawValue] = info
        }
        var payload: [String: Any] = [
            "phase": "doctor", "ts": ISO8601DateFormatter().string(from: Date()),
            "binaryPath": binaryDisplayPath != nil ? "<bound>" : "<unbound>",
            "workdirPath": workdirDisplayPath != nil ? "<bound>" : "<unbound>",
            "hasUsername": username != nil, "state": String(describing: state), "probes": reports,
        ]
        if let diagnosis = lastAutoDetectDiagnosis {
            var detection: [String: Any] = [
                "source": diagnosis.source.rawValue,
                "foundBinary": diagnosis.canonicalPath != nil,
                "isUsable": diagnosis.isUsable,
                "isQuarantined": diagnosis.isQuarantined,
                "launchAttempted": diagnosis.launch != nil,
                "needsInAppSetup": diagnosis.needsInAppSetup,
                "resolutionFailure": sanitizeForExport(diagnosis.resolutionFailure),
                "unavailableReason": sanitizeForExport(diagnosis.unavailableReason),
            ]
            if let date = lastAutoDetectDate {
                detection["lastRun"] = ISO8601DateFormatter().string(from: date)
            }
            if let signature = diagnosis.signature {
                detection["signature"] = ["isValid": signature.isValid, "teamIdentifier": signature.teamIdentifier ?? "unknown", "isValveSigned": signature.isValveSigned]
            }
            if let launch = diagnosis.launch {
                detection["launch"] = ["outcome": launch.outcome.rawValue, "exitCode": launch.exitCode,
                                       "timeout": launch.timeout, "outputTail": sanitizeForExport(launch.outputTail)]
            } else {
                detection["launch"] = NSNull()
            }
            payload["autoDetection"] = detection
        } else {
            payload["autoDetection"] = ["status": "notRun"]
        }
        payload["connectorFailures"] = SteamConnectorClient.recentFailures.map { failure -> [String: Any] in
            var entry: [String: Any] = [
                "ts": ISO8601DateFormatter().string(from: failure.date),
                "call": sanitizeForExport(failure.call),
                "kind": sanitizeForExport(failure.kind.label),
                "errorDomain": sanitizeForExport(failure.errorDomain),
                "debugDescription": sanitizeForExport(failure.debugDescription),
            ]
            entry["errorCode"] = failure.errorCode
            if case let .timedOut(seconds) = failure.kind {
                entry["timeoutSeconds"] = seconds
            }
            if case let .invalid(status) = failure.kind {
                entry["hostSignatureStatus"] = Int(status)
            }
            return entry
        }
        switch crashReports {
        case let .success(crashReports):
            payload["connectorCrashReports"] = crashReports.map { report -> [String: Any] in
                [
                    "timestamp": sanitizeForExport(report.timestamp),
                    "appVersion": sanitizeForExport(report.appVersion),
                    "exceptionType": sanitizeForExport(report.exceptionType),
                    "signal": sanitizeForExport(report.signal),
                    "termination": sanitizeForExport(report.termination),
                    "asi": report.asi.map { sanitizeForExport($0) },
                    "crashedThreadFrames": report.crashedThreadFrames.map { frame in
                        [
                            "image": sanitizeForExport(frame.image),
                            "symbol": sanitizeForExport(frame.symbol),
                            "source": sanitizeForExport(frame.source),
                        ]
                    },
                ]
            }
        case let .failure(failure):
            payload["connectorCrashReports"] = [
                "status": "unavailable",
                "failure": sanitizeForExport(failure.kind.label),
                "reason": sanitizeForExport(failure.userFacingReason),
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func sanitizeForExport(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        let paths = [workdirDisplayPath, binaryDisplayPath, lastAutoDetectDiagnosis?.canonicalPath].compactMap(\.self)
            + (lastAutoDetectDiagnosis?.rejectedExistingPaths ?? [])
        return redact(value, paths: paths, placeholder: "<path>")
    }
}

extension SteamCMDDiagnosis {
    var remedy: String? {
        if let reason = unavailableReason {
            return String(
                localized: "The Steam connector did not finish the check (\(reason)). Run it again.",
                bundle: .appLanguage, comment: "SteamCMD setup remedy when the connector reached no verdict; %@ is its reason."
            )
        }
        guard let path = canonicalPath else {
            let detail = resolutionFailure.map { " (\($0))" } ?? ""
            // Preserve the existing-copy evidence, but send first installs and
            // recovery through the same managed-install entry point.
            if let found = rejectedExistingPaths.first {
                return String(
                    localized: "SteamCMD is installed at \(found), but Loomscreen could not use it\(detail). Choose Set up SteamCMD in Workshop settings to let Loomscreen install its own copy, or choose another existing steamcmd binary yourself.",
                    bundle: .appLanguage, comment: "SteamCMD setup remedy; first %@ is the unusable copy's path, second is an optional parenthesised reason (may be empty)."
                )
            }
            return String(
                localized: "SteamCMD was not found on this Mac\(detail). Choose Set up SteamCMD in Workshop settings to let Loomscreen install it, or choose an existing steamcmd binary yourself.",
                bundle: .appLanguage, comment: "SteamCMD setup remedy; %@ is an optional parenthesised reason (may be empty)."
            )
        }
        let command = SteamCMDDoctorService.shellEscaped(path)
        // A trust-gate refusal has no launch receipt. Explain the gate before
        // falling back to the missing-receipt message.
        if launch == nil || launch?.outcome == .couldNotSpawn {
            if signature?.isValveSigned != true {
                return String(
                    localized: "Loomscreen did not start SteamCMD at \(path) because its Valve signature could not be verified. Choose Set up SteamCMD in Workshop settings to let Loomscreen install its own copy.",
                    bundle: .appLanguage, comment: "SteamCMD setup remedy; %@ is the SteamCMD path."
                )
            }
            if isQuarantined {
                return String(
                    localized: "macOS quarantined \(path), and a quarantined command-line binary cannot be launched at all. Clear it with `xattr -d com.apple.quarantine \(command)`, then run the check again.",
                    bundle: .appLanguage, comment: "SteamCMD setup remedy; both %@ are the SteamCMD path. Keep the Terminal command verbatim."
                )
            }
        }
        guard let launch else {
            return String(
                localized: "Loomscreen did not start SteamCMD at \(path) during this check. Run the check again; you do not need to launch SteamCMD manually first.",
                bundle: .appLanguage, comment: "SteamCMD setup remedy; %@ is the SteamCMD path."
            )
        }

        switch launch.outcome {
        case .couldNotSpawn:
            return String(
                localized: "\(path) could not be launched: \(Self.condensed(launch.outputTail)). Check that it is executable with `chmod +x \(command)`.",
                bundle: .appLanguage, comment: "SteamCMD setup remedy; first and last %@ are the SteamCMD path, the middle one is its raw output. Keep the Terminal command verbatim."
            )
        case .timedOut:
            return String(
                localized: "SteamCMD did not finish its first run within \(Int(launch.timeout)) seconds. It self-updates on first launch, so this is usually a network problem — run `\(command) +quit` in Terminal once and let it finish.",
                bundle: .appLanguage, comment: "SteamCMD setup remedy; %lld is seconds, %@ is the SteamCMD path. Keep the Terminal command verbatim."
            )
        case .exitedNonZero:
            return String(
                localized: "SteamCMD exited with status \(Int(launch.exitCode)): \(Self.condensed(launch.outputTail)). Running `\(command) +quit` in Terminal shows the full log.",
                bundle: .appLanguage, comment: "SteamCMD setup remedy; %lld is the exit status, first %@ its raw output, second the SteamCMD path. Keep the Terminal command verbatim."
            )
        case .succeeded:
            guard let signature, !signature.isValveSigned else { return nil }
            return String(
                localized: "SteamCMD runs, but \(path) is not signed by Valve (team \(signature.teamIdentifier ?? "unknown")). Replace it with a copy from Valve, or let Loomscreen install its own.",
                bundle: .appLanguage, comment: "SteamCMD setup remedy; first %@ is the SteamCMD path, second its code-signing team identifier."
            )
        }
    }

    /// The tail is up to a megabyte and the remedy is one sentence in a label.
    private static func condensed(_ text: String) -> String {
        let flattened = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return flattened.count <= 200 ? flattened : "…" + String(flattened.suffix(200))
    }
}
#endif
