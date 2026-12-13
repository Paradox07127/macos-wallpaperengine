import CoreGraphics
import Foundation
import ImageIO
import LiveWallpaperCore
import Testing
import UniformTypeIdentifiers
@testable import LiveWallpaper

@Suite("WallpaperEngineImportService") @MainActor
struct WallpaperEngineImportServiceTests {
    @Test("Packaged web imports with source-folder metadata and its index entry")
    func packagedWebImportsInPlaceWithoutExtraction() async throws {
        let fixture = try makeFixture(type: .web, entryFile: "index.html", pkgEntries: [
            PackageEntrySpec("index.html", Array("<html><body>hi</body></html>".utf8)),
            PackageEntrySpec("app.js", Array("console.log(1)".utf8))
        ])
        defer { fixture.cleanup() }

        let result = try await fixture.service.importProject(folder: fixture.folderURL)

        guard case .ready(let content, let origin) = result else {
            Issue.record("Expected .ready, got \(result)")
            return
        }
        guard case .html(let source, let config) = content else {
            Issue.record("Expected .html content, got \(content)")
            return
        }
        guard case .folder(_, let indexFileName) = source else {
            Issue.record("Expected .folder source, got \(source)")
            return
        }
        #expect(indexFileName == "index.html")
        #expect(config.physicalPixelLayout)
        #expect(origin.cacheRelativePath == nil)
        #expect(origin.resourceLocation == .sourceFolder)
        #expect(origin.entryFile == "index.html")
    }

    @Test("Packaged video keeps its package entry and source-folder metadata")
    func packagedVideoImportsInPlaceWithoutExtraction() async throws {
        let fixture = try makeFixture(type: .video, entryFile: "video.mp4", pkgEntries: [
            PackageEntrySpec("video.mp4", [0x01, 0x02, 0x03])
        ])
        defer { fixture.cleanup() }

        let result = try await fixture.service.importProject(folder: fixture.folderURL)

        guard case .ready(let content, let origin) = result else {
            Issue.record("Expected .ready, got \(result)")
            return
        }
        #expect(content.packageVideoEntryName == "video.mp4")
        #expect(origin.cacheRelativePath == nil)
        #expect(origin.resourceLocation == .sourceFolder)
        #expect(origin.entryFile == "video.mp4")
    }

