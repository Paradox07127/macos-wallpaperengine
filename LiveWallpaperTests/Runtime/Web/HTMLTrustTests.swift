import Testing
import Foundation
import LiveWallpaperCore
import WebKit
@testable import LiveWallpaper

@Suite("HTMLTrust verdict")
struct HTMLTrustVerdictTests {

    @Test("file source is local")
    func fileIsLocal() {
        let v = HTMLTrust.evaluate(source: .file(bookmarkData: Data([0x01])), trustedOrigins: [])
        #expect(v == .localContent)
    }

    @Test("folder source is local")
    func folderIsLocal() {
        let v = HTMLTrust.evaluate(
            source: .folder(bookmarkData: Data([0x01]), indexFileName: "index.html"),
            trustedOrigins: []
        )
        #expect(v == .localContent)
    }

    @Test("inline source is local")
    func inlineIsLocal() {
        let v = HTMLTrust.evaluate(source: .inline("<html></html>"), trustedOrigins: [])
        #expect(v == .localContent)
    }

    @Test("URL with no host is local")
    func urlNoHostIsLocal() {
        let v = HTMLTrust.evaluate(source: .url(URL(string: "about:blank")!), trustedOrigins: [])
        #expect(v == .localContent)
    }

    @Test("The HUD shows what an untrusted page runs with, not what its config asks for")
    @MainActor
    func hudShowsEffectiveWebValues() throws {
        let url = try #require(URL(string: "https://shadertoy.com/view/abc"))
        let origin = try #require(TrustedHTMLOrigin(url: url))
        var config = HTMLConfig.default
        config.allowJavaScript = true
        config.muteAudio = false

        let untrusted = HTMLEffectivePolicy(config: config, source: .url(url), trustedOrigins: [])
        #expect(untrusted.limitedBy == origin)
        #expect(!untrusted.allowsJavaScript)
        #expect(untrusted.muted)
        // Control: once the origin is trusted the config's own values apply.
        let trusted = HTMLEffectivePolicy(config: config, source: .url(url), trustedOrigins: [origin])
        #expect(trusted.limitedBy == nil && trusted.allowsJavaScript && !trusted.muted)
    }

