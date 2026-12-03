import Testing
import Foundation
import WebKit
import LiveWallpaperCore
@testable import LiveWallpaper

@Suite("FolderURLSchemeHandler isolation regressions")
@MainActor
struct FolderURLSchemeHandlerIsolationTests {

    @Test("Clearing folderURL also rotates the session nonce")
    func clearingFolderURLDropsNonce() {
        let handler = FolderURLSchemeHandler()
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        handler.folderURL = folder
        let firstNonce = handler.currentSessionNonce
        #expect(firstNonce != nil)

        handler.folderURL = nil
        #expect(handler.currentSessionNonce == nil)

        handler.folderURL = folder
        #expect(handler.currentSessionNonce != firstNonce)
    }

    @Test("Top-level requests are rejected once the folder is cleared")
    func staleTopLevelRequestRejected() {
        let handler = FolderURLSchemeHandler()
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        try? "<!doctype html><title>x</title>".write(
            to: folder.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )

        handler.folderURL = folder
        let nonce = handler.currentSessionNonce ?? ""
        let request = URLRequest(url: URL(string: "livewallpaper://wallpaper/index.html?n=\(nonce)")!)

        let live = FakeURLSchemeTask(request: request)
        handler.webView(makeWebView(), start: live)
        handler.webView(makeWebView(), stop: live)
        #expect(live.failedError == nil)

        handler.folderURL = nil
        let stale = FakeURLSchemeTask(request: request)
        handler.webView(makeWebView(), start: stale)
        #expect(stale.failedError != nil)
    }

    @Test("Top-level requests with a wrong nonce are rejected")
    func wrongNonceRejected() {
        let handler = FolderURLSchemeHandler()
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        handler.folderURL = folder
        let request = URLRequest(url: URL(string: "livewallpaper://wallpaper/index.html?n=NOT-THE-NONCE")!)
        let task = FakeURLSchemeTask(request: request)
        handler.webView(makeWebView(), start: task)

        #expect(task.failedError != nil)
    }

    @Test("Top-level requests without any query are rejected")
    func missingNonceRejected() {
        let handler = FolderURLSchemeHandler()
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        handler.folderURL = folder
        let request = URLRequest(url: URL(string: "livewallpaper://wallpaper/index.html")!)
        let task = FakeURLSchemeTask(request: request)
        handler.webView(makeWebView(), start: task)

        #expect(task.failedError != nil)
    }

    @Test("Wrong host is rejected even when folder is active")
    func wrongHostRejected() {
        let handler = FolderURLSchemeHandler()
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        handler.folderURL = folder
        let nonce = handler.currentSessionNonce ?? ""
        let request = URLRequest(url: URL(string: "livewallpaper://other-host/index.html?n=\(nonce)")!)
        let task = FakeURLSchemeTask(request: request)
        handler.webView(makeWebView(), start: task)

        #expect(task.failedError != nil)
    }

    @Test("Subresource requests bypass the nonce check (scheme + host already gated)")
    func subresourceWithoutNonceAllowed() async throws {
        let handler = FolderURLSchemeHandler()
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let payload = Data("console.log('ok')".utf8)
        try payload.write(to: folder.appendingPathComponent("app.js"))

        handler.folderURL = folder

        let mainDocURL = URL(string: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")")!
        var request = URLRequest(url: URL(string: "livewallpaper://wallpaper/app.js")!)
        request.mainDocumentURL = mainDocURL

        let task = FakeURLSchemeTask(request: request)
        handler.webView(makeWebView(), start: task)

        try await waitUntil(timeout: .seconds(2)) { task.didFinishCalled || task.failedError != nil }
        handler.webView(makeWebView(), stop: task)

        #expect(task.failedError == nil)
        #expect(task.didFinishCalled)
    }

