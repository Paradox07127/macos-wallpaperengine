import Foundation
import LiveWallpaperCore
import os

/// WPE's file lookup for one wallpaper: the wallpaper first, then each WPE `assets` root in order. The 2.8.42
/// capture manifest lists every stage's own root (the wallpaper's `shaders/` for workshop effects) ahead of
/// `wpeassets/shaders`, and includes resolve through that same list.
public struct WPEParityProgramAssets: WPEShaderSourceProviding {
    public indirect enum Source: Sendable {
        case directory(URL)
        /// Files the caller reads by relative path, such as entries of a `scene.pkg`; the URL is the directory
        /// the lookup stands for (the folder holding the package).
        case lookup(URL, @Sendable (String) -> Data?)
        /// The engine's own `assets` files; `engineData(_:)` reads only these, so wallpaper content cannot replace them.
        case engine(Source)

        var root: URL {
            switch self {
            case let .directory(url), let .lookup(url, _): url
            case let .engine(source): source.root
            }
        }

        func data(_ path: String) -> Data? {
            switch self {
            case let .directory(root):
                let url = root.appendingPathComponent(path)
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                      !isDirectory.boolValue else { return nil }
                return try? Data(contentsOf: url, options: .mappedIfSafe)
            case let .lookup(_, read):
                return read(path)
            case let .engine(source):
                return source.data(path)
            }
        }
    }

    struct ShaderDeclarations: Sendable {
        /// Per stage; geometry only when `shaders/<name>.geom` exists.
        let uniforms: [WPEHLSLStage: [String: WPEParityMaterialUniform]]
        let annotations: WPEShaderAnnotationCombos
    }

    /// Searched in order; the first source that has a file wins.
    public let sources: [Source]
    /// The load's effective user property values; material-file `{"user": K, "value": V}` constants take `[K]`.
    public var userValues: [String: WallpaperEngineProjectPropertyValue] = [:]

    /// Keyed by shader name; a wallpaper's shader files do not change while its assets live.
    private let declarations = OSAllocatedUnfairLock(initialState: [String: ShaderDeclarations]())
    /// Keyed by path; a `nil` value records a missing or unparsable file.
    private let parsedJSON = OSAllocatedUnfairLock(initialState: [String: WPESceneJSONValue?]())
    /// Keyed by texture name; a nil value records a missing file or a render-target name.
    private let textureHeaders = OSAllocatedUnfairLock(initialState: [String: WPEParityProgramTextureHeader?]())
    /// Keyed by shader name.
    private let expanded = OSAllocatedUnfairLock(
        initialState: [String: (names: WPEHLSLProgramSources, vertex: String, geometry: String?, fragment: String)]()
    )
    /// A stored failure rethrows the rewrite's own error.
    private let rewrites = OSAllocatedUnfairLock(initialState: [RewriteKey: Result<WPEHLSLProgram, any Error>]())
    private let declaredSlots = OSAllocatedUnfairLock(initialState: [RewriteKey: Set<Int32>]())

    private struct RewriteKey: Hashable {
        let shader: String
        let defines: [WPEShaderDefine]
    }

    public var roots: [URL] {
        sources.map(\.root)
    }

    public init(sources: [Source]) {
        self.sources = sources
    }

    public init(sceneDirectory: URL, assetRoots: [URL]) {
        self.init(sources: [.directory(sceneDirectory)] + assetRoots.map { .engine(.directory($0)) })
    }

    public func data(_ path: String) -> Data? {
        for source in sources {
            if let data = source.data(path) {
                return data
            }
        }
        return nil
    }

    public func engineData(_ path: String) -> Data? {
        for case let .engine(source) in sources {
            if let data = source.data(path) {
                return data
            }
        }
        return nil
    }

    public func json(_ path: String) -> WPESceneJSONValue? {
        Self.memoized(parsedJSON, key: path) {
            if let data = data(path), let object = try? JSONSerialization.jsonObject(with: data) {
                WPESceneJSONValue(jsonValue: object)
            } else {
                nil
            }
        }
    }

    func memoizedTextureHeader(_ name: String,
                               _ read: () -> WPEParityProgramTextureHeader?) -> WPEParityProgramTextureHeader? {
        Self.memoized(textureHeaders, key: name, compute: read)
    }

    public func shaderSource(named name: String) -> [UInt8]? {
        data(name).map(Array.init)
    }

    func shaderDeclarations(_ shader: String) -> ShaderDeclarations {
        Self.memoized(declarations, key: shader) {
            let sources = expandedSources(shader)
            var stages: [WPEHLSLStage: String] = [.vertex: sources.vertex, .fragment: sources.fragment]
            stages[.geometry] = sources.geometry
            return ShaderDeclarations(
                uniforms: stages.mapValues(WPEParityProgramConstants.uniforms),
                annotations: WPEShaderAnnotationCombos(vertexSource: sources.vertex, fragmentSource: sources.fragment)
            )
        }
    }

    func expandedSources(_ shader: String)
        -> (names: WPEHLSLProgramSources, vertex: String, geometry: String?, fragment: String) {
        Self.memoized(expanded, key: shader) {
            WPEParityProgramResolver.expandedSources(shader: shader, sources: self)
        }
    }

    /// `defines` is the full define list the rewrite consumes; `rewrite` runs on a miss (see `memoized`).
    func rewritten(_ shader: String, defines: [WPEShaderDefine],
                   _ rewrite: () throws -> WPEHLSLProgram) throws -> WPEHLSLProgram {
        try Self.memoized(rewrites, key: RewriteKey(shader: shader, defines: defines)) {
            Result(catching: rewrite)
        }.get()
    }

    /// `defines` is the full define list the program compiles with; `scan` runs on a miss (see `memoized`).
    func declaredSamplerSlots(_ shader: String, defines: [WPEShaderDefine], _ scan: () -> Set<Int32>) -> Set<Int32> {
        Self.memoized(declaredSlots, key: RewriteKey(shader: shader, defines: defines), compute: scan)
    }

    /// `compute` runs outside the lock, so concurrent misses on one key may each run it; the first stored result wins.
    private static func memoized<Key: Hashable & Sendable, Value: Sendable>(
        _ lock: OSAllocatedUnfairLock<[Key: Value]>, key: Key, compute: () -> Value
    ) -> Value {
        if let stored = lock.withLock({ $0[key] }) {
            return stored
        }
        let computed = compute()
        return lock.withLock { memo in
            let first = memo[key] ?? computed
            memo[key] = first
            return first
        }
    }
}
