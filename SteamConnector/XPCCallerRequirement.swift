import Foundation
import os
import Security

enum XPCCallerRequirement {
    /// nil when there is no Team ID (ad-hoc signing) or an input has a character outside `[A-Za-z0-9.-]`,
    /// which could otherwise rewrite the requirement's grammar.
    static func requirement(hostIdentifier: String, teamIdentifier: String?) -> String? {
        let isSafe = { (value: String) in
            !value.isEmpty && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
        }
        guard let teamIdentifier, isSafe(hostIdentifier), isSafe(teamIdentifier) else { return nil }
        return "anchor apple generic and identifier \"\(hostIdentifier)\" and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }

    /// nil for ad-hoc signing, which has no Team ID.
    static func ownTeamIdentifier() -> String? {
        var selfCode: SecCode?
        var selfStaticCode: SecStaticCode?
        var signingInformation: CFDictionary?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode,
              SecCodeCopyStaticCode(selfCode, [], &selfStaticCode) == errSecSuccess, let selfStaticCode,
              SecCodeCopySigningInformation(
                  selfStaticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInformation
              ) == errSecSuccess else { return nil }
        return (signingInformation as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    static func forHost(at hostURL: URL, identifier hostIdentifier: String?, teamIdentifier: String?, log: Logger) -> String? {
        let mode: String
        let requirement: String
        if let hostIdentifier, let teamRequirement = Self.requirement(
            hostIdentifier: hostIdentifier, teamIdentifier: teamIdentifier
        ) {
            mode = "teamRequirement"
            requirement = teamRequirement
        } else {
            // Ad-hoc builds have no Team ID; the host's on-disk designated requirement is the only identity left.
            var code: SecStaticCode?
            var designatedRequirement: SecRequirement?
            var requirementString: CFString?
            var step = "SecStaticCodeCreateWithPath"
            var status = SecStaticCodeCreateWithPath(hostURL as CFURL, [], &code)
            if status == errSecSuccess, let code {
                step = "SecStaticCodeCheckValidity"
                status = SecStaticCodeCheckValidity(code, [], nil)
                if status == errSecSuccess {
                    step = "SecCodeCopyDesignatedRequirement"
                    status = SecCodeCopyDesignatedRequirement(code, [], &designatedRequirement)
                }
                if status == errSecSuccess, let designatedRequirement {
                    step = "SecRequirementCopyString"
                    status = SecRequirementCopyString(designatedRequirement, [], &requirementString)
                }
            }
            guard status == errSecSuccess, let requirementString else {
                log.error("Refused connection: \(step, privacy: .public) returned OSStatus \(status, privacy: .public)")
                return nil
            }
            mode = "hostDesignatedRequirement"
            requirement = requirementString as String
        }
        log.info("Caller requirement \(mode, privacy: .public): \(requirement, privacy: .public)")
        return requirement
    }
}
