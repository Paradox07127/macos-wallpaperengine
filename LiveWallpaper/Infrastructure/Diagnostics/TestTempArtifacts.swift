#if DEBUG && !LITE_BUILD
import Foundation

enum TestTempArtifacts {

    struct Summary: Equatable {
        var itemCount: Int
        var totalBytes: UInt64

        static let empty = Summary(itemCount: 0, totalBytes: 0)
    }

    /// Explicit test prefix allowlist (never UUID heuristic — production stages UUID dirs).
    static let knownPrefixes: [String] = [
        "AtomicFileStoreTests-",
        "ClaudeSessionScannerTests-",
        "CodexAgentSourceTests-",
        "ConfigurationPorterTests-",
        "JSONLTailReaderTests-",
        "LWCSPPkgAudit-",
        "LWCompatibility-",
        "LWLifecycle-",
        "LWNavPolicy-",
        "LWSchemeTest-",
        "LWView-",
        "LiveWallpaperSchemeTests-",
        "TailCursorStoreTests-",
        "SceneResourceResolverTests-",
        "SettingsManagerMigrationTests-",
        "SettingsManagerUnwritable-",
        "UserShortcutBindingStoreTests-",
        "UserShortcutRendererLinkTests-",
        "WPEDependencyMountResolverTests-",
        "WPEMultiRootResourceResolverTests-",
        "WPEProjectPropertiesTests-",
        "WPESceneCapabilityClassifierTests-",
        "WPEWebPropertyBridgeTests-",
        "inplace-",
        "lw-steamcmd-",
        "workshop-query-cache-",
        "wpe-match-test-",
        "wpe-pacing-",
        "wpe-preview-",
        "wpe-source-video-",
        "wpe-source-web-",
        "wpe-tex-video-test-"
    ]

    static let retiredPrefixes: [String] = [
        "LiveWallpaper-local-access-",
        "LiveWallpaper-local-video-",
        "ProtocolizedDependencies-",
        "UsageBackfill-",
        "UsageOversized-",
        "UsageStream-",
        "WPEDelete-",
        "WPEMetalDiagnostics-",
        "WPEMetalRotatedQuad-",
        "WPEMetalSceneDependency-",
        "WPEMetalSceneRenderer-",
        "WPEMetalVisualGate-",
        "WPERenderGraphBuilderTests-",
        "WPERenderPipelineBuilderSpriteSheetTests-",
        "WPERenderPipelineBuilderTests-",
        "claude-ratelimit-",
        "custom-shader-store-",
        "lw-empty-",
        "msdf-e2e-",
        "msdf-payload-",
        "msdf-prewarm-",
        "reclaim-",
        "wpe-corpus-",
        "wpe-e2e-",
        "wpe-empty-",
        "wpe-oracle-",
        "wpe-resolution-",
        "wpe-tex-scan-",
        "wpe-visual-"
    ]

    /// Container `tmp/`. `NSTemporaryDirectory()` is the same root the tests write to.
    static var rootURL: URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }

    private static func candidates(fileManager fm: FileManager) -> [URL] {
        guard let children = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let prefixes = knownPrefixes + retiredPrefixes
        return children.filter { url in
            let name = url.lastPathComponent
            return prefixes.contains { name.hasPrefix($0) }
        }
    }

    /// Walks every candidate to sum its allocated footprint. Call off the main
    /// actor — this is a full filesystem walk.
    static func scan(fileManager fm: FileManager = .default) -> Summary {
        let items = candidates(fileManager: fm)
        var bytes: UInt64 = 0
        for url in items {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            bytes += isDirectory
                ? WPEStoragePaths.allocatedBytes(at: url, fileManager: fm)
                : UInt64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return Summary(itemCount: items.count, totalBytes: bytes)
    }

    /// Deletes every candidate outright (not to the Trash — this is scratch data
    /// no user ever created). Returns the freed footprint. Call off the main actor.
    @discardableResult
    static func purge(fileManager fm: FileManager = .default) -> UInt64 {
        let before = scan(fileManager: fm).totalBytes
        for url in candidates(fileManager: fm) {
            try? fm.removeItem(at: url)
        }
        // Rescanning counts only what actually went; other processes may grow tmp meanwhile, hence the floor.
        let after = scan(fileManager: fm).totalBytes
        return before > after ? before - after : 0
    }
}
#endif