    @Test("Untrusted remote URL is flagged")
    func untrustedRemote() throws {
        let expected = try #require(TrustedHTMLOrigin(url: URL(string: "https://shadertoy.com/view/abc")!))
        let v = HTMLTrust.evaluate(
            source: .url(URL(string: "https://shadertoy.com/view/abc")!),
            trustedOrigins: [try #require(TrustedHTMLOrigin(url: URL(string: "https://example.com")!))]
        )
        #expect(v == .untrustedRemote(origin: expected))
    }

    @Test("Trusted remote URL matches by exact origin")
    func trustedRemote() throws {
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "https://shadertoy.com/view/abc")!))
        let v = HTMLTrust.evaluate(
            source: .url(URL(string: "https://shadertoy.com/view/abc")!),
            trustedOrigins: [origin]
        )
        #expect(v == .trustedRemote(origin: origin))
    }

    @Test("Origin comparison is case insensitive for scheme and host")
    func caseInsensitive() throws {
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "https://shadertoy.com")!))
        let v = HTMLTrust.evaluate(
            source: .url(URL(string: "https://Shadertoy.COM/view/abc")!),
            trustedOrigins: [origin]
        )
        #expect(v == .trustedRemote(origin: origin))
    }

    @Test("Subdomain is NOT auto-trusted")
    func subdomainNotInherited() throws {
        let trusted = try #require(TrustedHTMLOrigin(url: URL(string: "https://shadertoy.com")!))
        let expected = try #require(TrustedHTMLOrigin(url: URL(string: "https://api.shadertoy.com/x")!))
        let v = HTMLTrust.evaluate(
            source: .url(URL(string: "https://api.shadertoy.com/x")!),
            trustedOrigins: [trusted]
        )
        #expect(v == .untrustedRemote(origin: expected))
    }

    @Test("Trust does not cross URL scheme")
    func schemeNotInherited() throws {
        let trusted = try #require(TrustedHTMLOrigin(url: URL(string: "https://example.com")!))
        let expected = try #require(TrustedHTMLOrigin(url: URL(string: "http://example.com")!))

        let v = HTMLTrust.evaluate(
            source: .url(URL(string: "http://example.com/wallpaper")!),
            trustedOrigins: [trusted]
        )

        #expect(v == .untrustedRemote(origin: expected))
    }

    @Test("Trust does not cross explicit port")
    func portNotInherited() throws {
        let trusted = try #require(TrustedHTMLOrigin(url: URL(string: "https://example.com")!))
        let expected = try #require(TrustedHTMLOrigin(url: URL(string: "https://example.com:8443")!))

        let v = HTMLTrust.evaluate(
            source: .url(URL(string: "https://example.com:8443/wallpaper")!),
            trustedOrigins: [trusted]
        )

        #expect(v == .untrustedRemote(origin: expected))
    }

    @Test("effectiveAllowJavaScript drops JS for untrusted remote")
    func untrustedDropsJS() throws {
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "https://evil.example")!))
        let v = HTMLTrust.untrustedRemote(origin: origin)
        #expect(v.effectiveAllowJavaScript(requested: true) == false)
        #expect(v.effectiveAllowJavaScript(requested: false) == false)
    }

    @Test("effectiveAllowJavaScript honors request for local + trusted")
    func othersHonorRequest() throws {
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "https://x.com")!))
        for v in [HTMLTrust.localContent, .trustedRemote(origin: origin)] {
            #expect(v.effectiveAllowJavaScript(requested: true) == true)
            #expect(v.effectiveAllowJavaScript(requested: false) == false)
        }
    }

    @Test("effectiveMuteAudio force-mutes untrusted remote regardless of request")
    func untrustedRemoteForcesMute() throws {
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "https://evil.example")!))
        let v = HTMLTrust.untrustedRemote(origin: origin)
        #expect(v.effectiveMuteAudio(requested: false) == true)
        #expect(v.effectiveMuteAudio(requested: true) == true)
        #expect(v.effectiveAudioVolume(requested: 1.0) == 0)
        #expect(v.effectiveAudioVolume(requested: 0.5) == 0)
        #expect(v.effectiveAudioVolume(requested: 0.0) == 0)
    }

    @Test("effectiveMuteAudio passes request through for local + trusted")
    func othersHonorAudioRequest() throws {
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "https://x.com")!))
        for v in [HTMLTrust.localContent, .trustedRemote(origin: origin)] {
            #expect(v.effectiveMuteAudio(requested: false) == false)
            #expect(v.effectiveMuteAudio(requested: true) == true)
            #expect(v.effectiveAudioVolume(requested: 0.7) == 0.7)
            #expect(v.effectiveAudioVolume(requested: 0.0) == 0.0)
        }
    }

    @Test("Origin raw value includes scheme, host, and effective port")
    func originRawValueIncludesTransportBoundary() throws {
        let defaultHTTPS = try #require(TrustedHTMLOrigin(url: URL(string: "https://Example.COM/path")!))
        let explicitHTTPS = try #require(TrustedHTMLOrigin(url: URL(string: "https://example.com:8443/path")!))

        #expect(defaultHTTPS.rawValue == "https://example.com:443")
        #expect(defaultHTTPS.displayName == "https://example.com")
        #expect(explicitHTTPS.rawValue == "https://example.com:8443")
        #expect(explicitHTTPS.displayName == "https://example.com:8443")
    }

    @Test("Private-network eligibility matches what the resolver actually dials")
    func privateNetworkMatchesResolver() {
        // inet_aton reads a leading zero as octal: 010.0.0.1 dials 8.0.0.1, which is public.
        #expect(!TrustedHTMLOrigin.isPrivateNetworkHost("010.0.0.1"))
        #expect(!TrustedHTMLOrigin.isPrivateNetworkHost("0177.16.0.1"))
        #expect(TrustedHTMLOrigin.isPrivateNetworkHost("10.0.0.1"))
        #expect(TrustedHTMLOrigin.isPrivateNetworkHost("172.16.0.1"))
        #expect(TrustedHTMLOrigin.isPrivateNetworkHost("192.168.1.1"))
        #expect(TrustedHTMLOrigin.isPrivateNetworkHost("169.254.1.1"))
        #expect(!TrustedHTMLOrigin.isPrivateNetworkHost("172.32.0.1"))
        #expect(!TrustedHTMLOrigin.isPrivateNetworkHost("8.8.8.8"))
    }

    @Test("IPv6 eligibility follows fc00::/7 and fe80::/10, not a string prefix")
    func ipv6PrivateNetworkUsesNetworkRanges() {
        // "fc::1" starts with the letters fc but its first hextet is 0x00fc,
        // which is outside fc00::/7. Same for "fe8::1" vs fe80::/10.
        #expect(!TrustedHTMLOrigin.isPrivateNetworkHost("fc::1"))
        #expect(!TrustedHTMLOrigin.isPrivateNetworkHost("[fc::1]"))
        #expect(!TrustedHTMLOrigin.isPrivateNetworkHost("fe8::1"))
        #expect(TrustedHTMLOrigin.isPrivateNetworkHost("fc00::1"))
        #expect(TrustedHTMLOrigin.isPrivateNetworkHost("[fd12:3456::1]"))
        #expect(TrustedHTMLOrigin.isPrivateNetworkHost("fe80::1"))
        #expect(!TrustedHTMLOrigin.isPrivateNetworkHost("2001:db8::1"))
    }

    @Test("Loopback eligibility matches what the resolver actually dials")
    func loopbackMatchesResolver() {
        #expect(TrustedHTMLOrigin.isLoopbackHost("127.0.0.1"))
        #expect(TrustedHTMLOrigin.isLoopbackHost("127.1.2.3"))
        #expect(TrustedHTMLOrigin.isLoopbackHost("::1"))
        #expect(TrustedHTMLOrigin.isLoopbackHost("[::1]"))
        #expect(TrustedHTMLOrigin.isLoopbackHost("localhost"))
        // 0177.0.0.1 is 127.0.0.1 to the resolver.
        #expect(TrustedHTMLOrigin.isLoopbackHost("0177.0.0.1"))
        #expect(!TrustedHTMLOrigin.isLoopbackHost("128.0.0.1"))
    }

    @Test("A bracketed IPv6 origin round-trips through its raw value")
    func ipv6OriginRoundTrips() throws {
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "http://[fc00::1]:3000/app")!))
        let restored = try #require(TrustedHTMLOrigin(persistedValue: origin.rawValue))
        #expect(restored == origin)
    }

    @Test("Offscreen thumbnails consume normalized config with ephemeral storage")
    func offscreenThumbnailUsesEffectiveConfigContract() throws {
        let service = try RepositoryRoot.source(
            "LiveWallpaper/Infrastructure/Services/WallpaperThumbnailService.swift"
        )
        let requestContract = try RepositoryRoot.source(
            "LiveWallpaper/Infrastructure/Services/PendingHTMLSnapshot.swift"
        )
        let preview = try RepositoryRoot.source(
            "LiveWallpaper/Views/ScreenDetail/HTMLRenderingDiagnostics.swift"
        )

        #expect(requestContract.contains("struct HTMLSnapshotRequest"))
        #expect(service.contains("func htmlSnapshotImage(\n        request: HTMLSnapshotRequest"))
        #expect(service.contains("configuration.websiteDataStore = .nonPersistent()"))
        #expect(service.contains("allowsContentJavaScript = request.effectiveConfig.allowJavaScript"))
        #expect(!requestContract.contains("request.trust"))
        #expect(!requestContract.contains("let trust: HTMLTrust"))
        #expect(!service.contains("htmlSnapshotImage(\n        for url: URL"))
        #expect(preview.contains("config: HTMLConfig"))
        #expect(preview.contains("HTMLWallpaperCompatibilityPolicy.runtimeConfig("))
    }

    @Test("Offscreen thumbnail completion before waiter returns immediately")
    @MainActor
    func offscreenThumbnailCompletionBeforeWaiterReturnsImmediately() async throws {
        let source = HTMLSource.url(try #require(URL(string: "https://example.com")))
        let request = HTMLSnapshotRequest(
            source: source,
            loadURL: try #require(URL(string: "https://example.com")),
            cacheKey: "completion-before-waiter",
            effectiveConfig: .default,
            localReadAccessRoot: nil
        )
        let pending = PendingHTMLSnapshot(webView: WKWebView(), request: request)

        pending.complete(reason: .success)

        #expect(await pending.waitForLoadOutcome())
    }

    @Test("Cancelling pending capture releases both async wait points")
    @MainActor
    func offscreenThumbnailCancellationReleasesWaiters() async throws {
        let source = HTMLSource.url(try #require(URL(string: "https://example.com")))
        let request = HTMLSnapshotRequest(
            source: source,
            loadURL: try #require(URL(string: "https://example.com")),
            cacheKey: "cancel-before-load",
            effectiveConfig: .default,
            localReadAccessRoot: nil
        )
        let pending = PendingHTMLSnapshot(webView: WKWebView(), request: request)

        pending.cancel()

        #expect(await pending.waitForLoadOutcome() == false)
        #expect(
            await pending.takeSnapshot(with: WKSnapshotConfiguration()) == nil
        )
    }

    @Test("Untrusted thumbnail request disables JavaScript and uses ephemeral storage")
    @MainActor
    func untrustedThumbnailUsesEffectiveWebKitConfiguration() throws {
        let source = HTMLSource.url(
            try #require(URL(string: "https://untrusted.example/wallpaper"))
        )
        var requested = HTMLConfig.default
        requested.allowJavaScript = true
        requested.useEphemeralStorage = false
        let compatibility = HTMLWallpaperCompatibilityPolicy.runtimeConfig(
            source: source,
            config: requested,
            trustedOrigins: []
        )
        let request = HTMLSnapshotRequest(
            source: source,
            loadURL: try #require(URL(string: "https://untrusted.example/wallpaper")),
            cacheKey: "test",
            effectiveConfig: compatibility.config,
            localReadAccessRoot: nil
        )

        let configuration = WallpaperThumbnailService.htmlWebViewConfiguration(for: request)

        #expect(compatibility.trust.effectiveAllowJavaScript(requested: true) == false)
        #expect(configuration.defaultWebpagePreferences.allowsContentJavaScript == false)
        #expect(configuration.websiteDataStore.isPersistent == false)
    }
}