    @Test("Package backend serves a scene.pkg entry's exact bytes")
    func packageBackendServesEntryBytes() async throws {
        let handler = FolderURLSchemeHandler()
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let jsBytes = Data("console.log('pkg-entry')".utf8)
        let pkgURL = folder.appendingPathComponent("scene.pkg")
        try Self.makePackageData(entries: [
            ("index.html", Data("<html>pkg</html>".utf8)),
            ("app.js", jsBytes)
        ]).write(to: pkgURL)

        let backing = try Self.packageBacking(at: pkgURL)
        handler.folderURL = folder
        handler.setPackageBacking(backing)

        var request = URLRequest(url: URL(string: "livewallpaper://wallpaper/app.js")!)
        request.mainDocumentURL = URL(string: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")")
        let task = FakeURLSchemeTask(request: request)
        handler.webView(makeWebView(), start: task)
        try await waitUntil(timeout: .seconds(2)) { task.didFinishCalled || task.failedError != nil }

        #expect(task.failedError == nil)
        #expect(task.didFinishCalled)
        #expect(task.receivedData.reduce(Data(), +) == jsBytes)
        let http = task.receivedResponse as? HTTPURLResponse
        #expect(http?.value(forHTTPHeaderField: "Content-Type")?.contains("javascript") == true)
        #expect(http?.value(forHTTPHeaderField: "Content-Length") == "\(jsBytes.count)")
    }

    @Test("Literal percent escapes in filenames serve their authored bytes", arguments: [false, true])
    func literalPercentFilenameServesExactBytes(packaged: Bool) async throws {
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let expected = Data("<html>literal-percent</html>".utf8)
        let alias = Data("<html>space-alias</html>".utf8)
        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder
        if packaged {
            let packageURL = folder.appendingPathComponent("scene.pkg")
            try Self.makePackageData(entries: [
                ("index%20one.html", expected),
                ("index one.html", alias),
            ]).write(to: packageURL)
            try handler.setPackageBacking(Self.packageBacking(at: packageURL))
        } else {
            try expected.write(to: folder.appendingPathComponent("index%20one.html"))
            try alias.write(to: folder.appendingPathComponent("index one.html"))
        }
        let url = try #require(URL(string: "livewallpaper://wallpaper/index%2520one.html?n=\(handler.currentSessionNonce ?? "")"))
        let task = FakeURLSchemeTask(request: URLRequest(url: url))
        let webView = makeWebView()
        defer { handler.webView(webView, stop: task) }
        handler.webView(webView, start: task)
        try await waitUntil(timeout: .seconds(2)) { task.didFinishCalled || task.failedError != nil }

        try #require(task.didFinishCalled)
        #expect(task.failedError == nil)
        #expect(task.receivedData.reduce(Data(), +) == expected)
    }

    @Test("Package backend honours a Range request against an entry slice")
    func packageBackendHonoursRange() async throws {
        let handler = FolderURLSchemeHandler()
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let full = Data((0..<200).map { UInt8($0 & 0xff) })
        let pkgURL = folder.appendingPathComponent("scene.pkg")
        try Self.makePackageData(entries: [
            ("index.html", Data("<html></html>".utf8)),
            ("clip.bin", full)
        ]).write(to: pkgURL)

        handler.folderURL = folder
        handler.setPackageBacking(try Self.packageBacking(at: pkgURL))

        var request = URLRequest(url: URL(string: "livewallpaper://wallpaper/clip.bin")!)
        request.mainDocumentURL = URL(string: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")")
        request.setValue("bytes=10-19", forHTTPHeaderField: "Range")
        let task = FakeURLSchemeTask(request: request)
        handler.webView(makeWebView(), start: task)
        try await waitUntil(timeout: .seconds(2)) { task.didFinishCalled || task.failedError != nil }

        #expect(task.failedError == nil)
        #expect(task.receivedData.reduce(Data(), +) == full[10...19])
        let http = task.receivedResponse as? HTTPURLResponse
        #expect(http?.statusCode == 206)
        #expect(http?.value(forHTTPHeaderField: "Content-Range") == "bytes 10-19/200")
    }

