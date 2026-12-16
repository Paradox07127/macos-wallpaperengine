#if !LITE_BUILD && DEBUG
import CryptoKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import XCTest

final class WPEParityFramePlanProbeSnapshotTests: XCTestCase {
    private struct Snapshot: Equatable, CustomStringConvertible {
        let probes: Int
        let mipRequested: Bool
        let digest: String

        var description: String {
            "Snapshot(probes: \(probes), mipRequested: \(mipRequested), digest: \"\(digest)\")"
        }
    }

    func testScene2955378002ProbesTheSameFramesAndMipRequest() async throws {
        try await assertWorkshop("2955378002", Snapshot(
            probes: 28, mipRequested: false, digest: "6102bad40949ded0721d59985980e708109c26faeabaa769aa725443460a49bd"
        ))
    }

    func testCaptureScene3815666789ProbesTheSameFramesAndMipRequest() async throws {
        try await assertCapture("3815666789", Snapshot(
            probes: 8, mipRequested: false, digest: "4deff00b0964d5ec125c3ab15041ea51d7a1e207b3d601a4328a294c5ab84d8b"
        ))
    }

    private func assertCapture(_ id: String, _ expected: Snapshot) async throws {
        let root = try WPEParityExternalFixtures.directory("WPE_HLSL_CAPTURE_DIR")
        let wpeAssets = try WPEParityExternalFixtures.engineAssets()
        let directory = root.appending(path: "scene-sources/\(id)")
        let document = try WPESceneDocumentParser.parse(
            data: Data(contentsOf: directory.appending(path: "scene.json")), userValues: [:]
        )
        let assets = WPEParityProgramAssets(sceneDirectory: directory, assetRoots: [wpeAssets])
        let plan = try WPEParityFramePlan(document: document, assets: assets,
                                          settings: WPEParityProgramSettings(bloom: true, hdrPostProcessing: true, msaaSampleCount: 2),
                                          width: 1920, height: 1080)
        let scratch = FileManager.default.temporaryDirectory.appending(path: "probe-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let compiler = try WPEParityExternalFixtures.compiler(at: scratch.appending(path: "shaderc"))
        let store = WPEParityShaderStore(compiler: compiler,
                                         diskCache: WPEParityShaderDiskCache(cachesURL: scratch.appending(path: "shaders")))
        let shaders = WPEParityFrameShaderSource(store: store, compilerIdentity: compiler.compilerIdentity,
                                                 bindingABIVersion: 1)
        let actual = try await Self.snapshot(plan, shaders: shaders)
        XCTAssertEqual(actual, expected, "capture scene \(id)")
    }

    private func assertWorkshop(_ id: String, _ expected: Snapshot) async throws {
        let (folder, workshopAssets) = try WPEParityExternalFixtures.workshop(id)
        let projectRoot = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "project.json")))
            as? [String: Any] ?? [:]
        let entry = projectRoot["file"] as? String ?? "scene.json"
        let schema = try? WallpaperEngineProjectPropertySchema.read(from: folder, includeSchemeColor: true)
        let values = schema?.effectiveValues(overrides: [:]) ?? [:]
        var assets = workshopAssets
        assets.userValues = values
        let data = try XCTUnwrap(assets.data(entry), "entry \(entry) unreadable")
        let repaired = schema.map { WPESceneParallaxBindingInference.applying(to: data, schema: $0) } ?? data
        let document = try WPESceneDocumentParser.parse(data: repaired, userValues: values)
        let settings = WPEParityProgramSettings(bloom: true, hdrPostProcessing: true, msaaSampleCount: 1,
                                                mipMappedFrameBufferEnabled: true)
        let plan = try WPEParityFramePlan(document: document, assets: assets, settings: settings,
                                          width: 1920, height: 1080)
        let cache = FileManager.default.temporaryDirectory.appending(path: "wpe-parity-workshop-\(id)",
                                                                     directoryHint: .isDirectory)
        let compiler = try WPEParityExternalFixtures.compiler(at: cache.appending(path: "shaderc"))
        let store = WPEParityShaderStore(compiler: compiler,
                                         diskCache: WPEParityShaderDiskCache(cachesURL: cache.appending(path: "shaders")))
        let shaders = WPEParityFrameShaderSource(store: store, compilerIdentity: compiler.compilerIdentity,
                                                 bindingABIVersion: 1)
        let actual = try await Self.snapshot(plan, shaders: shaders)
        XCTAssertEqual(actual, expected, "workshop scene \(id)")
    }

    private static func snapshot(_ plan: WPEParityFramePlan, shaders: WPEParityFrameShaderSource) async throws -> Snapshot {
        let artifacts = await withTaskGroup(
            of: (WPEHLSLProgram, Result<WPEParityShaderArtifact, WPEParityFrameSkip>).self
        ) { group in
            for program in plan.loadPrograms {
                group.addTask {
                    do {
                        return try await (program.hlsl, .success(shaders.artifact(for: program)))
                    } catch {
                        return (program.hlsl, .failure(.noShader("\(program.shader): \(error)")))
                    }
                }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
        let probes = try plan.probeFrames()
        let mipRequested = plan.requestsMipMappedFrameBuffer(in: probes, artifacts: artifacts)
        var digest = SHA256()
        var memo: [AnyHashable: String] = [:]
        var programs: [WPEHLSLProgram: String] = [:]
        func cached(_ value: some Hashable) -> String {
            if let text = memo[AnyHashable(value)] {
                return text
            }
            let text = describe(value)
            memo[AnyHashable(value)] = text
            return text
        }
        for probe in probes {
            var lines = ["probe"]
            lines += probe.frame.operations.map { cached($0) }
            lines += probe.frame.resources.map { cached($0) }
            lines += probe.frame.draws.sorted { $0.key < $1.key }.map { "\($0.key)=\(cached($0.value))" }
            lines.append(describe(probe.frame.samplers))
            lines.append(describe(probe.frame.owners))
            lines.append(describe(probe.frame.particleBlocks))
            lines.append(describe(probe.frame.logicalSizes))
            lines += probe.programs.sorted { $0.key < $1.key }.map { index, program in
                let text = programs[program.hlsl] ?? {
                    let stages = [program.hlsl.vertex, program.hlsl.geometry, program.hlsl.fragment]
                        .map { $0.map { Data(SHA256.hash(data: Data($0))).base64EncodedString() } ?? "-" }
                    return ([program.shader, program.dxsKey()] + stages).joined(separator: "|")
                }()
                programs[program.hlsl] = text
                return "program \(index)=\(text)"
            }
            lines += probe.skipped.sorted { $0.key < $1.key }.map { "skip \($0.key)=\($0.value)" }
            digest.update(data: Data(lines.joined(separator: "\n").utf8))
        }
        let hex = digest.finalize().map { String(format: "%02x", $0) }.joined()
        return Snapshot(probes: probes.count, mipRequested: mipRequested, digest: hex)
    }

    private static func describe(_ value: Any) -> String {
        if let bytes = value as? [UInt8] {
            return "bytes:" + Data(SHA256.hash(data: Data(bytes))).base64EncodedString()
        }
        let mirror = Mirror(reflecting: value)
        switch mirror.displayStyle {
        case .dictionary?:
            let entries = mirror.children.map { child -> String in
                let pair = Array(Mirror(reflecting: child.value).children)
                return describe(pair[0].value) + ":" + describe(pair[1].value)
            }
            return "[" + entries.sorted().joined(separator: ",") + "]"
        case .set?:
            return "{" + mirror.children.map { describe($0.value) }.sorted().joined(separator: ",") + "}"
        case .optional?:
            return mirror.children.first.map { describe($0.value) } ?? "nil"
        default:
            guard !mirror.children.isEmpty else { return String(describing: value) }
            return "\(mirror.subjectType)(" + mirror.children.map { "\($0.label ?? ""):\(describe($0.value))" }
                .joined(separator: ",") + ")"
        }
    }
}
#endif