@Suite("HTML snapshot producer ownership")
struct HTMLSnapshotProducerOwnershipTests {
    @Test("Same cache key shares one producer until its last lease is released")
    func sameKeyDeduplicatesWithReferenceCountedCancellation() throws {
        var state = HTMLSnapshotLeaseState()
        let first = state.acquire(cacheKey: "same-key")
        let second = state.acquire(cacheKey: "same-key")
        let firstLease = first.lease
        let secondLease = second.lease

        guard case .start = first else {
            Issue.record("First lease must start the producer")
            return
        }
        guard case .join = second else {
            Issue.record("Second lease must join the producer")
            return
        }
        #expect(firstLease.producerID == secondLease.producerID)
        #expect(state.waiterCount(for: "same-key") == 2)

        #expect(state.release(firstLease) == .none)
        #expect(state.waiterCount(for: "same-key") == 1)
        #expect(
            state.release(secondLease)
                == .cancelProducer(firstLease.producerID)
        )
        #expect(state.producerID(for: "same-key") == nil)
    }

    @Test func invalidationReleasesAllWaitersAndPermitsFreshProducer() {
        var state = HTMLSnapshotLeaseState()
        let first = state.acquire(cacheKey: "changed").lease
        let second = state.acquire(cacheKey: "changed").lease
        let cancelled = state.invalidate(cacheKey: "changed")
        #expect(cancelled?.producerID == first.producerID)
        #expect(cancelled?.leaseIDs == [first.leaseID, second.leaseID])
        let replacement = state.acquire(cacheKey: "changed").lease
        #expect(replacement.producerID != first.producerID)
        #expect(state.complete(cacheKey: "changed", producerID: first.producerID).isEmpty)
        #expect(state.waiterCount(for: "changed") == 1)
    }

    @Test("Late completion cannot retire replacement producer for same key")
    func staleCompletionPreservesReplacement() throws {
        var state = HTMLSnapshotLeaseState()
        let staleLease = state.acquire(cacheKey: "reused-key").lease
        #expect(
            state.release(staleLease)
                == .cancelProducer(staleLease.producerID)
        )

        let replacementLease = state.acquire(cacheKey: "reused-key").lease
        #expect(replacementLease.producerID != staleLease.producerID)

        let staleWaiters = state.complete(
            cacheKey: "reused-key",
            producerID: staleLease.producerID
        )
        #expect(staleWaiters.isEmpty)
        #expect(
            state.producerID(for: "reused-key")
                == replacementLease.producerID
        )

        let replacementWaiters = state.complete(
            cacheKey: "reused-key",
            producerID: replacementLease.producerID
        )
        #expect(replacementWaiters == Set([replacementLease.leaseID]))
        #expect(state.producerID(for: "reused-key") == nil)
    }

    @Test("Producer completion resolves every current waiter exactly once")
    func completionReturnsAllCurrentWaiters() {
        var state = HTMLSnapshotLeaseState()
        let first = state.acquire(cacheKey: "complete-key").lease
        let second = state.acquire(cacheKey: "complete-key").lease

        let waiters = state.complete(
            cacheKey: "complete-key",
            producerID: first.producerID
        )

        #expect(waiters == Set([first.leaseID, second.leaseID]))
        #expect(
            state.release(first)
                == .none
        )
    }
}