    @Test("Loose files win over same-named package entries (no plain-folder regression)")
    func packageBackendPrefersLooseFileOverPackageEntry() async throws {
        let handler = FolderURLSchemeHandler()
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let looseBytes = Data("<html>loose-wins</html>".utf8)
        try looseBytes.write(to: folder.appendingPathComponent("index.html"))
        let pkgURL = folder.appendingPathComponent("scene.pkg")
        try Self.makePackageData(entries: [
            ("index.html", Data("<html>packaged</html>".utf8))
        ]).write(to: pkgURL)

        handler.folderURL = folder
        handler.setPackageBacking(try Self.packageBacking(at: pkgURL))

        let url = URL(string: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")")!
        let task = FakeURLSchemeTask(request: URLRequest(url: url))
        handler.webView(makeWebView(), start: task)
        try await waitUntil(timeout: .seconds(2)) { task.didFinishCalled || task.failedError != nil }

        #expect(task.failedError == nil)
        #expect(task.receivedData.reduce(Data(), +) == looseBytes)
    }

    @Test("Package backend falls back to a loose sibling for non-package files")
    func packageBackendFallsBackToLooseFile() async throws {
        let handler = FolderURLSchemeHandler()
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let pkgURL = folder.appendingPathComponent("scene.pkg")
        try Self.makePackageData(entries: [
            ("index.html", Data("<html></html>".utf8))
        ]).write(to: pkgURL)
        let looseBytes = Data("{\"loose\":true}".utf8)
        try looseBytes.write(to: folder.appendingPathComponent("project.json"))

        handler.folderURL = folder
        handler.setPackageBacking(try Self.packageBacking(at: pkgURL))

        var request = URLRequest(url: URL(string: "livewallpaper://wallpaper/project.json")!)
        request.mainDocumentURL = URL(string: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")")
        let task = FakeURLSchemeTask(request: request)
        handler.webView(makeWebView(), start: task)
        try await waitUntil(timeout: .seconds(2)) { task.didFinishCalled || task.failedError != nil }

        #expect(task.failedError == nil)
        #expect(task.receivedData.reduce(Data(), +) == looseBytes)
    }

