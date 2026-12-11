import AppKit
import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing
import WebKit

@Suite("HTML wallpaper local file access")
@MainActor
struct HTMLWallpaperLocalFileAccessTests {
    @Test("Single HTML files grant WebKit read access to that file only")
    func singleFileReadAccessIsTheFileItself() {
        let fileURL = URL(fileURLWithPath: "/a/b/page.html")
        let root = HTMLWallpaperView.readAccessRoot(forFileURL: fileURL)

        #expect(root == fileURL)
        #expect(HTMLWallpaperView.fileURL(fileURL, isContainedIn: root))
        #expect(!HTMLWallpaperView.fileURL(URL(fileURLWithPath: "/a/b/other.html"), isContainedIn: root))
    }
}

@Suite("HTML folder URL scheme")
@MainActor
struct HTMLFolderURLSchemeTests {
    @Test("Folder scheme rejects traversal outside the granted folder")
    func rejectsTraversalOutsideGrantedFolder() throws {
        let fixture = try makeFolderFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let handler = FolderURLSchemeHandler()
        handler.folderURL = fixture.folder

        let task = try CapturingURLSchemeTask(
            url: #require(URL(string: "livewallpaper://wallpaper/%2e%2e/secret.txt")),
            mainDocumentURL: makeTopLevelURL(handler: handler)
        )

        handler.webView(WKWebView(), start: task)

        #expect(task.failure != nil)
        #expect(task.receivedData.isEmpty)
    }

    @Test("Folder scheme rejects symlinks that resolve outside the granted folder")
    func rejectsSymlinkEscapes() throws {
        let fixture = try makeFolderFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let symlink = fixture.folder.appendingPathComponent("linked-secret.txt")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: fixture.secret)
        let handler = FolderURLSchemeHandler()
        handler.folderURL = fixture.folder

        let task = try CapturingURLSchemeTask(
            url: #require(URL(string: "livewallpaper://wallpaper/linked-secret.txt")),
            mainDocumentURL: makeTopLevelURL(handler: handler)
        )

        handler.webView(WKWebView(), start: task)

        #expect(task.failure != nil)
        #expect(task.receivedData.isEmpty)
    }

    @Test("Folder scheme sends large assets in bounded chunks")
    func sendsLargeAssetsInBoundedChunks() async throws {
        let fixture = try makeFolderFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let largeFile = fixture.folder.appendingPathComponent("large.bin")
        let payload = Data(repeating: 0xA5, count: 200 * 1024)
        try payload.write(to: largeFile)
        let handler = FolderURLSchemeHandler()
        handler.folderURL = fixture.folder

        let task = try CapturingURLSchemeTask(
            url: #require(URL(string: "livewallpaper://wallpaper/large.bin")),
            mainDocumentURL: makeTopLevelURL(handler: handler)
        )

        handler.webView(WKWebView(), start: task)

        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while task.didFinishCallCount == 0, task.failure == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(task.failure == nil)
        #expect(task.didFinishCallCount == 1)
        #expect(task.receivedData.count > 1)
        #expect(task.receivedData.allSatisfy { $0.count <= 64 * 1024 })
        #expect(task.receivedData.reduce(0) { $0 + $1.count } == payload.count)
    }

    private func makeTopLevelURL(handler: FolderURLSchemeHandler) -> URL {
        let nonce = handler.currentSessionNonce ?? ""
        return URL(string: "livewallpaper://wallpaper/index.html?n=\(nonce)")!
    }

    private func makeFolderFixture() throws -> (root: URL, folder: URL, secret: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveWallpaperSchemeTests-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let secret = root.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: secret)
        return (root, folder, secret)
    }
}

@Suite("HTML navigation policy")
struct HTMLNavigationPolicyTests {
    @Test("Only HTTP and HTTPS links may be opened externally")
    func externalOpeningIsRestrictedToHTTPAndHTTPS() throws {
        #expect(try HTMLWallpaperView.isAllowedRemoteURL(#require(URL(string: "https://example.com"))))
        #expect(try HTMLWallpaperView.isAllowedRemoteURL(#require(URL(string: "http://example.com"))))
        #expect(try !HTMLWallpaperView.isAllowedRemoteURL(#require(URL(string: "file:///etc/passwd"))))
        #expect(try !HTMLWallpaperView.isAllowedRemoteURL(#require(URL(string: "javascript:alert(1)"))))
        #expect(try !HTMLWallpaperView.isAllowedRemoteURL(#require(URL(string: "livewallpaper://wallpaper/index.html"))))
    }
}

@Suite("HTML wallpaper mouse interaction")
@MainActor
struct HTMLWallpaperMouseInteractionTests {
    @Test("Passive HTML wallpapers keep mouse events passing through")
    func passiveHTMLWallpapersKeepMouseEventsPassingThrough() {
        let session = AmbientWallpaperSessionBuilder().makeHTMLSession(
            source: .inline("<html><body></body></html>"),
            config: HTMLConfig(allowMouseInteraction: false),
            frame: CGRect(x: 0, y: 0, width: 16, height: 16)
        )
        defer { session.cleanup() }

        #expect(session.wallpaperWindow?.ignoresMouseEvents == true)
        #expect((session.wallpaperWindow?.level.rawValue ?? 0) == CGWindowLevelForKey(.desktopWindow) - 1)
    }
}

private final class CapturingURLSchemeTask: NSObject, WKURLSchemeTask, @unchecked Sendable {
    let request: URLRequest
    private(set) var responses: [URLResponse] = []
    private(set) var receivedData: [Data] = []
    private(set) var didFinishCallCount = 0
    private(set) var failure: Error?

    init(url: URL, mainDocumentURL: URL? = nil) {
        var request = URLRequest(url: url)
        request.mainDocumentURL = mainDocumentURL
        self.request = request
    }

    func didReceive(_ response: URLResponse) {
        responses.append(response)
    }

    func didReceive(_ data: Data) {
        receivedData.append(data)
    }

    func didFinish() {
        didFinishCallCount += 1
    }

    func didFailWithError(_ error: any Error) {
        failure = error
    }
}