@MainActor
private final class InMemoryTrustedHostPersistence: TrustedHostPersisting {
    var stored: [String] = []
    func load() -> [String] { stored }
    func save(_ hosts: [String]) { stored = hosts }
}

@Suite("TrustedHostStore")
@MainActor
struct TrustedHostStoreTests {

    private func makeStore(seed: [String] = []) -> (TrustedHostStore, InMemoryTrustedHostPersistence) {
        let p = InMemoryTrustedHostPersistence()
        p.stored = seed
        return (TrustedHostStore(persistence: p), p)
    }

    @Test("Loads + normalizes seed into secure origins")
    func loadNormalizes() {
        let (store, _) = makeStore(seed: ["B.com", "https://a.com:443", "A.COM", "  https://c.com:8443  ", "http://plain.example:80"])
        #expect(store.origins.map(\.rawValue) == [
            "https://a.com:443",
            "https://b.com:443",
            "https://c.com:8443",
        ])
    }

    @Test("Loading legacy hosts persists canonical origin migration")
    func loadMigratesLegacyHostsToPersistedOrigins() {
        let (store, persistence) = makeStore(seed: ["Example.com", "https://already.com:443", "http://plain.example:80"])

        #expect(store.origins.map(\.rawValue) == [
            "https://already.com:443",
            "https://example.com:443",
        ])
        #expect(persistence.stored == [
            "https://already.com:443",
            "https://example.com:443",
        ])
    }

    @Test("trust adds new secure origin and persists")
    func trustAdds() throws {
        let (store, persistence) = makeStore()
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "https://Example.com/path")!))

        #expect(store.trust(origin) == true)
        #expect(store.origins.map(\.rawValue) == ["https://example.com:443"])
        #expect(persistence.stored == ["https://example.com:443"])
    }

    @Test("trust rejects insecure HTTP origins")
    func trustRejectsHTTP() throws {
        let (store, persistence) = makeStore()
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "http://example.com")!))

        #expect(store.trust(origin) == false)
        #expect(store.origins.isEmpty)
        #expect(persistence.stored.isEmpty)
    }

    @Test("trust ignores duplicate origin")
    func trustIgnoresDuplicate() throws {
        let (store, _) = makeStore(seed: ["https://x.com:443"])
        let canonical = try #require(TrustedHTMLOrigin(url: URL(string: "https://x.com")!))
        let equivalent = try #require(TrustedHTMLOrigin(url: URL(string: "https://X.COM:443/path")!))

        #expect(store.trust(canonical) == false)
        #expect(store.trust(equivalent) == false)
        #expect(store.origins.map(\.rawValue) == ["https://x.com:443"])
    }

    @Test("revoke removes origin and persists")
    func revokeRemoves() throws {
        let (store, persistence) = makeStore(seed: ["https://a.com:443", "https://b.com:8443"])
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "https://A.COM")!))

        #expect(store.revoke(origin) == true)
        #expect(store.origins.map(\.rawValue) == ["https://b.com:8443"])
        #expect(persistence.stored == ["https://b.com:8443"])
    }

    @Test("revoke unknown origin is a no-op")
    func revokeUnknown() throws {
        let (store, _) = makeStore(seed: ["https://a.com:443"])
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "https://missing.com")!))

        #expect(store.revoke(origin) == false)
        #expect(store.origins.map(\.rawValue) == ["https://a.com:443"])
    }

}