    @Test("Ogg fallback validates the final sibling before serving bytes", arguments: [false, true])
    func oggFallbackRejectsEscapingSibling(hasSafeAlternative: Bool) async throws {
        let root = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside.txt")
        let outsideBytes = Data("outside-source-sentinel".utf8)
        try outsideBytes.write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("audio.mp3"), withDestinationURL: outside
        )
        let safeBytes = Data("safe-audio-sibling".utf8)
        if hasSafeAlternative {
            try safeBytes.write(to: folder.appendingPathComponent("audio.m4a"))
        }
        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder
        let webView = makeWebView()
        let requestURL = try #require(URL(string: "livewallpaper://wallpaper/audio.ogg"))
        var request = URLRequest(url: requestURL)
        request.mainDocumentURL = URL(string: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")")
        let task = FakeURLSchemeTask(request: request)
        defer { handler.webView(webView, stop: task) }
        handler.webView(webView, start: task)
        try await waitUntil(timeout: .seconds(2)) { task.didFinishCalled || task.failedError != nil }
        #expect(task.didFinishCalled || task.failedError != nil, "The request must finish within its deadline")
        let received = task.receivedData.reduce(Data(), +)
        #expect(received != outsideBytes)
        if hasSafeAlternative {
            #expect(task.failedError == nil)
            #expect(received == safeBytes, "An invalid first sibling must not hide a later safe sibling")
        } else {
            #expect(received.isEmpty)
        }
    }

    @Test("A missing media file stays a file-not-found failure, not a successful codec response",
          arguments: ["ogg", "oga", "opus", "webm"])
    func missingMediaRemainsFileNotFound(ext: String) async throws {
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder
        let webView = makeWebView()
        let requestURL = try #require(URL(string: "livewallpaper://wallpaper/missing.\(ext)"))
        var request = URLRequest(url: requestURL)
        request.mainDocumentURL = URL(string: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")")
        let task = FakeURLSchemeTask(request: request)
        defer { handler.webView(webView, stop: task) }
        handler.webView(webView, start: task)
        try await waitUntil(timeout: .seconds(2)) { task.didFinishCalled || task.failedError != nil }

        let error = try #require(task.failedError as NSError?)
        #expect(error.domain == NSCocoaErrorDomain)
        #expect(error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError)
        #expect(task.receivedResponse == nil && task.receivedData.isEmpty)
        #expect(!task.didFinishCalled)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("missing.\(ext)").path))
    }

    @Test("Ogg fallback accepts a regular sibling symlink within the source root")
    func oggFallbackAcceptsContainedSibling() async throws {
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data("contained-audio".utf8)
        let audio = folder.appendingPathComponent("audio-bytes")
        try bytes.write(to: audio)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("audio.mp3"), withDestinationURL: audio
        )
        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder
        let webView = makeWebView()
        let requestURL = try #require(URL(string: "livewallpaper://wallpaper/audio.ogg"))
        var request = URLRequest(url: requestURL)
        request.mainDocumentURL = URL(string: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")")
        let task = FakeURLSchemeTask(request: request)
        defer { handler.webView(webView, stop: task) }
        handler.webView(webView, start: task)
        try await waitUntil(timeout: .seconds(2)) { task.didFinishCalled || task.failedError != nil }
        #expect(task.didFinishCalled)
        #expect(task.failedError == nil)
        #expect(task.receivedData.reduce(Data(), +) == bytes)
        let response = task.receivedResponse as? HTTPURLResponse
        #expect(response?.value(forHTTPHeaderField: "Content-Type") == "audio/mpeg")
    }

    @Test("HTML package opening verifies its source folder", arguments: [false, true])
    func htmlPackageOpeningChecksContainment(inside: Bool) async throws {
        let root = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let actual = (inside ? folder : root).appendingPathComponent("actual.pkg")
        try Self.makePackageData(entries: [("index.html", Data("offline fixture".utf8))]).write(to: actual)
        let link = folder.appendingPathComponent("scene.pkg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: actual)
        do {
            let backing = try await HTMLWallpaperView.packageBacking(forPackageURL: link, inside: folder)
            #expect(inside, "An outside package must be refused before indexing")
            #expect(backing.url == actual.standardizedFileURL.resolvingSymlinksInPath())
        } catch {
            #expect(!inside, "A contained regular package symlink must remain usable")
        }
    }

    @Test("Distinct missing resources stop being diagnosed after a per-session cap", .timeLimit(.minutes(1)))
    func missingResourceDiagnosticsAreCapped() async throws {
        let folder = makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder
        var listings = 0
        handler.listDirectoryForDiagnostics = { _ in
            listings += 1
            return []
        }
        let webView = makeWebView()
        let tasks = try (0 ..< 100).map { index in
            let url = try #require(URL(string: "livewallpaper://wallpaper/missing-\(index).js"))
            var request = URLRequest(url: url)
            request.mainDocumentURL = URL(string: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")")
            return FakeURLSchemeTask(request: request)
        }
        for task in tasks {
            handler.webView(webView, start: task)
        }
        try await waitUntil(timeout: .seconds(10)) { tasks.allSatisfy { $0.failedError != nil } }

        #expect(tasks.allSatisfy { $0.failedError != nil })
        #expect(listings <= 32)
        #expect(handler.reportedMissingResources.count <= 32)
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }

    private static func packageBacking(at pkgURL: URL) throws -> FolderURLSchemeHandler.PackageBacking {
        let handle = try FileHandle(forReadingFrom: pkgURL)
        defer { try? handle.close() }
        let package = try WallpaperEnginePackage.parseIndex(streamingFrom: handle)
        return FolderURLSchemeHandler.PackageBacking(url: pkgURL, package: package)
    }

    static func makePackageData(entries: [(name: String, bytes: Data)]) -> Data {
        var payload = Data()
        var resolved: [(name: String, offset: UInt32, size: UInt32)] = []
        for entry in entries {
            resolved.append((entry.name, UInt32(payload.count), UInt32(entry.bytes.count)))
            payload.append(entry.bytes)
        }

        var data = Data()
        func appendU32(_ value: UInt32) {
            data.append(UInt8(value & 0xff))
            data.append(UInt8((value >> 8) & 0xff))
            data.append(UInt8((value >> 16) & 0xff))
            data.append(UInt8((value >> 24) & 0xff))
        }
        let magic = Array("PKGV0022".utf8)
        appendU32(UInt32(magic.count))
        data.append(contentsOf: magic)
        appendU32(UInt32(resolved.count))
        for entry in resolved {
            let nameBytes = Array(entry.name.utf8)
            appendU32(UInt32(nameBytes.count))
            data.append(contentsOf: nameBytes)
            appendU32(entry.offset)
            appendU32(entry.size)
        }
        data.append(payload)
        return data
    }

    private func makeTemporaryFolder() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LWSchemeTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func waitUntil(
        timeout: Duration,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

@Suite("HTMLWallpaperView source-isolation contract")
@MainActor
struct HTMLWallpaperViewSourceIsolationTests {

    @Test("Switching from .folder to .url clears folderURL and rotates nonce")
    func switchingToRemoteClearsFolder() {
        let view = HTMLWallpaperView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LWView-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? "<!doctype html><title>z</title>".write(
            to: folder.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )
        defer { try? FileManager.default.removeItem(at: folder) }

        guard let bookmark = ResourceUtilities.createBookmark(for: folder) else {
            Issue.record("Bookmark creation failed in test environment")
            return
        }
        view.loadSource(.folder(bookmarkData: bookmark, indexFileName: "index.html"))
        #expect(view.folderHandlerSnapshot.folderURL != nil)

        view.loadSource(.url(URL(string: "https://example.com")!))
        #expect(view.folderHandlerSnapshot.folderURL == nil)
        #expect(view.folderHandlerSnapshot.currentSessionNonce == nil)
    }
}

@Suite("HTMLWallpaperView navigation policy")
struct HTMLWallpaperNavigationPolicyTests {

    @MainActor
    @Test("Only main-frame HTTP failures fail wallpaper preparation", arguments: [404, 500])
    func httpFailureBelongsToMainFrame(status: Int) throws {
        let view = HTMLWallpaperView(frame: .zero, initialEphemeral: true)
        defer { view.cleanup() }
        view.preparationGeneration = 42
        var errors: [WallpaperRuntimeError] = []
        view.onError = { errors.append($0) }
        let url = try #require(URL(string: "https://offline.invalid/frame"))
        let success = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let failure = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        view.handleNavigationResponse(success, isForMainFrame: true, currentURL: url)
        view.handleNavigationResponse(failure, isForMainFrame: false, currentURL: url)
        #expect(errors.isEmpty)
        #expect(view.failedPreparationGeneration == nil)
        view.handleNavigationResponse(failure, isForMainFrame: true, currentURL: url)
        #expect(errors.count == 1)
        #expect(view.failedPreparationGeneration == 42)
    }

    /// The folder scheme answers a missing file with the file error, not an HTTP 404, so the
    /// classifier has to read that error as the project's entry page being absent.
    @MainActor
    @Test("A local project without its entry page reports web.entry_missing")
    func missingEntryPageIsClassified() async throws {
        let folder = makeReadRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bookmark = try #require(ResourceUtilities.createBookmark(for: folder))
        let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), initialEphemeral: true)
        defer { view.cleanup() }
        var causes: [WallpaperFailureCause?] = []
        view.onFailureCause = { causes.append($0) }
        view.loadSource(.folder(bookmarkData: bookmark, indexFileName: "index.html"))
        let deadline = ContinuousClock.now + .seconds(10)
        while causes.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(causes.last??.code == "web.entry_missing")
        #expect(causes.last??.canRetry == false)
    }

    private func makeReadRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LWNavPolicy-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Remote source rejects file:// navigation")
    func remoteSourceRejectsFileURL() {
        let target = URL(fileURLWithPath: "/etc/passwd")
        let decision = HTMLWallpaperView.navigationDecision(
            for: target,
            navigationType: .other,
            currentURL: URL(string: "https://example.com/"),
            allowMouseInteraction: false,
            hasRecentUserPress: false,
            localReadAccessRoot: nil
        )
        #expect(decision == .cancel)
    }

    /// `loadHTMLString` is reported as an `about:blank` `.other` navigation, so
    /// cancelling it would leave every inline wallpaper a permanently empty document.
    @Test("about:blank is allowed so inline sources and hibernation teardown can load")
    func aboutBlankIsAllowed() {
        for type in [WKNavigationType.other, .reload] {
            let decision = HTMLWallpaperView.navigationDecision(
                for: HTMLWallpaperView.aboutBlank,
                navigationType: type,
                currentURL: nil,
                allowMouseInteraction: false,
                hasRecentUserPress: false,
                localReadAccessRoot: nil
            )
            #expect(decision == .allow, "about:blank must survive \(type)")
        }
    }

    /// Control: the allowance is an exact-URL match, not the `about:` scheme.
    @Test("Other about: URLs stay cancelled")
    func otherAboutURLsAreCancelled() {
        for raw in ["about:config", "about:blank#x", "about:"] {
            let decision = HTMLWallpaperView.navigationDecision(
                for: URL(string: raw)!,
                navigationType: .other,
                currentURL: nil,
                allowMouseInteraction: false,
                hasRecentUserPress: false,
                localReadAccessRoot: nil
            )
            #expect(decision == .cancel, "\(raw) must not ride the about:blank allowance")
        }
    }

    @Test("Remote source rejects scripted cross-origin navigation")
    func remoteSourceRejectsCrossOriginNavigation() {
        let source = URL(string: "https://trusted.example/wallpaper")!
        let decision = HTMLWallpaperView.navigationDecision(
            for: URL(string: "https://attacker.example/payload")!,
            navigationType: .other,
            currentURL: source,
            allowMouseInteraction: false,
            hasRecentUserPress: false,
            localReadAccessRoot: nil,
            remoteSourceOrigin: source
        )
        #expect(decision == .cancel)
    }

    @Test("Remote source allows same-origin navigation with an implicit default port")
    func remoteSourceAllowsSameOriginNavigation() {
        let source = URL(string: "https://trusted.example:443/wallpaper")!
        let decision = HTMLWallpaperView.navigationDecision(
            for: URL(string: "https://trusted.example/redirected")!,
            navigationType: .other,
            currentURL: source,
            allowMouseInteraction: false,
            hasRecentUserPress: false,
            localReadAccessRoot: nil,
            remoteSourceOrigin: source
        )
        #expect(decision == .allow)
    }

    @Test("Remote source rejects navigation to a different effective port")
    func remoteSourceRejectsDifferentPort() {
        let source = URL(string: "https://trusted.example/wallpaper")!
        let decision = HTMLWallpaperView.navigationDecision(
            for: URL(string: "https://trusted.example:8443/payload")!,
            navigationType: .other,
            currentURL: source,
            allowMouseInteraction: false,
            hasRecentUserPress: false,
            localReadAccessRoot: nil,
            remoteSourceOrigin: source
        )
        #expect(decision == .cancel)
    }

    @Test("Remote source trust stays pinned after current URL changes")
    func remoteSourceTrustDoesNotFollowCurrentURL() {
        let source = URL(string: "https://trusted.example/wallpaper")!
        let attacker = URL(string: "https://attacker.example/landing")!
        let decision = HTMLWallpaperView.navigationDecision(
            for: URL(string: "https://attacker.example/next")!,
            navigationType: .reload,
            currentURL: attacker,
            allowMouseInteraction: false,
            hasRecentUserPress: false,
            localReadAccessRoot: nil,
            remoteSourceOrigin: source
        )
        #expect(decision == .cancel)
    }

    @Test("Inline source rejects file:// navigation")
    func inlineSourceRejectsFileURL() {
        let target = URL(fileURLWithPath: "/private/var/db/secret")
        let decision = HTMLWallpaperView.navigationDecision(
            for: target,
            navigationType: .other,
            currentURL: nil,
            allowMouseInteraction: false,
            hasRecentUserPress: false,
            localReadAccessRoot: nil
        )
        #expect(decision == .cancel)
    }

    @Test("Local file source allows sibling file inside read root")
    func localSourceAllowsSiblingFile() {
        let root = makeReadRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sibling = root.appendingPathComponent("asset.css")
        let decision = HTMLWallpaperView.navigationDecision(
            for: sibling,
            navigationType: .other,
            currentURL: root.appendingPathComponent("index.html"),
            allowMouseInteraction: false,
            hasRecentUserPress: false,
            localReadAccessRoot: root
        )
        #expect(decision == .allow)
    }

    @Test("Local file source rejects parent traversal outside read root")
    func localSourceRejectsParentTraversal() {
        let root = makeReadRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let escape = root.deletingLastPathComponent().appendingPathComponent("../etc/passwd")
        let decision = HTMLWallpaperView.navigationDecision(
            for: escape,
            navigationType: .other,
            currentURL: root.appendingPathComponent("index.html"),
            allowMouseInteraction: false,
            hasRecentUserPress: false,
            localReadAccessRoot: root
        )
        #expect(decision == .cancel)
    }

    @Test("Folder source rejects file URL outside granted folder")
    func folderSourceRejectsExternalFile() {
        let root = makeReadRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = URL(fileURLWithPath: "/tmp/some-other-file.png")
        let decision = HTMLWallpaperView.navigationDecision(
            for: outside,
            navigationType: .other,
            currentURL: URL(string: "livewallpaper://wallpaper/index.html?n=abc"),
            allowMouseInteraction: false,
            hasRecentUserPress: false,
            localReadAccessRoot: root
        )
        #expect(decision == .cancel)
    }

    @Test("Folder scheme navigation is always allowed")
    func folderSchemeNavigationAllowed() {
        let target = URL(string: "livewallpaper://wallpaper/sub/index.html?n=abc")!
        let decision = HTMLWallpaperView.navigationDecision(
            for: target,
            navigationType: .other,
            currentURL: target,
            allowMouseInteraction: false,
            hasRecentUserPress: false,
            localReadAccessRoot: URL(fileURLWithPath: "/tmp/wp")
        )
        #expect(decision == .allow)
    }

    @Test("Link activation with mouse disabled cancels everything")
    func linkActivationCancelsWithoutMouseInteraction() {
        let target = URL(string: "https://example.com/click")!
        let decision = HTMLWallpaperView.navigationDecision(
            for: target,
            navigationType: .linkActivated,
            currentURL: URL(string: "https://example.com/"),
            allowMouseInteraction: false,
            hasRecentUserPress: true,
            localReadAccessRoot: nil
        )
        #expect(decision == .cancel)
    }

    @Test("Link activation after a real press opens cross-origin remote URL externally")
    func linkActivationOpensCrossOriginExternally() {
        let target = URL(string: "https://other.example/")!
        let decision = HTMLWallpaperView.navigationDecision(
            for: target,
            navigationType: .linkActivated,
            currentURL: URL(string: "https://example.com/"),
            allowMouseInteraction: true,
            hasRecentUserPress: true,
            localReadAccessRoot: nil
        )
        #expect(decision == .openExternally(target))
    }

    /// A script's `a.click()` arrives as `.linkActivated` with no press behind it.
    @Test("Link activation without a real press never leaves for the browser")
    func scriptedLinkActivationIsCancelled() throws {
        let target = try #require(URL(string: "https://exfil.example/?d=secret"))
        let decision = HTMLWallpaperView.navigationDecision(
            for: target,
            navigationType: .linkActivated,
            currentURL: URL(string: "https://example.com/"),
            allowMouseInteraction: true,
            hasRecentUserPress: false,
            localReadAccessRoot: nil
        )
        #expect(decision == .cancel)
    }

    @Test("Same-origin link activation stays in the view without a press")
    func sameOriginLinkActivationNeedsNoPress() throws {
        let target = try #require(URL(string: "https://example.com/next"))
        let decision = HTMLWallpaperView.navigationDecision(
            for: target,
            navigationType: .linkActivated,
            currentURL: URL(string: "https://example.com/"),
            allowMouseInteraction: true,
            hasRecentUserPress: false,
            localReadAccessRoot: nil
        )
        #expect(decision == .allow)
    }

    @Test("One real press opens the browser once, and a stale press not at all")
    func pressIsSpentByOneExternalOpen() throws {
        let target = try #require(URL(string: "https://other.example/"))
        func decide(_ press: HTMLWallpaperView.UserPressLatch, at uptime: TimeInterval) -> HTMLWallpaperView.NavigationDecision {
            HTMLWallpaperView.navigationDecision(
                for: target,
                navigationType: .linkActivated,
                currentURL: URL(string: "https://example.com/"),
                allowMouseInteraction: true,
                hasRecentUserPress: press.isRecent(at: uptime),
                localReadAccessRoot: nil
            )
        }
        var press = HTMLWallpaperView.UserPressLatch()
        press.notePress(at: 100)
        let first = decide(press, at: 100.2)
        #expect(first == .openExternally(target))
        press.spend(on: first)
        #expect(decide(press, at: 100.3) == .cancel, "one press opened a second external page")

        press.notePress(at: 200)
        #expect(decide(press, at: 200 + HTMLWallpaperView.UserPressLatch.window + 0.5) == .cancel)
    }

    @Test("Link activation on remote page rejects file:// click")
    func linkActivationOnRemoteRejectsFile() {
        let decision = HTMLWallpaperView.navigationDecision(
            for: URL(fileURLWithPath: "/etc/passwd"),
            navigationType: .linkActivated,
            currentURL: URL(string: "https://example.com/"),
            allowMouseInteraction: true,
            hasRecentUserPress: true,
            localReadAccessRoot: nil
        )
        #expect(decision == .cancel)
    }

    @Test("Form submission is always cancelled")
    func formSubmissionCancelled() {
        let decision = HTMLWallpaperView.navigationDecision(
            for: URL(string: "https://example.com/submit")!,
            navigationType: .formSubmitted,
            currentURL: URL(string: "https://example.com/"),
            allowMouseInteraction: true,
            hasRecentUserPress: true,
            localReadAccessRoot: nil
        )
        #expect(decision == .cancel)
    }
}

private final class FakeURLSchemeTask: NSObject, WKURLSchemeTask, @unchecked Sendable {
    let request: URLRequest
    private(set) var receivedResponse: URLResponse?
    private(set) var receivedData: [Data] = []
    private(set) var didFinishCalled: Bool = false
    private(set) var failedError: Error?

    init(request: URLRequest) {
        self.request = request
    }

    func didReceive(_ response: URLResponse) {
        receivedResponse = response
    }

    func didReceive(_ data: Data) {
        receivedData.append(data)
    }

    func didFinish() {
        didFinishCalled = true
    }

    func didFailWithError(_ error: Error) {
        failedError = error
    }
}

extension HTMLWallpaperView {
    @MainActor
    var folderHandlerSnapshot: (folderURL: URL?, currentSessionNonce: String?) {
        let mirror = Mirror(reflecting: self)
        guard let handler = mirror.children.first(where: { $0.label == "folderHandler" })?.value as? FolderURLSchemeHandler else {
            return (nil, nil)
        }
        return (handler.folderURL, handler.currentSessionNonce)
    }
}
