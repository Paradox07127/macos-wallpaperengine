import Foundation
import Security
import Testing

@Suite("Entitlement audit — per-SKU App Sandbox invariants")
struct EntitlementAuditTests {
    private static let weakeningKeys: Set<String> = [
        "com.apple.security.cs.allow-dyld-environment-variables",
        "com.apple.security.cs.disable-library-validation",
        // Kept after the grant itself was dropped, so re-granting fails the signed audit
        // and not just the source allowlist.
        "com.apple.security.network.server",
        // `temporary-exception.files.absolute-path.read-only` is deliberately absent here:
        // Xcode injects it into every sandboxed test host, so a runtime check can only fail.
        "com.apple.security.temporary-exception.files.absolute-path.read-write",
        "com.apple.security.temporary-exception.files.home-relative-path.read-write",
    ]

    @Test("Signed host exposes no forbidden grants")
    func signedHostWithholdsWeakeningGrants() {
        let task = SecTaskCreateFromSelf(nil)
        for key in Self.weakeningKeys.sorted() {
            let granted = task.flatMap { SecTaskCopyValueForEntitlement($0, key as CFString, nil) }
            #expect(granted == nil, Comment(rawValue: "Signed host unexpectedly grants \(key)"))
        }
    }
}