@Suite("Loopback origins are potentially trustworthy")
struct LoopbackTrustTests {
    private func trust(_ urlString: String) throws -> HTMLTrust {
        let url = try #require(URL(string: urlString))
        return HTMLTrust.evaluate(source: .url(url), trustedOrigins: [])
    }

    private func isTrusted(_ urlString: String) throws -> Bool {
        if case .trustedRemote = try trust(urlString) { return true }
        return false
    }

    @Test("Plain http loopback spellings are trusted with an empty allowlist", arguments: [
        "http://localhost:3000",
        "http://localhost./",
        "http://127.0.0.1:8080",
        "http://127.1.2.3:5173",
        "http://[::1]:3000",
        "http://api.localhost:9000",
    ])
    func loopbackSpellingsAreTrusted(_ urlString: String) throws {
        #expect(try isTrusted(urlString), "\(urlString) should be trusted")
    }

    @Test("Hostnames that only look like loopback stay untrusted", arguments: [
        "http://127.0.0.1.evil.com",
        "http://localhost.evil.com",
        "http://notlocalhost",
        "http://127.0.0.256",
        "http://1270.0.1",
        "http://example.com",
    ])
    func lookalikeHostsAreNotTrusted(_ urlString: String) throws {
        #expect(try !isTrusted(urlString), "\(urlString) must not be treated as loopback")
    }

    @Test("A loopback dev server gets JavaScript")
    func loopbackKeepsJavaScript() throws {
        let verdict = try trust("http://localhost:5173")
        #expect(verdict.effectiveAllowJavaScript(requested: true))
        #expect(!verdict.effectiveMuteAudio(requested: false))
    }

    @Test("A public http origin still loses JavaScript")
    func publicHTTPStillLosesJavaScript() throws {
        let verdict = try trust("http://example.com")
        #expect(!verdict.effectiveAllowJavaScript(requested: true))
    }

    /// Loopback trust is structural: persisting it would make "revoke" appear to
    /// work and then silently have no effect.
    @Test("Loopback is never persisted into the allowlist")
    @MainActor
    func loopbackIsNotPersisted() throws {
        let origin = try #require(TrustedHTMLOrigin(url: URL(string: "http://localhost:3000")!))
        #expect(origin.isLoopback)
        #expect(!origin.isSecure, "loopback over http is still cleartext")
        // The actual gate: `trust` and `normalizeOrigins` both filter on this.
        #expect(!origin.canBeTrusted, "loopback must stay ineligible for an allowlist entry")

        let persistence = InMemoryTrustedHostPersistence()
        let store = TrustedHostStore(persistence: persistence)
        #expect(store.trust(origin) == false)
        #expect(store.origins.isEmpty)
        #expect(persistence.stored.isEmpty)

        // A loopback entry already on disk (hand-edited, or written by a build
        // that did admit it) must be dropped on load, not carried forward.
        let seeded = InMemoryTrustedHostPersistence()
        seeded.stored = [origin.rawValue]
        let reloaded = TrustedHostStore(persistence: seeded)
        #expect(reloaded.origins.isEmpty)
        #expect(seeded.stored.isEmpty)
    }
}

