#if !LITE_BUILD
import AppKit
import AVFoundation
import CoreVideo
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import LiveWallpaperProWPE
import Metal
import QuartzCore
import Testing
import WebKit

@MainActor
@Suite("System wallpaper preparation", .serialized, .timeLimit(.minutes(3)))
struct SystemWallpaperPreparationTests {
    @Test("Abandoned scene bundles are reclaimed without removing other directories")
    func sceneBundleOrphans() throws {
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        let staging = directory.appendingPathComponent(SystemWallpaperLibrary.stagingFileName(itemID: "fixture", ext: "scene", now: now.addingTimeInterval(-90000)))
        let unrelated = directory.appendingPathComponent("unrelated")
        for url in [staging, unrelated] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-90000)], ofItemAtPath: url.path)
        }
        SystemWallpaperLibrary.sweepOrphans(manifest: .empty, videosDirectory: directory, now: now)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test("Live publication, conversion and cancelled updates keep the library consistent")
    func publicationLifecycle() async throws {
        guard #available(macOS 26.0, *) else { return }
        let fixture = try filledScene()
        defer { fixture.cleanup() }
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let liveDependencies = WallpaperExportService.Dependencies.live()
        let dependencies = WallpaperExportService.Dependencies(sharedRoot: directory, resolver: liveDependencies.resolver,
                                                               now: liveDependencies.now, makeThumbnailJPEG: liveDependencies.makeThumbnailJPEG,
                                                               expectedProvider: nil)
        let service = WallpaperExportService(dependencies: dependencies)
        let descriptor = SceneDescriptor(workshopID: fixture.descriptor.workshopID, cacheRelativePath: fixture.descriptor.cacheRelativePath,
                                         entryFile: "scene.json", capabilityTier: .imageOnly, assetStorage: .sourceDirectory)
        let origin = try WPEOrigin(workshopID: descriptor.workshopID, title: "Fixture", originalType: .scene,
                                   sourceFolderBookmark: fixture.root.bookmarkData(options: .withSecurityScope),
                                   cacheRelativePath: nil, previewFileName: nil)
        var options = SystemWallpaperPreparationOptions()
        options.size = CGSize(width: 64, height: 64)
        options.duration = 1
        options.framesPerSecond = 15
        try await service.prepareAndPublish(content: .scene(descriptor), title: "Fixture", id: "fixture", options: options, origin: origin)
        let live = try #require(service.items.first)
        #expect(live.fileName == "fixture.scene")
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Videos/fixture.scene/Assets/scene.json").path))
        options.sceneMode = .videoCopy
        try await service.prepareAndPublish(content: .scene(descriptor), title: "Updated", id: "fixture", options: options, origin: origin)
        let updated = try #require(service.items.first)
        #expect(service.items.count == 1)
        #expect(updated.fileName == "fixture.mov")
        #expect(updated.preparationOptions == options)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("Videos/fixture.scene").path))
        let video = directory.appendingPathComponent("Videos/fixture.mov")
        let previous = try Data(contentsOf: video)
        options.duration = 30
        let task = Task { @MainActor in
            try await service.prepareAndPublish(content: .scene(descriptor), title: "Cancelled", id: "fixture", options: options, origin: origin)
        }
        try await Task.sleep(for: .milliseconds(100))
        service.cancelPreparation()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(service.items.first == updated)
        #expect(try Data(contentsOf: video) == previous)
        #expect(service.preparationProgress == nil)

        let removed = Task { @MainActor in
            try await service.prepareAndPublish(content: .scene(descriptor), title: "Removed", id: "fixture", options: options, origin: origin)
        }
        try await Task.sleep(for: .milliseconds(100))
        try service.remove(itemID: "fixture")
        await #expect(throws: CancellationError.self) { try await removed.value }
        #expect(service.items.isEmpty, "preparation resurrected the removed wallpaper")
        #expect(!FileManager.default.fileExists(atPath: video.path))
    }

    @Test("Legacy scene bundles require preparation instead of selecting a different renderer")
    func legacySceneBundleRequiresPreparation() throws {
        let fixture = try filledScene()
        defer { fixture.cleanup() }
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bundle = directory.appendingPathComponent("legacy.scene")
        try writeLegacyBundle(sourceRoot: fixture.root, descriptor: fixture.descriptor, at: bundle)
        #expect(throws: CocoaError.self) { try SystemWallpaperSceneSource.published(at: bundle) }
    }

    @Test("A capsule whose fragment shader fails to compile loads its dx11fallback program precompiled")
    func capsuleLoadsFallbackProgram() async throws {
        guard #available(macOS 26.0, *) else { return }
        let fixture = try filledScene()
        defer { fixture.cleanup() }
        try Data("void main() {\n    gl_FragColor = undeclared;\n}\n".utf8)
            .write(to: fixture.root.appendingPathComponent("shaders/preparation.frag"))
        let fallback = fixture.engineRoot.appendingPathComponent("assets/shaders/HLSL", isDirectory: true)
        try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        try Data("""
        struct VS_INPUT { float3 a_Position : POSITION; };
        struct VS_OUTPUT { float4 gl_Position : SV_POSITION; };
        cbuffer g_bufDynamic:register(b1) { const float4x4 g_ModelViewProjectionMatrix; }
        VS_OUTPUT main(VS_INPUT IN) {
            VS_OUTPUT OUT;
            OUT.gl_Position = mul(float4(IN.a_Position, 1.0), g_ModelViewProjectionMatrix);
            return OUT;
        }
        """.utf8).write(to: fallback.appendingPathComponent("dx11fallback.vert"))
        try Data("""
        struct PS_OUTPUT { float4 gl_FragColor : SV_TARGET; };
        struct VS_OUTPUT { float4 gl_Position : SV_POSITION; };
        PS_OUTPUT main(VS_OUTPUT IN) {
            PS_OUTPUT OUT;
            OUT.gl_FragColor = float4(0.5, 0, 0, 1);
            return OUT;
        }
        """.utf8).write(to: fallback.appendingPathComponent("dx11fallback.frag"))
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bundle = directory.appendingPathComponent("fallback.scene", isDirectory: true)
        let size = CGSize(width: 64, height: 64)
        let source = try SystemWallpaperSceneBundle.freezeParity(source: SystemWallpaperSceneSource(
            descriptor: fixture.descriptor, provider: WPEDirectorySceneAssetProvider(rootURL: fixture.root),
            projectRoot: fixture.root, mounts: [], engineRoot: fixture.engineRoot
        ))
        try SystemWallpaperSceneBundle.stage(source: source, at: bundle, framesPerSecond: 15, renderSize: size)
        try await SystemWallpaperScenePreparation.prepare(
            source: SystemWallpaperSceneSource.published(at: bundle, shaderPolicy: .compileAllowed),
            size: size, hidingClockCalendar: false
        )
        let shaders = try FileManager.default.contentsOfDirectory(atPath: bundle.appendingPathComponent("Shaders").path)
        #expect(shaders.filter { $0.hasSuffix(".fallback") }.count == 1, "\(shaders)")
        try await SystemWallpaperScenePreparation.prepare(source: SystemWallpaperSceneSource.published(at: bundle),
                                                          size: size, hidingClockCalendar: false)
    }

    @Test("Capsule recovery preserves identity and attempts each content once", .timeLimit(.minutes(1)),
          arguments: [false, true], ["legacy", "translator", "keyFormat", "heartbeat"])
    func legacyCapsuleRepreparation(failShader: Bool, reason: String) async throws {
        guard #available(macOS 26.0, *) else { return }
        let fixture = try filledScene()
        defer { fixture.cleanup() }
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bundle = directory.appendingPathComponent("Videos/legacy.scene", isDirectory: true)
        try writeLegacyBundle(sourceRoot: fixture.root, descriptor: fixture.descriptor, at: bundle)
        if failShader {
            try FileManager.default.removeItem(at: bundle.appendingPathComponent("Assets/shaders/preparation.frag"))
        }
        let configurationURL = bundle.appendingPathComponent("configuration.json")
        if reason != "legacy" {
            var configuration = try JSONDecoder().decode(SystemWallpaperSceneConfiguration.self, from: Data(contentsOf: configurationURL))
            configuration.parity = .init(settings: .init(), textureCompression: true, renderScale: 1, compilerIdentity: "fixture")
            if reason == "translator" {
                configuration.translatorVersion = 0
            }
            if reason == "keyFormat" {
                configuration.keyFormatVersion = nil
            }
            try JSONEncoder().encode(configuration).write(to: configurationURL)
        }
        let originalConfiguration = try Data(contentsOf: configurationURL)
        var options = SystemWallpaperPreparationOptions()
        options.size = CGSize(width: 64, height: 64)
        options.framesPerSecond = 15
        options.duration = 1
        let item = SystemWallpaperManifest.Item(id: "legacy", title: "Saved scene", fileName: "legacy.scene",
                                                thumbnailFileName: "legacy.jpg", addedAt: Date(timeIntervalSince1970: 100),
                                                preparationOptions: options, sourceKey: "original-source-key")
        let original = SystemWallpaperManifest(items: [item],
                                               playbackMode: .stillOnDesktop, selectedItemID: item.id,
                                               displaySelections: ["42": item.id, "43": item.id])
        let manifestURL = directory.appendingPathComponent("manifest.json")
        try JSONEncoder().encode(original).write(to: manifestURL)
        let oldPoster = Data("old poster retained until commit".utf8)
        let posterURL = directory.appendingPathComponent("Videos/legacy.jpg")
        try oldPoster.write(to: posterURL)
        fixture.cleanup()
        let live = WallpaperExportService.Dependencies.live()
        if reason == "heartbeat" {
            let heartbeat = SystemWallpaperHeartbeat(timestamp: Date(), activeChoiceID: item.id,
                                                     playbackFailures: [item.id: "scene.load.failed"])
            try JSONEncoder().encode(heartbeat).write(to: directory.appendingPathComponent("heartbeat.json"))
        }
        let dependencies = WallpaperExportService.Dependencies(sharedRoot: directory, resolver: live.resolver,
                                                               now: live.now, makeThumbnailJPEG: live.makeThumbnailJPEG,
                                                               expectedProvider: nil)
        let service = WallpaperExportService(dependencies: dependencies)
        await service.reprepareLegacySceneCapsules()
        let manifest = try JSONDecoder().decode(SystemWallpaperManifest.self, from: Data(contentsOf: manifestURL))
        #expect(manifest == original, "migration changed saved identity, options, date, source key or per-display selection")
        #expect(service.items == [item])
        #expect(service.preparationProgress == nil)
        if failShader {
            #expect(service.lastError != nil)
            #expect(try Data(contentsOf: configurationURL) == originalConfiguration)
            #expect(try Data(contentsOf: posterURL) == oldPoster)
            #expect(!FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Shaders").path))
        } else {
            #expect(service.lastError == nil)
            let prepared = try SystemWallpaperSceneSource.published(at: bundle)
            #expect(prepared.parityConfiguration != nil)
            try await SystemWallpaperScenePreparation.prepare(source: prepared, size: options.size, hidingClockCalendar: false)
            #expect(try Data(contentsOf: posterURL) != oldPoster)
        }
        let receiptsURL = directory.appendingPathComponent("scene-recovery.json")
        let receipts = try Data(contentsOf: receiptsURL)
        service.clearLastError()
        await service.reprepareLegacySceneCapsules()
        #expect(service.lastError == nil)
        #expect(try Data(contentsOf: receiptsURL) == receipts)
        let relaunched = WallpaperExportService(dependencies: dependencies)
        await relaunched.reprepareLegacySceneCapsules()
        #expect(relaunched.lastError == nil)
        #expect(try Data(contentsOf: receiptsURL) == receipts)
        if failShader {
            try JSONEncoder().encode([item.id: ["legacy-content-digest"]]).write(to: receiptsURL)
            await service.reprepareLegacySceneCapsules()
            #expect(service.lastError != nil)
            #expect(try Data(contentsOf: receiptsURL) == receipts)
        }
    }

    @Test("Publishing under an id again drops its recovery receipt, so the new content can still be recovered")
    func republishingDropsRecoveryReceipt() async throws {
        guard #available(macOS 26.0, *) else { return }
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = SystemWallpaperManifest.Item(id: "legacy", title: "Saved scene", fileName: "legacy.scene",
                                                thumbnailFileName: "legacy.jpg", addedAt: Date(timeIntervalSince1970: 100),
                                                preparationOptions: nil, sourceKey: "original-source-key")
        try JSONEncoder().encode(SystemWallpaperManifest(items: [item], playbackMode: .stillOnDesktop,
                                                         selectedItemID: item.id, displaySelections: [:]))
            .write(to: directory.appendingPathComponent("manifest.json"))
        let receiptsURL = directory.appendingPathComponent("scene-recovery.json")
        try JSONEncoder().encode([item.id: [SystemWallpaperSceneConfiguration.recoveryVersion]]).write(to: receiptsURL)
        let live = WallpaperExportService.Dependencies.live()
        let service = WallpaperExportService(dependencies: .init(sharedRoot: directory, resolver: live.resolver, now: live.now,
                                                                 makeThumbnailJPEG: live.makeThumbnailJPEG, expectedProvider: nil))
        var options = SystemWallpaperPreparationOptions()
        options.size = CGSize(width: 64, height: 64)
        options.containsLiveData = true
        await #expect(throws: (any Error).self) {
            try await service.prepareAndPublish(content: .html(source: .inline("<html></html>"), config: .default),
                                                title: item.title, id: item.id, options: options)
        }
        let receipts = try JSONDecoder().decode([String: Set<String>].self, from: Data(contentsOf: receiptsURL))
        #expect(receipts[item.id] == nil, "the earlier content's receipt still blocks recovery of what replaces it")
    }

    @Test("Cancelling scene preparation drains its render task")
    func cancelRecording() async throws {
        guard #available(macOS 26.0, *) else { return }
        let fixture = try filledScene()
        defer { fixture.cleanup() }
        let directory = try scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = SystemWallpaperSceneSource(descriptor: fixture.descriptor,
                                                provider: WPEDirectorySceneAssetProvider(rootURL: fixture.root), projectRoot: fixture.root,
                                                mounts: [], engineRoot: fixture.engineRoot)
        let task = Task { @MainActor in
            try await SystemWallpaperScenePreparation.record(source: source,
                                                             url: directory.appendingPathComponent("cancelled.mov"), size: CGSize(width: 64, height: 64),
                                                             duration: 30, framesPerSecond: 15, progress: { _ in })
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(FileManager.default.fileExists(atPath: fixture.root.path))
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SystemWallpaperPreparationTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func filledScene() throws -> PreparationSceneFixture {
        let root = try scratch()
        do {
            // These are real model/material/source shaders, compiled through the product helper. No renderer or
            // compiler is replaced, and every recording assertion below reads back the GPU's encoded movie.
            var files = [
                "scene.json": #"{"camera":{"center":"0 0 -1","eye":"0 0 0","up":"0 1 0"},"general":{"orthogonalprojection":{"width":64,"height":64},"bloom":false,"clearenabled":true,"clearcolor":"0 0 0","camerashake":false,"cameraparallax":false},"objects":[{"id":"solid","name":"Artwork","image":"models/preparation.json","origin":"32 32 0","size":"64 64","color":"1 0 0","alpha":1}]}"#,
                "models/preparation.json": #"{"material":"materials/preparation.json"}"#,
                "materials/preparation.json": #"{"passes":[{"shader":"preparation","blending":"normal","cullmode":"nocull","depthtest":"disabled","depthwrite":"disabled"}]}"#,
                "shaders/preparation.vert": """
                uniform mat4 g_ModelViewProjectionMatrix;
                attribute vec3 a_Position;
                void main() {
                    gl_Position = mul(vec4(a_Position, 1.0), g_ModelViewProjectionMatrix);
                }
                """,
                "shaders/preparation.frag": """
                uniform vec4 g_Color4;
                void main() {
                    gl_FragColor = g_Color4;
                }
                """,
            ]
            // Product bloom quality also prewarms the enabled branch while this scene authors bloom=false.
            // Supply legal passthrough utility programs for that unused branch. These tests assert bloom-off
            // scene/movie output, not the appearance or correctness of the bloom algorithm.
            for utility in ["downsample_quarter_bloom", "downsample_eighth_blur_v", "blur_h_bloom", "combine_ldr"] {
                files["materials/util/\(utility).json"] = #"{"passes":[{"shader":"preparation-prewarm","blending":"normal","cullmode":"nocull","depthtest":"disabled","depthwrite":"disabled"}]}"#
            }
            files["shaders/preparation-prewarm.vert"] = """
            attribute vec3 a_Position;
            attribute vec2 a_TexCoord;
            varying vec2 v_TexCoord;
            void main() {
                gl_Position = vec4(a_Position, 1.0);
                v_TexCoord = a_TexCoord;
            }
            """
            files["shaders/preparation-prewarm.frag"] = """
            uniform sampler2D g_Texture0;
            varying vec2 v_TexCoord;
            void main() {
                gl_FragColor = texSample2D(g_Texture0, v_TexCoord);
            }
            """
            for (path, text) in files {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            // Use the existing, complete WPE baseclasses fixture for the actual SceneScript engine.
            let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            let baseClasses = repository.appendingPathComponent("Packages/LiveWallpaperProWPE/Tests/Fixtures/ParityScript/baseclasses.js")
            let script = root.appendingPathComponent("engine/assets/scripts/jsclasses/baseclasses.js")
            try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: baseClasses, to: script)
            return PreparationSceneFixture(root: root,
                                           descriptor: SceneDescriptor(workshopID: UUID().uuidString, cacheRelativePath: "wpe-cache/test",
                                                                       entryFile: "scene.json", capabilityTier: .imageOnly))
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private func writeLegacyBundle(sourceRoot: URL, descriptor: SceneDescriptor, at bundle: URL) throws {
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: sourceRoot, to: bundle.appendingPathComponent("Assets", isDirectory: true))
        // Construct the historical on-disk format directly; the current publication API correctly rejects it.
        let configuration = SystemWallpaperSceneConfiguration(descriptor: descriptor, dependencies: [], hasEngineAssets: false,
                                                              framesPerSecond: 15, renderSize: CGSize(width: 64, height: 64))
        try JSONEncoder().encode(configuration).write(to: bundle.appendingPathComponent("configuration.json"))
    }
}

private struct PreparationSceneFixture {
    let root: URL
    /// The script engine reads baseclasses.js from the engine assets only.
    var engineRoot: URL {
        root.appendingPathComponent("engine")
    }

    let descriptor: SceneDescriptor

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}
#endif
