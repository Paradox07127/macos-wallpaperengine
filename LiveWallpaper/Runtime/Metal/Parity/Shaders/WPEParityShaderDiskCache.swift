#if !LITE_BUILD
import Foundation
import LiveWallpaperProWPE

actor WPEParityShaderDiskCache {
    static let shared = WPEParityShaderDiskCache()

    nonisolated static var defaultRootURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(cacheDirectory, isDirectory: true)
    }

    private static let cacheDirectory = "wpe-parity-shaders/v1"
    private static let stageInName = "vertex-stage-in.metallib"
    private let rootURL: URL
    private let readOnly: Bool
    /// A capsule must persist its own outputs rather than only joining another cache owner's compilation.
    nonisolated let usesSharedInFlight: Bool
    private let sizeBudget: Int
    /// Entry directory name → last access and bytes on disk; nil until the first write scans the root.
    /// Entries another process adds after that scan stay uncounted until the next launch.
    private var index: [String: (accessedAt: Date, bytes: Int)]?
    private var indexedBytes = 0

    init(cachesURL: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0],
         sizeBudget: Int = 64 * 1024 * 1024) {
        rootURL = cachesURL.appendingPathComponent(Self.cacheDirectory, isDirectory: true)
        self.sizeBudget = max(0, sizeBudget)
        readOnly = false
        usesSharedInFlight = true
    }

    /// An immutable published capsule uses its exact Shaders directory, without the app cache suffix.
    init(rootURL: URL, readOnly: Bool = false, sizeBudget: Int = 64 * 1024 * 1024) {
        self.rootURL = rootURL
        self.readOnly = readOnly
        usesSharedInFlight = false
        self.sizeBudget = max(0, sizeBudget)
    }

    func read(_ key: WPEParityShaderKey, readOnly requestedReadOnly: Bool = false) -> WPEParityCompiledStages? {
        read(rawKey: key.rawValue, readOnly: requestedReadOnly)
    }

    func writeFallback(_ substitute: WPEParityShaderKey, for key: WPEParityShaderKey) {
        guard !readOnly, !usesSharedInFlight else { return }
        try? Data(substitute.rawValue.utf8).write(to: fallbackURL(key.rawValue), options: .atomic)
    }

    func readFallback(for key: WPEParityShaderKey) -> WPEParityCompiledStages? {
        var rawKey = key.rawValue
        for _ in 0 ..< 2 {
            guard let data = try? Data(contentsOf: fallbackURL(rawKey)),
                  let substitute = String(data: data, encoding: .utf8),
                  substitute.count == 64, substitute.allSatisfy(\.isHexDigit) else { return nil }
            if let compiled = read(rawKey: substitute, readOnly: true) {
                return compiled
            }
            rawKey = substitute
        }
        return nil
    }

    private func read(rawKey: String, readOnly requestedReadOnly: Bool) -> WPEParityCompiledStages? {
        let canMutate = !readOnly && !requestedReadOnly
        let directory = rootURL.appendingPathComponent(rawKey, isDirectory: true)
        do {
            let manifest = try JSONDecoder().decode(WPEParityShaderCacheManifest.self,
                                                    from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
            let stages = Set(manifest.stages)
            var names = Set(stages.flatMap { ["\($0.rawValue).metallib", "\($0.rawValue).json"] })
            if stages.contains(.geometry) {
                names.insert(Self.stageInName)
            }
            guard manifest.key == rawKey, !stages.isEmpty,
                  stages.count == manifest.stages.count, Set(manifest.files.keys) == names else {
                if canMutate {
                    remove(rawKey: rawKey)
                }
                return nil
            }
            var files: [String: Data] = [:]
            for name in names {
                let data = try Data(contentsOf: directory.appendingPathComponent(name))
                guard manifest.files[name]?.byteCount == data.count else {
                    if canMutate {
                        remove(rawKey: rawKey)
                    }
                    return nil
                }
                files[name] = data
            }
            var compiled: [WPEParityShaderKey.Stage: WPEParityCompiledStages.Stage] = [:]
            for stage in stages {
                guard let metallib = files["\(stage.rawValue).metallib"],
                      let reflection = files["\(stage.rawValue).json"] else { return nil }
                compiled[stage] = .init(metallib: metallib, reflectionJSON: reflection,
                                        stageIn: stage == .vertex ? files[Self.stageInName] : nil)
            }
            // Directory mtime records last access; creation time lives in the manifest.
            if canMutate {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: directory.path)
                index?[rawKey]?.accessedAt = Date()
            }
            return WPEParityCompiledStages(stages: compiled)
        } catch {
            if canMutate {
                remove(rawKey: rawKey)
            }
            return nil
        }
    }

    func write(_ compiled: WPEParityCompiledStages, for key: WPEParityShaderKey) {
        guard !readOnly, sizeBudget > 0 else { return }
        loadIndexIfNeeded()
        let fileManager = FileManager.default
        let temporary = rootURL.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: temporary) }
        do {
            try fileManager.createDirectory(at: temporary, withIntermediateDirectories: true)
            var files: [String: WPEParityShaderCacheManifest.FileRecord] = [:]
            let stages = WPEParityShaderKey.Stage.allCases.filter { compiled.stages[$0] != nil }
            for stage in stages {
                guard let bytes = compiled.stages[stage] else { continue }
                var outputs = [("\(stage.rawValue).metallib", bytes.metallib), ("\(stage.rawValue).json", bytes.reflectionJSON)]
                if let stageIn = bytes.stageIn {
                    outputs.append((Self.stageInName, stageIn))
                }
                for (name, data) in outputs {
                    try data.write(to: temporary.appendingPathComponent(name))
                    files[name] = .init(data: data)
                }
            }
            let manifest = WPEParityShaderCacheManifest(key: key, stages: stages, files: files)
            let manifestData = try JSONEncoder().encode(manifest)
            try manifestData.write(to: temporary.appendingPathComponent("manifest.json"))
            if read(key) == nil {
                try fileManager.moveItem(at: temporary, to: entryURL(key))
                let bytes = files.values.reduce(manifestData.count) { $0 + $1.byteCount }
                let replaced = index?.updateValue((Date(), bytes), forKey: key.rawValue)
                indexedBytes += bytes - (replaced?.bytes ?? 0)
            }
            evict()
        } catch {
            // Persistence is optional; a successful compile remains usable.
        }
    }

    func remove(_ key: WPEParityShaderKey) {
        remove(rawKey: key.rawValue)
    }

    private func remove(rawKey: String) {
        guard !readOnly else { return }
        try? FileManager.default.removeItem(at: rootURL.appendingPathComponent(rawKey, isDirectory: true))
        if let removed = index?.removeValue(forKey: rawKey) {
            indexedBytes -= removed.bytes
        }
    }

    /// Active stores keep their compiled artifacts; later requests may repopulate this disk cache.
    func purge() throws {
        guard !readOnly else { return }
        do {
            try FileManager.default.removeItem(at: rootURL)
        } catch CocoaError.fileNoSuchFile {
            // A cache that has not been populated is already empty.
        }
        index = nil
        indexedBytes = 0
    }

    private func entryURL(_ key: WPEParityShaderKey) -> URL {
        rootURL.appendingPathComponent(key.rawValue, isDirectory: true)
    }

    private func fallbackURL(_ rawKey: String) -> URL {
        rootURL.appendingPathComponent("\(rawKey).fallback", isDirectory: false)
    }

    private func loadIndexIfNeeded() {
        guard index == nil else { return }
        let fileManager = FileManager.default
        let directories = (try? fileManager.contentsOfDirectory(
            at: rootURL, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var entries: [String: (accessedAt: Date, bytes: Int)] = [:]
        for directory in directories {
            guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
                  values.isDirectory == true,
                  let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
            let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
            entries[directory.lastPathComponent] = (values.contentModificationDate ?? .distantPast, bytes)
        }
        index = entries
        indexedBytes = entries.values.reduce(0) { $0 + $1.bytes }
    }

    private func evict() {
        guard let entries = index, indexedBytes > sizeBudget else { return }
        for (name, entry) in entries.sorted(by: { $0.value.accessedAt < $1.value.accessedAt }) where indexedBytes > sizeBudget {
            try? FileManager.default.removeItem(at: rootURL.appendingPathComponent(name, isDirectory: true))
            // Dropped even when removal fails (usually already deleted elsewhere); a kept phantom would be counted forever.
            index?[name] = nil
            indexedBytes -= entry.bytes
        }
    }
}
#endif
