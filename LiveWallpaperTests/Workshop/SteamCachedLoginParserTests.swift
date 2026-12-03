import Foundation
import Testing
@testable import LiveWallpaper

@Suite("Steam cached-login parser")
struct SteamCachedLoginParserTests {
    /// Verbatim `steamcmd +@NoPromptForPassword 1 +login <acct> +quit` output
    /// with no cached session.
    private static let noCachedSessionOutput = """
    Steam Console Client (c) Valve Corporation - version 1785186678
    -- type 'quit' to exit --
    Loading Steam API...OK
    "@NoPromptForPassword" = "1"
    Cached credentials not found.
    FAILED (No cached credentials and @NoPromptForPassword is set)
    Unloading Steam API...OK
    """

    @Test("Never having signed in is distinguished from an expired session")
    func distinguishesNeverSignedInFromExpired() {
        #expect(SteamCachedLoginParser.parse(stdout: Self.noCachedSessionOutput).outcome == .noCachedSession)

        // Same refusal line, but Steam did have credentials to invalidate.
        let expired = """
        Loading Steam API...OK
        "@NoPromptForPassword" = "1"
        \(SteamCachedLoginParser.noPromptFailureLine)
        Unloading Steam API...OK
        """
        #expect(SteamCachedLoginParser.parse(stdout: expired).outcome == .sessionExpired)
    }

    @Test("Unfamiliar output is reported as unrecognized, not assumed good")
    func unfamiliarOutputIsNotAssumedGood() {
        #expect(SteamCachedLoginParser.parse(stdout: "").outcome == .unrecognized)
        #expect(SteamCachedLoginParser.parse(stdout: "Steam is down for maintenance").outcome == .unrecognized)
        // "cached credentials" alone is not enough — the OK line must be there.
        #expect(SteamCachedLoginParser.parse(stdout: "Logging in using cached credentials.").outcome == .unrecognized)
    }

    @Test("The diagnostic tail is bounded so exports cannot balloon")
    func diagnosticTailIsBounded() {
        let noisy = String(repeating: "x", count: 5000)
        #expect(SteamCachedLoginParser.parse(stdout: noisy).diagnosticTail.count == 500)
    }
}
