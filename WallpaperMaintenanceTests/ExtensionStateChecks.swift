import Foundation
import Synchronization

private enum CheckFailure: Error { case failed(String) }

private final class FakePluginRegistry: Sendable {
    private struct State {
        var invocations: [(String, [String])] = []
        var election: Character
    }

    private let state: Mutex<State>
    let extensionPath: String
    let enableExitCode: Int32

    init(extensionPath: String, election: Character, enableExitCode: Int32 = 0) {
        state = Mutex(State(election: election))
        self.extensionPath = extensionPath
        self.enableExitCode = enableExitCode
    }

    func run(_ executable: String, _ arguments: [String]) -> WallpaperMaintenanceEngine.Run {
        state.withLock { state in
            state.invocations.append((executable, arguments))
            guard executable == "/usr/bin/pluginkit" else { return .init(code: 0, output: "") }
            if arguments.first == "-e" {
                if enableExitCode == 0 {
                    state.election = "+"
                }
                return .init(code: enableExitCode, output: "")
            }
            let identifier = arguments.last ?? ""
            return .init(code: 0, output: "\(state.election)    \(identifier)(1.0)\tUUID\t2026-12-03 05:41:15 +0000\t\(extensionPath)\n")
        }
    }

    func calls() -> [(String, [String])] {
        state.withLock { $0.invocations }
    }
}

@main
private enum ExtensionStateChecks {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func makeHost(_ name: String, _ identifier: String) throws -> String {
            let host = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: host.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
            try plist.write(to: host.appendingPathComponent("Contents/Info.plist"))
            return host.path
        }
        let pro = try makeHost("Pro.app", "com.loomscreen.pro")
        let lite = try makeHost("Lite.app", "com.loomscreen")
        var passed = 0
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw CheckFailure.failed(name) }
            passed += 1
        }
        func engine(_ host: String, _ identifier: String, _ registry: FakePluginRegistry) -> WallpaperMaintenanceEngine {
            WallpaperMaintenanceEngine(hostPath: host, hostID: identifier, home: root.path, run: { registry.run($0, $1) })
        }
        let proExtension = pro + "/Contents/Extensions/SystemWallpaperProvider.appex"

        let disabled = FakePluginRegistry(extensionPath: proExtension, election: "-")
        let disabledEngine = engine(pro, "com.loomscreen.pro", disabled)
        let review = try disabledEngine.inspect()
        try check(review.extensionState == .disabled, "inspect reports a switched-off extension")
        try check(disabled.calls().contains { $0.0 == "/usr/bin/pluginkit" && $0.1 == ["-m", "-A", "-v", "-i", "com.loomscreen.pro.wallpaper"] },
                  "inspect lists only this host's own extension")
        let repaired = try disabledEngine.repair(revision: review.revision)
        try check(repaired.outcome == .repaired && repaired.extensionState == .enabled, "repair re-enables and reports the new state")
        let calls = disabled.calls()
        let enableIndex = calls.firstIndex { $0.1 == ["-e", "use", "-i", "com.loomscreen.pro.wallpaper"] }
        let registerIndex = calls.firstIndex { $0.1 == ["-f", pro] }
        try check(enableIndex != nil && registerIndex != nil && enableIndex! < registerIndex!, "re-enable precedes the existing repair steps")
        try check(calls[enableIndex!].0 == "/usr/bin/pluginkit", "re-enable uses the fixed pluginkit path")

        let enabled = FakePluginRegistry(extensionPath: proExtension, election: "+")
        let enabledEngine = engine(pro, "com.loomscreen.pro", enabled)
        try check(enabledEngine.repair(revision: enabledEngine.inspect().revision).outcome == .repaired, "repair of an enabled extension")
        try check(!enabled.calls().contains { $0.1.first == "-e" }, "an enabled extension is not re-elected")

        let refusing = FakePluginRegistry(extensionPath: proExtension, election: "-", enableExitCode: 1)
        let refusingEngine = engine(pro, "com.loomscreen.pro", refusing)
        let refused = try refusingEngine.repair(revision: refusingEngine.inspect().revision)
        try check(refused.outcome == .failed && refused.failedStage == "enable", "a refused re-enable fails at its own stage")
        try check(!refusing.calls().contains { $0.0 == "/usr/bin/pkill" }, "no restart after a refused re-enable")

        let liteRegistry = FakePluginRegistry(extensionPath: lite + "/Contents/Extensions/SystemWallpaperProvider.appex", election: " ")
        try check(engine(lite, "com.loomscreen", liteRegistry).inspect().extensionState == .enabled, "an unelected record counts as enabled")
        try check(liteRegistry.calls().contains { $0.1 == ["-m", "-A", "-v", "-i", "com.loomscreen.wallpaper"] }, "the Lite host asks about the Lite extension")

        let elsewhere = FakePluginRegistry(extensionPath: "/Applications/Other.app/Contents/Extensions/SystemWallpaperProvider.appex", election: "-")
        try check(engine(pro, "com.loomscreen.pro", elsewhere).inspect().extensionState == .notRegistered,
                  "another copy's record says nothing about this host")

        let listing = try WallpaperMaintenanceProcess.run("/usr/bin/pluginkit", ["-m", "-A", "-v", "-i", "com.loomscreen.checks.absent"])
        try check(listing.code == 0 && listing.output.contains("(no matches)"), "pluginkit output is captured unfiltered")
        print("Wallpaper extension state: \(passed) checks passed, 0 failed")
    }
}