@Suite("Private-network origins are trust-eligible")
@MainActor
struct PrivateNetworkTrustTests {
    private func origin(_ urlString: String) throws -> TrustedHTMLOrigin {
        let url = try #require(URL(string: urlString))
        return try #require(TrustedHTMLOrigin(url: url))
    }

    @Test("RFC 1918 and link-local literals are eligible", arguments: [
        "http://192.168.1.199:3456",
        "http://10.0.0.5:8080",
        "http://172.16.0.1:3000",
        "http://172.31.255.254:3000",
        "http://169.254.53.38:8000",
    ])
    func privateLiteralsAreEligible(_ urlString: String) throws {
        let o = try origin(urlString)
        #expect(o.isPrivateNetwork)
        #expect(o.canBeTrusted)
        #expect(!o.isLoopback, "LAN is not loopback — it must not be auto-trusted")
    }

    @Test("Public and near-miss literals are not eligible", arguments: [
        "http://172.15.0.1:3000",
        "http://172.32.0.1:3000",
        "http://193.168.1.1:3000",
        "http://11.0.0.1:3000",
        "http://example.com",
        "http://192.168.1.199.evil.com",
    ])
    func publicLiteralsAreNotEligible(_ urlString: String) throws {
        let o = try origin(urlString)
        #expect(!o.isPrivateNetwork, "\(urlString) must not count as private")
        #expect(!o.canBeTrusted)
    }

    @Test("A LAN origin runs no JavaScript until it is trusted")
    func lanNeedsExplicitTrust() throws {
        let url = try #require(URL(string: "http://192.168.1.199:3456/"))
        let o = try origin("http://192.168.1.199:3456")

        let before = HTMLTrust.evaluate(source: .url(url), trustedOrigins: [])
        #expect(before == .untrustedRemote(origin: o))
        #expect(!before.effectiveAllowJavaScript(requested: true))

        let after = HTMLTrust.evaluate(source: .url(url), trustedOrigins: [o])
        #expect(after == .trustedRemote(origin: o))
        #expect(after.effectiveAllowJavaScript(requested: true))
    }

    /// Dropping non-HTTPS origins in `normalizeOrigins` would make "Trust" a no-op
    /// after the next launch.
    @Test("A trusted LAN origin survives normalization on reload")
    func lanGrantSurvivesReload() {
        let normalized = TrustedHostStore.normalizeOrigins([
            "http://192.168.1.199:3456",
            "https://example.com:443",
            "http://example.com:80",
        ])
        #expect(normalized.map(\.rawValue) == ["http://192.168.1.199:3456", "https://example.com:443"])
    }
}

@MainActor
@Suite("Thumbnail service admission", .serialized)
struct ThumbnailServiceAdmissionTests {
    @Test(arguments: [false, true])
    func cancelledPreviewLeavesOccupiedGate(isHTML: Bool) async throws {
        let gate = PreviewWorkGate(limit: 1)
        let service = WallpaperThumbnailService(videoGate: gate, htmlGate: gate)
        let holder = Task {
            await gate.run { try? await Task.sleep(for: .seconds(30)) }
        }
        defer { holder.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await gate.activeCount == 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(await gate.activeCount == 1)
        let url = URL(fileURLWithPath: "/tmp/preview-must-not-load-\(UUID().uuidString)")
        let request = HTMLSnapshotRequest(
            source: .file(bookmarkData: Data()),
            loadURL: url,
            cacheKey: "queued",
            effectiveConfig: .default,
            localReadAccessRoot: url.deletingLastPathComponent()
        )
        let pending = Task {
            if isHTML {
                return await service.htmlSnapshotImage(request: request)
            }
            return await service.videoPosterImage(for: url, cacheKey: "queued")
        }
        defer { pending.cancel() }
        while await gate.queuedCount == 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(await gate.queuedCount == 1)
        pending.cancel()
        #expect(await pending.value == nil)
        while await gate.queuedCount != 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(await gate.queuedCount == 0)
        #expect(await gate.activeCount == 1)
        #expect(service.cachedThumbnail(forKey: "queued") == nil)
        holder.cancel()
        await holder.value
        #expect(await gate.activeCount == 0)
    }

    @Test("A snapshot that never calls back gives up at the load timeout", .timeLimit(.minutes(1)))
    func stalledSnapshotTimesOut() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapshot-stall-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appendingPathComponent("index.html")
        try Data("<!doctype html><title>stall</title>".utf8).write(to: page)
        let recorder = SnapshotCallRecorder()
        let service = WallpaperThumbnailService(
            videoGate: PreviewWorkGate(limit: 1),
            htmlGate: PreviewWorkGate(limit: 1),
            takeHTMLSnapshot: { _, _ in
                recorder.calls += 1
                try? await Task.sleep(for: .seconds(3600))
                return nil
            }
        )
        var config = HTMLConfig.default
        config.originKind = .userLocal
        let request = HTMLSnapshotRequest(
            source: .folder(bookmarkData: Data(), indexFileName: "index.html"),
            loadURL: page,
            cacheKey: "stalled-snapshot",
            effectiveConfig: config,
            localReadAccessRoot: folder
        )

        let image = await service.htmlSnapshotImage(request: request, timeout: 5)

        #expect(image == nil)
        #expect(recorder.calls == 1, "the load timed out before the snapshot step was reached")
    }

