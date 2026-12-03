import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing
import WebKit

@MainActor
@Suite("Workshop network isolation actually blocks egress")
struct NetworkIsolationEnforcementTests {
    /// `.invalid` is reserved by RFC 2606 and never resolves, so an unblocked fetch fails
    /// at DNS — not a CSP violation, which keeps the control group unambiguous.
    private static let probePage = """
    <!doctype html><meta charset="utf-8"><body><script>
    try { localStorage.getItem('lw-probe-ran'); } catch (e) {}
    fetch('https://example.invalid/probe').catch(function () {});
    </script></body>
    """

    private func makeProbeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lw-isolation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(Self.probePage.utf8).write(to: folder.appendingPathComponent("index.html"))
        return folder
    }

    private func observations(
        networkIsolated: Bool,
        cspEnforced: Bool
    ) async throws -> [CSPViolationCollector.Observation] {
        let folder = try makeProbeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let collector = CSPViolationCollector()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(
            WKUserScript(
                source: CSPViolationCollector.instrumentationSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        config.userContentController.add(collector, name: CSPViolationCollector.messageHandlerName)

        let handler = FolderURLSchemeHandler()
        handler.networkIsolationEnabled = networkIsolated
        handler.cspEnforcementEnabled = cspEnforced
        config.setURLSchemeHandler(handler, forURLScheme: FolderURLSchemeHandler.scheme)

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        handler.folderURL = folder
        let nonce = try #require(handler.currentSessionNonce)
        let entry = try #require(
            URL(string: "\(FolderURLSchemeHandler.scheme)://\(FolderURLSchemeHandler.host)/index.html?n=\(nonce)")
        )
        webView.load(URLRequest(url: entry))

        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            let seen = collector.observations
            if seen.contains(where: { $0.kind == .storageAccess }),
               networkIsolated == false || seen.contains(where: { $0.kind == .cspViolation }) {
                break
            }
        }
        return collector.observations
    }

    @Test("An isolated page's remote fetch is blocked by the browser")
    func isolatedRemoteFetchRaisesACSPViolation() async throws {
        let seen = try await observations(networkIsolated: true, cspEnforced: false)

        #expect(
            seen.contains { $0.kind == .storageAccess },
            "probe script never ran, so the absence of a fetch proves nothing: \(seen.map(\.message))"
        )
        let violations = seen.filter { $0.kind == .cspViolation }
        #expect(
            violations.contains { ($0.directive ?? "").contains("connect-src") },
            "no connect-src violation; WebKit is not enforcing the header on this scheme: \(seen.map(\.message))"
        )
        #expect(
            violations.contains { ($0.blockedURI ?? "").contains("example.invalid") },
            "violation did not name the remote target: \(violations.map { $0.blockedURI ?? "<nil>" })"
        )
    }

    /// Control group: with no policy served the identical page must produce no violation —
    /// that is what makes the test above measure the policy, not an unreachable host.
    @Test("The same page with no policy raises no violation")
    func unpolicedRemoteFetchRaisesNoViolation() async throws {
        let seen = try await observations(networkIsolated: false, cspEnforced: false)

        #expect(
            seen.contains { $0.kind == .storageAccess },
            "probe script never ran, so the control proves nothing: \(seen.map(\.message))"
        )
        #expect(
            !seen.contains { $0.kind == .cspViolation },
            "a page served no policy still reported a CSP violation: \(seen.map(\.message))"
        )
    }

    // MARK: - WebRTC

    /// Reported through a rejected promise because that is the one channel the collector
    /// passes through verbatim.
    private func peerConnectionAvailability(
        withBlocker: Bool,
        blockerMainFrameOnly: Bool = false,
        probeChildFrame: Bool = false
    ) async throws -> [String] {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lw-rtc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A src-less iframe gets its initial about:blank realm without a load, so frame-src never sees it.
        let probe = probeChildFrame
            ? """
            var f = document.createElement('iframe');
            document.body.appendChild(f);
            var t; try { t = typeof f.contentWindow.RTCPeerConnection; } catch (e) { t = 'threw'; }
            Promise.reject(new Error('RTC type=' + t));
            """
            : "Promise.reject(new Error('RTC type=' + (typeof RTCPeerConnection)));"
        let page = """
        <!doctype html><meta charset="utf-8"><body><script>
        \(probe)
        </script></body>
        """
        try Data(page.utf8).write(to: folder.appendingPathComponent("index.html"))

        let collector = CSPViolationCollector()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(
            WKUserScript(
                source: CSPViolationCollector.instrumentationSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        if withBlocker {
            config.userContentController.addUserScript(
                WKUserScript(
                    source: HTMLWallpaperRuntimeScript.peerConnectionBlocker(),
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: blockerMainFrameOnly
                )
            )
        }
        config.userContentController.add(collector, name: CSPViolationCollector.messageHandlerName)

        let handler = FolderURLSchemeHandler()
        handler.networkIsolationEnabled = true
        config.setURLSchemeHandler(handler, forURLScheme: FolderURLSchemeHandler.scheme)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        handler.folderURL = folder
        let nonce = try #require(handler.currentSessionNonce)
        let entry = try #require(
            URL(string: "\(FolderURLSchemeHandler.scheme)://\(FolderURLSchemeHandler.host)/index.html?n=\(nonce)")
        )
        webView.load(URLRequest(url: entry))

        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            if collector.observations.contains(where: { $0.message.hasPrefix("RTC type=") }) {
                break
            }
        }
        return collector.observations.map(\.message)
    }

    @Test("An isolated page has no peer-connection constructor")
    func isolationRemovesPeerConnection() async throws {
        let seen = try await peerConnectionAvailability(withBlocker: true)
        #expect(seen.contains("RTC type=undefined"), "\(seen)")
    }

    @Test("A src-less child iframe of an isolated page has no peer-connection constructor")
    func isolationRemovesPeerConnectionInChildFrame() async throws {
        let seen = try await peerConnectionAvailability(withBlocker: true, probeChildFrame: true)
        #expect(seen.contains("RTC type=undefined"), "\(seen)")
    }

    /// Control group: proves the child-frame probe can see a surviving constructor at all.
    @Test("A main-frame-only blocker leaves the child realm's constructor in place")
    func mainFrameOnlyBlockerMissesChildFrame() async throws {
        let seen = try await peerConnectionAvailability(withBlocker: true, blockerMainFrameOnly: true, probeChildFrame: true)
        #expect(seen.contains("RTC type=function"), "\(seen)")
    }

    @Test("The CSP alone leaves the constructor in place")
    func cspAloneDoesNotRemovePeerConnection() async throws {
        let seen = try await peerConnectionAvailability(withBlocker: false)
        #expect(seen.contains("RTC type=function"), "\(seen)")
    }

    @Test("The live view injects the blocker into every frame, gated on isolation")
    func liveViewWiresTheBlockerToIsolation() throws {
        let source = try RepositoryRoot.source("LiveWallpaper/Playback/Web/HTMLWallpaperView.swift")
        let gateIndex = try #require(
            source.range(of: "HTMLWallpaperRuntimeScript.peerConnectionBlocker()"),
            "the live view no longer installs the blocker at all"
        )
        let preamble = source[source.startIndex ..< gateIndex.lowerBound].suffix(200)
        #expect(
            preamble.contains("requiresNetworkIsolation"),
            "the blocker is no longer gated on Workshop provenance"
        )
        let installation = source[gateIndex.upperBound...].prefix(120)
        #expect(
            installation.contains("forMainFrameOnly: false"),
            "the blocker is main-frame only, so a src-less child iframe keeps RTCPeerConnection"
        )
    }

    // MARK: - Loads WebKit starts without consulting the CSP

    /// The host sandbox forbids a loopback listener, so a main-frame load stands in: the rule list
    /// rejects it with its own error before DNS, which a failed lookup cannot imitate.
    private func mainFrameLoadError(_ url: URL, ruleList: WKContentRuleList?) async throws -> NSError? {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        if let ruleList {
            config.userContentController.add(ruleList)
        }
        let recorder = MainFrameOutcomeRecorder()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 64, height: 64), configuration: config)
        webView.navigationDelegate = recorder
        webView.load(URLRequest(url: url))
        for await outcome in recorder.outcomes {
            return outcome
        }
        throw CancellationError()
    }

    @Test("The isolation rule list blocks http and https loads before they connect", .timeLimit(.minutes(1)))
    func isolationRulesBlockRemoteLoads() async throws {
        let rules = try #require(
            await HTMLWallpaperView.preparedNetworkIsolationRuleList(),
            "the isolation rule list did not compile"
        )
        for raw in ["http://egress.invalid/beacon", "https://egress.invalid/beacon"] {
            let url = try #require(URL(string: raw))
            let blocked = try await mainFrameLoadError(url, ruleList: rules)
            #expect(
                blocked?.domain == "WebKitErrorDomain" && blocked?.code == Self.blockedByContentBlocker,
                "\(raw) was not stopped by the rule list: \(String(describing: blocked))"
            )
            // Control group: the same load without the list fails in the network instead.
            let unblocked = try await mainFrameLoadError(url, ruleList: nil)
            #expect(unblocked?.code != Self.blockedByContentBlocker, "\(raw) control: \(String(describing: unblocked))")
        }
    }

    private static let blockedByContentBlocker = 104

    @Test("An isolated page loads only after its rule list attaches, and its local subresources still load", .timeLimit(.minutes(1)))
    func isolatedPageWaitsForRulesThenLoadsLocalContent() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lw-isolated-local-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("<!doctype html><meta charset=\"utf-8\"><script src=\"sub.js\"></script>".utf8)
            .write(to: folder.appendingPathComponent("index.html"))
        try Data("document.title = 'sub-loaded';".utf8).write(to: folder.appendingPathComponent("sub.js"))
        let view = HTMLWallpaperView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), initialEphemeral: true)
        defer { view.cleanup() }
        let (ready, readied) = AsyncStream<Void>.makeStream()
        view.onReady = { _ in readied.yield() }
        var config = HTMLConfig.default
        config.originKind = .workshopImport
        view.apply(config)
        let bookmark = try #require(ResourceUtilities.createBookmark(for: folder))

        view.loadSource(.folder(bookmarkData: bookmark, indexFileName: "index.html"))
        #expect(view.webView.url == nil, "the isolated page was requested before its rule list could attach")

        for await _ in ready {
            break
        }
        #expect(view.webView.url?.scheme == FolderURLSchemeHandler.scheme)
        let title = try await view.webView.evaluateJavaScript("document.title") as? String
        #expect(title == "sub-loaded", "a local subresource of the isolated page did not load")
    }

    @Test("A readiness wait started while the load waits for its rule list resolves to that load", .timeLimit(.minutes(1)))
    func readinessWaitStartedBeforeRulesAttachIsReady() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lw-isolated-ready-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("<!doctype html><meta charset=\"utf-8\"><body style=\"background:#123\"></body>".utf8)
            .write(to: folder.appendingPathComponent("index.html"))
        let view = HTMLWallpaperView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), initialEphemeral: true)
        defer { view.cleanup() }
        let window = ParkedTestWindow(
            contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.parkOffScreen()
        defer { window.close() }
        var config = HTMLConfig.default
        config.originKind = .workshopImport
        view.apply(config)
        let bookmark = try #require(ResourceUtilities.createBookmark(for: folder))

        view.loadSource(.folder(bookmarkData: bookmark, indexFileName: "index.html"))
        #expect(view.webView.url == nil, "the load did not wait for its rule list, so this test exercises nothing")

        let result = await view.prepareForDisplay(timeout: .seconds(20))
        #expect(result == .ready)
    }

    /// No public API lists a configuration's rule lists, so the thumbnail path is pinned by shape: added before the web view exists.
    @Test("The thumbnail attaches the isolation rule list before its web view is created")
    func thumbnailAttachesRulesBeforeWebViewExists() throws {
        let source = try RepositoryRoot.source("LiveWallpaper/Infrastructure/Services/WallpaperThumbnailService.swift")
        let rules = try #require(
            source.range(of: "HTMLWallpaperView.preparedNetworkIsolationRuleList()"),
            "the thumbnail path never prepares the isolation rule list"
        )
        let creation = try #require(source.range(of: "let webView = WKWebView("))
        #expect(rules.upperBound < creation.lowerBound, "the rule list is attached after the web view could start loading")
        #expect(
            source[source.startIndex ..< rules.lowerBound].suffix(200).contains("requiresNetworkIsolation"),
            "the rule list is no longer gated on Workshop provenance"
        )
        #expect(
            source[rules.upperBound...].prefix(160).contains("userContentController.add("),
            "the prepared rule list is not attached"
        )
    }
}

/// Yields nil when the main frame finishes, its error when the provisional load fails.
@MainActor
private final class MainFrameOutcomeRecorder: NSObject, WKNavigationDelegate {
    let outcomes: AsyncStream<NSError?>
    private let continuation: AsyncStream<NSError?>.Continuation

    override init() {
        (outcomes, continuation) = AsyncStream<NSError?>.makeStream()
        super.init()
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) {
        continuation.yield(nil)
    }

    func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        continuation.yield(error as NSError)
    }
}
