import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing
import WebKit

@MainActor
@Suite("Packaged web page under the enforced content security policy")
struct PackagedPageContentSecurityPolicyTests {
    @Test("A page served from scene.pkg runs its packaged script", .timeLimit(.minutes(1)))
    func packagedScriptRuns() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lw-packaged-csp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let indexHTML = """
        <!doctype html><html><head><meta charset="utf-8"></head>
        <body><script src="app.js"></script></body></html>
        """
        let packageURL = folder.appendingPathComponent("scene.pkg")
        try FolderURLSchemeHandlerIsolationTests.makePackageData(entries: [
            ("index.html", Data(indexHTML.utf8)),
            ("app.js", Data("window.__lwPkgLoaded__ = true;".utf8)),
        ]).write(to: packageURL)
        let file = try FileHandle(forReadingFrom: packageURL)
        defer { try? file.close() }

        let handler = FolderURLSchemeHandler()
        handler.cspEnforcementEnabled = true
        handler.folderURL = folder
        try handler.setPackageBacking(.init(url: packageURL, package: .parseIndex(streamingFrom: file)))

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(handler, forURLScheme: FolderURLSchemeHandler.scheme)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        let nonce = try #require(handler.currentSessionNonce)
        let entry = try #require(
            URL(string: "\(FolderURLSchemeHandler.scheme)://\(FolderURLSchemeHandler.host)/index.html?n=\(nonce)")
        )
        webView.load(URLRequest(url: entry))

        let loadedCheck = "location.protocol === '\(FolderURLSchemeHandler.scheme):' && document.readyState === 'complete'"
        var loaded = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !loaded, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            loaded = try await webView.evaluateJavaScript(loadedCheck) as? Bool == true
        }
        try #require(loaded, "the packaged index.html never finished loading")
        let ran = try await webView.evaluateJavaScript("window.__lwPkgLoaded__ === true") as? Bool
        #expect(ran == true, "app.js from the package did not run")
    }
}