    private static func folderSnapshotRequest(originKind: HTMLOriginKind) -> HTMLSnapshotRequest {
        var config = HTMLConfig.default
        config.originKind = originKind
        let folder = URL(fileURLWithPath: "/tmp/snapshot-isolation-\(UUID().uuidString)", isDirectory: true)
        return HTMLSnapshotRequest(
            source: .folder(bookmarkData: Data(), indexFileName: "web/index.html"),
            loadURL: folder.appendingPathComponent("web/index.html"),
            cacheKey: "isolation",
            effectiveConfig: config,
            localReadAccessRoot: folder
        )
    }

    @Test("A network-isolated page snapshots through the isolating scheme handler")
    @MainActor
    func isolatedPageSnapshotsThroughIsolatedScheme() throws {
        let request = Self.folderSnapshotRequest(originKind: .workshopImport)
        try #require(request.effectiveConfig.requiresNetworkIsolation)

        let configuration = WallpaperThumbnailService.htmlWebViewConfiguration(for: request)

        let handler = configuration.urlSchemeHandler(forURLScheme: FolderURLSchemeHandler.scheme) as? FolderURLSchemeHandler
        #expect(handler?.networkIsolationEnabled == true, "the Workshop page would be served without the isolation CSP")
        #expect(handler?.folderURL == request.localReadAccessRoot)
        let blocker = configuration.userContentController.userScripts.first {
            $0.source == HTMLWallpaperRuntimeScript.peerConnectionBlocker()
        }
        #expect(blocker?.isForMainFrameOnly == false, "WebRTC would stay reachable from the snapshot's frames")
        let loadURL = try #require(
            WallpaperThumbnailService.isolatedHTMLSnapshotURL(for: request, configuration: configuration),
            "the Workshop page would be loaded over file://"
        )
        #expect(loadURL.scheme == FolderURLSchemeHandler.scheme)
        #expect(loadURL.path == "/web/index.html")
        let nonce = try #require(handler?.currentSessionNonce)
        #expect(loadURL.query == "n=\(nonce)")
    }

    @Test("A page without network isolation keeps the direct file load")
    @MainActor
    func unisolatedPageKeepsFileLoad() throws {
        let request = Self.folderSnapshotRequest(originKind: .userLocal)
        try #require(!request.effectiveConfig.requiresNetworkIsolation)

        let configuration = WallpaperThumbnailService.htmlWebViewConfiguration(for: request)

        #expect(configuration.urlSchemeHandler(forURLScheme: FolderURLSchemeHandler.scheme) == nil)
        #expect(!configuration.userContentController.userScripts.contains {
            $0.source == HTMLWallpaperRuntimeScript.peerConnectionBlocker()
        })
        #expect(WallpaperThumbnailService.isolatedHTMLSnapshotURL(for: request, configuration: configuration) == nil)
    }

    @Test("A preview grants read access to the selected file alone, or to the selected folder")
    func previewReadRootFollowsTheSource() {
        let page = URL(fileURLWithPath: "/a/b/page.html")
        let folder = URL(fileURLWithPath: "/a/b", isDirectory: true)

        #expect(HTMLSnapshotRequest.localReadAccessRoot(for: .file(bookmarkData: Data()), resolvedURL: page) == page)
        #expect(
            HTMLSnapshotRequest.localReadAccessRoot(
                for: .folder(bookmarkData: Data(), indexFileName: "index.html"), resolvedURL: folder
            ) == folder
        )
    }

    @Test("An isolated single-file snapshot serves that file alone")
    @MainActor
    func isolatedSingleFileServesOnlyTheFile() {
        var config = HTMLConfig.default
        config.originKind = .workshopImport
        let page = URL(fileURLWithPath: "/tmp/snapshot-single-\(UUID().uuidString)/page.html")
        let request = HTMLSnapshotRequest(
            source: .file(bookmarkData: Data()), loadURL: page, cacheKey: "single",
            effectiveConfig: config, localReadAccessRoot: nil
        )

        let configuration = WallpaperThumbnailService.htmlWebViewConfiguration(for: request)

        let handler = configuration.urlSchemeHandler(forURLScheme: FolderURLSchemeHandler.scheme) as? FolderURLSchemeHandler
        #expect(handler?.folderURL == page, "siblings of the selected file are readable through the snapshot's scheme")
    }

    @Test("An isolated single-file wallpaper still produces a thumbnail", .timeLimit(.minutes(1)))
    func isolatedSingleFileSnapshotLoads() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapshot-single-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appendingPathComponent("page.html")
        try Data("<!doctype html><title>single</title>".utf8).write(to: page)
        let service = WallpaperThumbnailService(
            videoGate: PreviewWorkGate(limit: 1),
            htmlGate: PreviewWorkGate(limit: 1),
            takeHTMLSnapshot: { _, _ in NSImage(size: NSSize(width: 1, height: 1)) }
        )
        var config = HTMLConfig.default
        config.originKind = .workshopImport
        let source = HTMLSource.file(bookmarkData: Data())
        let request = HTMLSnapshotRequest(
            source: source, loadURL: page, cacheKey: "single-file-snapshot", effectiveConfig: config,
            localReadAccessRoot: HTMLSnapshotRequest.localReadAccessRoot(for: source, resolvedURL: page)
        )

        let image = await service.htmlSnapshotImage(request: request, timeout: 10)

        #expect(image != nil, "the isolated single-file page did not finish loading")
    }
}

