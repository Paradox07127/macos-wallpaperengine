import Foundation
@testable import LiveWallpaper
import Testing

@Suite("System wallpaper provider identity")
struct SystemWallpaperProviderIdentityTests {
    @Test("A serving extension never exits from accept or its playback heartbeat")
    func activeProviderNeverRetires() throws {
        let bridge = try RepositoryRoot.source("SystemWallpaperProvider/WallpaperXPCBridge.swift")
        let handler = try RepositoryRoot.source("SystemWallpaperProvider/WallpaperXPCHandler.swift")
        let staleness = try RepositoryRoot.source("SystemWallpaperProvider/ProviderStaleness.swift")
        #expect(!bridge.contains("exitIfStale"))
        #expect(!handler.contains("exitIfStale"))
        #expect(!staleness.contains("func exitIfStale"))
        #expect(staleness.contains("guard surfaces == 0, !connected else"))
    }

    private func identity(
        build: String = "42",
        path: String = "/Applications/Loomscreen.app/Contents/Extensions/P.appex",
        pid: Int32 = 0
    ) -> SystemWallpaperProviderIdentity {
        SystemWallpaperProviderIdentity(build: build, bundlePath: path, pid: pid)
    }

    private func beat(provider: SystemWallpaperProviderIdentity?) -> SystemWallpaperHeartbeat {
        SystemWallpaperHeartbeat(
            timestamp: Date(timeIntervalSince1970: 1_760_000_000),
            activeChoiceID: "choice",
            provider: provider
        )
    }

    @Test("A beat from a second copy installed elsewhere is not ours")
    func changedPathRejected() {
        let stale = identity(path: "/private/tmp/LW-dd/Build/Products/Debug/Loomscreen.app/Contents/Extensions/P.appex")
        #expect(!beat(provider: stale).isFromProvider(matching: identity()))
    }

    @Test("An idle process at another path than the declared one retires")
    func idleVerdictRetiresSuperseded() {
        let declared = "/Applications/Loomscreen.app/Contents/Extensions/P.appex"
        let verdict = SystemWallpaperProviderStaleness.idleVerdict(
            .current,
            ownBundlePath: "/Users/me/Downloads/Loomscreen.app/Contents/Extensions/P.appex",
            declared: identity(path: declared)
        )
        #expect(verdict == .supersededByDeclared(declaredPath: declared))
        #expect(verdict.shouldRetire)
    }

}