    @Test("Cancelling a packaged import surfaces cancellation, not an invalid package", arguments: [WPEType.video, .web])
    func cancelledPackagedImportThrowsCancellation(type: WPEType) async throws {
        let entryFile = type == .video ? "video.mp4" : "index.html"
        let fixture = try makeFixture(type: type, entryFile: entryFile, pkgEntries: [PackageEntrySpec(entryFile, [0x01])])
        defer { fixture.cleanup() }

        // Inherits the main actor, so it cannot start before the cancel below.
        let task = Task { try await fixture.service.importProject(folder: fixture.folderURL) }
        task.cancel()

        await #expect(throws: CancellationError.self, "a cancelled import was reported as a package missing its entry") {
            _ = try await task.value
        }
    }

    @Test("Packaged scene imports with packageSource storage")
    func packagedSceneImportsInPlaceWithoutExtraction() async throws {
        let pngBytes = try makeFixturePNG(width: 4, height: 4)
        let sceneJSON = """
        {
            "camera": { "center": "0 0 0" },
            "general": {
                "orthogonalprojection": { "width": 1920, "height": 1080, "auto": true }
            },
            "objects": [{
                "id": "layer1",
                "name": "Layer 1",
                "type": "image",
                "image": "materials/layer1.png",
                "origin": "0.5 0.5 0",
                "scale": "1 1 1",
                "alpha": 1.0,
                "blendmode": "normal"
            }]
        }
        """
        let fixture = try makeFixture(
            type: .scene,
            entryFile: "scene.json",
            pkgEntries: [
                PackageEntrySpec("scene.json", Array(sceneJSON.utf8)),
                PackageEntrySpec("materials/layer1.png", Array(pngBytes))
            ]
        )
        defer { fixture.cleanup() }

        let result = try await fixture.service.importProject(folder: fixture.folderURL)
        guard case .ready(.scene(let descriptor), _) = result else {
            Issue.record("Expected .ready scene, got \(result)")
            return
        }
        #expect(descriptor.assetStorage == .packageSource(fileName: "scene.pkg"))
        #expect(descriptor.capabilityTier == .imageOnly)
    }

    @Test(
        "Packaged scene reads the package named after the project file, else scene.pkg",
        arguments: [
            ("ricepod.json", "ricepod.pkg"),
            ("scene.json", "scene.pkg"),
            ("ricepod.json", "scene.pkg"),
        ]
    )
    func packagedSceneUsesProjectFileStemPackage(entryFile: String, packageFileName: String) async throws {
        let pngBytes = try makeFixturePNG(width: 4, height: 4)
        let sceneJSON = """
        {
            "camera": { "center": "0 0 0" },
            "general": { "orthogonalprojection": { "width": 1920, "height": 1080 } },
            "objects": [{ "id": "layer1", "name": "Layer 1", "type": "image", "image": "materials/layer1.png" }]
        }
        """
        let fixture = try makeFixture(
            type: .scene,
            entryFile: entryFile,
            pkgEntries: [
                PackageEntrySpec(entryFile, Array(sceneJSON.utf8)),
                PackageEntrySpec("materials/layer1.png", Array(pngBytes)),
            ],
            packageFileName: packageFileName
        )
        defer { fixture.cleanup() }

        let result = try await fixture.service.importProject(folder: fixture.folderURL)
        guard case let .ready(.scene(descriptor), _) = result else {
            Issue.record("Expected .ready scene, got \(result)")
            return
        }
        #expect(descriptor.assetStorage == .packageSource(fileName: packageFileName))
        #expect(descriptor.entryFile == entryFile)
    }

    // MARK: - Dependency awareness

    @Test("Scene with declared workshop dependencies missing from cache surfaces as unsupported with the missing IDs")
    func sceneWithMissingDependenciesIsUnsupported() async throws {
        let manifest = """
        {
            "workshopid": "deps-missing",
            "title": "Composed Scene",
            "type": "scene",
            "file": "scene.json",
            "preview": "preview.gif",
            "dependencies": ["123456789012", "987654321098"]
        }
        """
        let fixture = try makeFixture(
            type: .scene,
            entryFile: "scene.json",
            pkgEntries: nil,
            manifestOverride: manifest,
            workshopIDOverride: "deps-missing"
        )
        defer { fixture.cleanup() }

        let result = try await fixture.service.importProject(folder: fixture.folderURL)

        guard case .unsupported(let origin) = result else {
            Issue.record("Expected .unsupported, got \(result)")
            return
        }
        #expect(origin.missingDependencyIDs == ["123456789012", "987654321098"])
        #expect(origin.cacheRelativePath == nil)
        #expect(origin.resourceLocation == .unsupported)
    }

    @Test("Legacy WPEOrigin plist without dependency metadata decodes lossily")
    func legacyOriginWithoutDependencyMetadataMigrates() throws {
        let origin = WPEOrigin(
            workshopID: "legacy",
            title: "Legacy",
            originalType: .scene,
            sourceFolderBookmark: Data([0xAA]),
            cacheRelativePath: "wpe-cache/legacy",
            previewFileName: nil,
            entryFile: "scene.json",
            resourceLocation: .cache
        )
        let encoded = try JSONEncoder().encode(origin)
        var dict = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        dict.removeValue(forKey: "dependencyWorkshopIDs")
        dict.removeValue(forKey: "missingDependencyIDs")
        dict.removeValue(forKey: "requiresWindowsPlugin")
        let stripped = try JSONSerialization.data(withJSONObject: dict, options: .sortedKeys)

        let decoded = try JSONDecoder().decode(WPEOrigin.self, from: stripped)

        #expect(decoded.dependencyWorkshopIDs.isEmpty)
        #expect(decoded.missingDependencyIDs.isEmpty)
        #expect(decoded.requiresWindowsPlugin == false)
        #expect(decoded.workshopID == "legacy")
    }

    @Test("Scene with bin/*.dll plugin is rejected as requires-windows-plugin before extraction")
    func sceneWithWindowsPluginIsRejectedEarly() async throws {
        let fixture = try makeFixture(
            type: .scene,
            entryFile: "scene.json",
            pkgEntries: [
                PackageEntrySpec("scene.json", Array("{}".utf8))
            ]
        )
        defer { fixture.cleanup() }

        let binDir = fixture.folderURL.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try Data([0x4D, 0x5A]).write(to: binDir.appendingPathComponent("plugin.dll"))

        let result = try await fixture.service.importProject(folder: fixture.folderURL)

        guard case .unsupported(let origin) = result else {
            Issue.record("Expected .unsupported, got \(result)")
            return
        }
        #expect(origin.requiresWindowsPlugin)
        #expect(origin.cacheRelativePath == nil)
    }

    @Test("Cached content resolver rebuilds packaged video without source folder access")
    func cachedContentResolverRebuildsPackagedVideoWithoutSourceFolderAccess() throws {
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: rootURL) }
        let appSupportRoot = rootURL.appendingPathComponent("ApplicationSupport/LiveWallpaper", isDirectory: true)
        let cacheURL = appSupportRoot.appendingPathComponent("wpe-cache/resolve-video", isDirectory: true)
        try fileManager.createDirectory(at: cacheURL, withIntermediateDirectories: true)
        let videoURL = cacheURL.appendingPathComponent("video.mp4")
        try Data([0x00, 0x01]).write(to: videoURL)

        let origin = WPEOrigin(
            workshopID: "resolve-video",
            title: "Cached Video",
            originalType: .video,
            sourceFolderBookmark: Data("missing-source".utf8),
            cacheRelativePath: "wpe-cache/resolve-video",
            previewFileName: nil,
            entryFile: "video.mp4",
            resourceLocation: .cache
        )
        let resolver = WPECachedContentResolver(
            applicationSupportRootURL: appSupportRoot,
            makeBookmark: { url in Data(url.path.utf8) }
        )

        let content = resolver.content(for: origin)

        guard case .video(let bookmarkData, let packageEntryName) = content else {
            Issue.record("Expected cached video content, got \(String(describing: content))")
            return
        }
        #expect(bookmarkData == Data(videoURL.path.utf8))
        #expect(packageEntryName == nil)
    }

    @Test("Source-folder content makes one bookmark per source folder, entry file and kind")
    func sourceFolderContentReusesCreatedBookmarks() async throws {
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: rootURL) }
        func videoOrigin(folder name: String, entryFiles: [String]) throws -> WPEOrigin {
            let folder = rootURL.appendingPathComponent(name, isDirectory: true)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            for entryFile in entryFiles {
                try Data([0x00]).write(to: folder.appendingPathComponent(entryFile))
            }
            return try WPEOrigin(
                workshopID: name, title: name, originalType: .video,
                sourceFolderBookmark: folder.bookmarkData(),
                cacheRelativePath: nil, previewFileName: nil, entryFile: entryFiles[0], resourceLocation: .sourceFolder
            )
        }
        let first = try videoOrigin(folder: "first", entryFiles: ["video.mp4", "other.mp4"])
        let second = try videoOrigin(folder: "second", entryFiles: ["video.mp4"])
        let otherEntry = WPEOrigin(
            workshopID: "first", title: "first", originalType: .video,
            sourceFolderBookmark: first.sourceFolderBookmark,
            cacheRelativePath: nil, previewFileName: nil, entryFile: "other.mp4", resourceLocation: .sourceFolder
        )
        let made = MadeBookmarks()
        let resolver = WPECachedContentResolver(makeBookmark: { url in
            made.urls.append(url)
            return Data(url.path.utf8)
        })

        for _ in 0 ..< 3 {
            guard case let .video(bookmarkData, packageEntryName) = resolver.content(for: first) else {
                Issue.record("Expected source-folder video content")
                return
            }
            #expect(bookmarkData == made.urls.first.map { Data($0.path.utf8) })
            #expect(packageEntryName == nil)
        }
        #expect(made.urls.count == 1, "each resolve of one origin made a new bookmark")
        _ = resolver.content(for: second)
        #expect(made.urls.count == 2, "a second source folder reused the first one's bookmark")
        _ = resolver.content(for: otherEntry)
        try #require(made.urls.count == 3, "another entry file in the same folder reused the first entry's bookmark")

        async let poster = WPECachedContentResolver.previewVideo(for: first)
        async let details = WPECachedContentResolver.previewVideo(for: otherEntry)
        let previews = await (poster, details)
        #expect(previews.0 == .video(bookmarkData: Data(made.urls[0].path.utf8)))
        #expect(previews.1 == .video(bookmarkData: Data(made.urls[2].path.utf8)))
        try fileManager.removeItem(at: made.urls[0])
        #expect(await WPECachedContentResolver.previewVideo(for: first) == nil)
    }

    @Test("A preview request cancelled while it resolves gets no content")
    func cancelledPreviewVideoGetsNothing() async throws {
        let fileManager = FileManager.default
        let folder = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: folder) }
        try Data([0x00]).write(to: folder.appendingPathComponent("video.mp4"))
        let origin = try WPEOrigin(
            workshopID: "cancelled-preview", title: "Cancelled", originalType: .video,
            sourceFolderBookmark: folder.bookmarkData(),
            cacheRelativePath: nil, previewFileName: nil, entryFile: "video.mp4", resourceLocation: .sourceFolder
        )

        let request = Task { await WPECachedContentResolver.previewVideo(for: origin) }
        // Lets the request start and suspend on its lookup before it is cancelled.
        await Task.yield()
        request.cancel()

        #expect(await request.value == nil, "a request cancelled mid-lookup still received content")
    }

    private func makeFixture(
        type: WPEType,
        entryFile: String,
        pkgEntries: [PackageEntrySpec]?,
        manifestOverride: String? = nil,
        workshopIDOverride: String? = nil,
        prefilledSiblingWorkshopIDs: [String] = [],
        packageFileName: String = "scene.pkg"
    ) throws -> ImportFixture {
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folderURL = rootURL.appendingPathComponent("workshop", isDirectory: true)
        try fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let workshopID = workshopIDOverride ?? "3351072238"
        let manifest = manifestOverride ?? """
        {
            "workshopid": "\(workshopID)",
            "title": "Synthetic Wallpaper",
            "type": "\(type.rawValue)",
            "file": "\(entryFile)",
            "preview": "preview.gif"
        }
        """
        try Data(manifest.utf8).write(to: folderURL.appendingPathComponent("project.json"))
        try Data([0x47, 0x49, 0x46]).write(to: folderURL.appendingPathComponent("preview.gif"))

        for depID in prefilledSiblingWorkshopIDs {
            let depDir = folderURL.deletingLastPathComponent()
                .appendingPathComponent(depID, isDirectory: true)
            try fileManager.createDirectory(at: depDir, withIntermediateDirectories: true)
            // A sibling counts as present only when it carries project.json.
            try Data(#"{"title":"dep"}"#.utf8).write(to: depDir.appendingPathComponent("project.json"))
        }

        if let pkgEntries {
            try makePackage(entries: pkgEntries).write(to: folderURL.appendingPathComponent(packageFileName))
        }

        let service = WallpaperEngineImportService(
            validateVideo: { _ in },
            makeBookmark: { url in Data(url.path.utf8) }
        )
        return ImportFixture(
            rootURL: rootURL,
            folderURL: folderURL,
            workshopID: workshopID,
            service: service
        )
    }

    private func makeFixturePNG(width: Int, height: Int) throws -> Data {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "fixture", code: -1)
        }
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw NSError(domain: "fixture", code: -2)
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "fixture", code: -3)
        }
        CGImageDestinationAddImage(dest, image, nil)
        if !CGImageDestinationFinalize(dest) {
            throw NSError(domain: "fixture", code: -4)
        }
        return mutableData as Data
    }

    private func makePackage(entries: [PackageEntrySpec]) -> Data {
        var payload = Data()
        var resolvedEntries: [(name: String, offset: UInt32, size: UInt32)] = []

        for entry in entries {
            let offset = UInt32(payload.count)
            let size = UInt32(entry.bytes.count)
            resolvedEntries.append((entry.name, offset, size))
            payload.append(contentsOf: entry.bytes)
        }

        var data = Data()
        let magicBytes = Array("PKGV0022".utf8)
        appendU32(UInt32(magicBytes.count), to: &data)
        data.append(contentsOf: magicBytes)
        appendU32(UInt32(resolvedEntries.count), to: &data)

        for entry in resolvedEntries {
            let nameBytes = Array(entry.name.utf8)
            appendU32(UInt32(nameBytes.count), to: &data)
            data.append(contentsOf: nameBytes)
            appendU32(entry.offset, to: &data)
            appendU32(entry.size, to: &data)
        }

        data.append(payload)
        return data
    }

    private func appendU32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 24) & 0xff))
    }
}

private struct ImportFixture {
    let rootURL: URL
    let folderURL: URL
    let workshopID: String
    let service: WallpaperEngineImportService

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private struct PackageEntrySpec: Sendable {
    let name: String
    let bytes: [UInt8]

    init(_ name: String, _ bytes: [UInt8]) {
        self.name = name
        self.bytes = bytes
    }
}

@MainActor
private final class MadeBookmarks {
    var urls: [URL] = []
}