@MainActor
private final class SnapshotCallRecorder {
    var calls = 0
}

@Suite("HTML wallpaper permission boundaries")
@MainActor
struct HTMLWallpaperPermissionTests {
    @Test("Live wallpaper delegates deny camera, microphone, and combined capture")
    func liveWallpaperDeniesMediaCapture() async throws {
        let frame = try await permissionFrame()
        let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        defer { view.cleanup() }
        let delegate = try #require(view.webView.uiDelegate)
        expectMediaDenied(by: delegate, webView: view.webView, frame: frame)
    }

    @Test("Thumbnail owner installs denial delegate and clears both delegates on cancellation")
    func thumbnailDeniesMediaCaptureAndClearsDelegates() async throws {
        let frame = try await permissionFrame()
        let pending = makePendingSnapshot()
        let webView = pending.webView
        #expect(webView.navigationDelegate === pending)
        #expect(webView.uiDelegate === pending)
        let delegate = try #require(webView.uiDelegate)
        expectMediaDenied(by: delegate, webView: webView, frame: frame)
        pending.cancel()
        #expect(webView.navigationDelegate == nil)
        #expect(webView.uiDelegate == nil)
        #expect(await pending.waitForLoadOutcome() == false)
    }

    @Test("Both wallpaper delegates deny website geolocation on supported macOS")
    func websiteGeolocationDenied() async throws {
        if #available(macOS 27.0, *) {
            let frame = try await permissionFrame()
            let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
            let pending = makePendingSnapshot()
            defer { view.cleanup(); pending.cancel() }
            #expect(view.webView.uiDelegate === view)
            #expect(pending.webView.uiDelegate === pending)
            var decisions: [WKPermissionDecision] = []
            view.webView(view.webView, requestGeolocationPermissionFor: frame.securityOrigin,
                         initiatedByFrame: frame, decisionHandler: { decisions.append($0) })
            pending.webView(pending.webView, requestGeolocationPermissionFor: frame.securityOrigin,
                            initiatedByFrame: frame, decisionHandler: { decisions.append($0) })
            #expect(decisions == [.deny, .deny])
        }
    }

    private func expectMediaDenied(by delegate: any WKUIDelegate, webView: WKWebView, frame: WKFrameInfo) {
        for type in [WKMediaCaptureType.camera, .microphone, .cameraAndMicrophone] {
            var decisions: [WKPermissionDecision] = []
            delegate.webView?(
                webView,
                requestMediaCapturePermissionFor: frame.securityOrigin,
                initiatedByFrame: frame,
                type: type,
                decisionHandler: { decisions.append($0) }
            )
            #expect(decisions == [.deny])
        }
    }

    private func makePendingSnapshot() -> PendingHTMLSnapshot {
        let url = URL(string: "about:blank")!
        return PendingHTMLSnapshot(webView: WKWebView(), request: HTMLSnapshotRequest(
            source: .url(url), loadURL: url, cacheKey: "permissions",
            effectiveConfig: .default, localReadAccessRoot: nil
        ))
    }

    /// Obtain a real WebKit frame without requesting hardware, location, or network access.
    private func permissionFrame() async throws -> WKFrameInfo {
        let webView = WKWebView()
        let probe = PermissionFrameProbe()
        webView.navigationDelegate = probe
        defer { webView.stopLoading(); webView.navigationDelegate = nil }
        webView.loadHTMLString("<html><body>permission fixture</body></html>", baseURL: nil)
        let deadline = ContinuousClock.now + .seconds(5)
        while probe.frame == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(probe.frame)
    }
}

@MainActor
private final class PermissionFrameProbe: NSObject, WKNavigationDelegate {
    var frame: WKFrameInfo?

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        frame = navigationAction.sourceFrame
        decisionHandler(.cancel)
    }
}
