import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing
import WebKit

@Suite("FolderURLSchemeHandler multi-chunk streaming")
@MainActor
struct FolderURLSchemeHandlerStreamingTests {
    private static let chunk = FolderURLSchemeHandler.responseChunkSize
    private static let payload = Data((0 ..< (chunk * 3 + 123)).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    @Test("A loose file streams in bounded chunks with its exact bytes", arguments: [nil, "bytes=1000-140000"])
    func looseFile(range: String?) async throws {
        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.payload.write(to: folder.appendingPathComponent("clip.bin"))

        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder
        let task = try await serve(handler, range: range)

        try expectStreamed(task, range: range)
    }

    @Test("A package entry streams in bounded chunks with its exact bytes", arguments: [nil, "bytes=1000-140000"])
    func packageEntry(range: String?) async throws {
        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pkgURL = folder.appendingPathComponent("scene.pkg")
        try FolderURLSchemeHandlerIsolationTests.makePackageData(entries: [
            ("index.html", Data("<html></html>".utf8)),
            ("clip.bin", Self.payload),
        ]).write(to: pkgURL)

        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder
        let handle = try FileHandle(forReadingFrom: pkgURL)
        defer { try? handle.close() }
        try handler.setPackageBacking(FolderURLSchemeHandler.PackageBacking(
            url: pkgURL,
            package: WallpaperEnginePackage.parseIndex(streamingFrom: handle)
        ))
        let task = try await serve(handler, range: range)

        try expectStreamed(task, range: range)
    }

    @Test("A missing Ogg-family loose file is answered by its mp3 sibling; other extensions are not", arguments: ["ogg", "OGA", "opus", "wav"])
    func looseOggFallback(requestedExtension: String) async throws {
        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mp3 = Data("mp3 sibling".utf8)
        try mp3.write(to: folder.appendingPathComponent("clip.mp3"))

        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder
        let task = try await serve(handler, range: nil, path: "clip.\(requestedExtension)")

        try expectOggFallback(task, requestedExtension: requestedExtension, served: mp3)
    }

    @Test("A missing Ogg-family package entry is answered by its mp3 sibling; other extensions are not", arguments: ["ogg", "OGA", "opus", "wav"])
    func packageOggFallback(requestedExtension: String) async throws {
        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mp3 = Data("mp3 sibling".utf8)
        let pkgURL = folder.appendingPathComponent("scene.pkg")
        try FolderURLSchemeHandlerIsolationTests.makePackageData(entries: [
            ("index.html", Data("<html></html>".utf8)),
            ("clip.mp3", mp3),
        ]).write(to: pkgURL)

        let handler = FolderURLSchemeHandler()
        handler.folderURL = folder
        let handle = try FileHandle(forReadingFrom: pkgURL)
        defer { try? handle.close() }
        try handler.setPackageBacking(FolderURLSchemeHandler.PackageBacking(
            url: pkgURL,
            package: WallpaperEnginePackage.parseIndex(streamingFrom: handle)
        ))
        let task = try await serve(handler, range: nil, path: "clip.\(requestedExtension)")

        try expectOggFallback(task, requestedExtension: requestedExtension, served: mp3)
    }

    private func expectOggFallback(_ task: RecordingSchemeTask, requestedExtension: String, served: Data) throws {
        guard requestedExtension != "wav" else {
            #expect(task.failedError != nil)
            #expect(task.receivedData.isEmpty)
            return
        }
        #expect(task.failedError == nil)
        #expect(task.receivedData.reduce(Data(), +) == served)
        let http = try #require(task.receivedResponse as? HTTPURLResponse)
        #expect(http.value(forHTTPHeaderField: "Content-Type") == "audio/mpeg")
    }

    private func expectStreamed(_ task: RecordingSchemeTask, range: String?) throws {
        #expect(task.failedError == nil)
        #expect(task.didFinishCalled)
        let expected = range == nil ? Self.payload : Self.payload[1000 ... 140_000]
        #expect(task.receivedData.reduce(Data(), +) == expected)
        #expect(task.receivedData.count > 1)
        #expect(task.receivedData.allSatisfy { $0.count <= Self.chunk })
        let http = try #require(task.receivedResponse as? HTTPURLResponse)
        #expect(http.statusCode == (range == nil ? 200 : 206))
    }

    private func serve(_ handler: FolderURLSchemeHandler, range: String?, path: String = "clip.bin") async throws -> RecordingSchemeTask {
        var request = URLRequest(url: URL(string: "livewallpaper://wallpaper/\(path)")!)
        request.mainDocumentURL = URL(string: "livewallpaper://wallpaper/index.html?n=\(handler.currentSessionNonce ?? "")")
        if let range {
            request.setValue(range, forHTTPHeaderField: "Range")
        }
        let task = RecordingSchemeTask(request: request)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        handler.webView(WKWebView(frame: .zero, configuration: configuration), start: task)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline, !task.didFinishCalled, task.failedError == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        return task
    }

    private func makeTemporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LWSchemeStream-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private final class RecordingSchemeTask: NSObject, WKURLSchemeTask, @unchecked Sendable {
    let request: URLRequest
    private(set) var receivedResponse: URLResponse?
    private(set) var receivedData: [Data] = []
    private(set) var didFinishCalled = false
    private(set) var failedError: Error?

    init(request: URLRequest) {
        self.request = request
    }

    func didReceive(_ response: URLResponse) { receivedResponse = response }
    func didReceive(_ data: Data) { receivedData.append(data) }
    func didFinish() { didFinishCalled = true }
    func didFailWithError(_ error: Error) { failedError = error }
}
