import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("GlobalSettings")
struct GlobalSettingsTests {
    @Test("A malformed history row drops only that row, not the whole import list")
    func lossyDecodeSalvagesGoodHistoryEntries() throws {
        let good = makeHistoryEntry("100")
        let alsoGood = makeHistoryEntry("200")
        var settings = GlobalSettings()
        settings.recentWPEImports = [good, alsoGood]

        let data = try JSONEncoder().encode(settings)
        var object = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        var imports = try #require(object["recentWPEImports"] as? [[String: Any]])
        try #require(imports.count == 2)
        imports[0] = ["origin": ["not": "a valid origin"]]
        object["recentWPEImports"] = imports
        let corrupted = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: corrupted)

        #expect(decoded.recentWPEImports.map(\.origin.workshopID) == ["200"])
    }

    @Test("An unknown trigger drops only that rule, not the whole per-app rule list")
    func lossyDecodeSalvagesGoodPerformanceRules() throws {
        var settings = GlobalSettings()
        settings.applicationPerformanceRules = [
            ApplicationPerformanceRule(bundleID: "com.apple.Safari", displayName: "Safari", trigger: .frontmost),
            ApplicationPerformanceRule(bundleID: "com.valvesoftware.steam", displayName: "Steam", trigger: .running),
        ]

        let data = try JSONEncoder().encode(settings)
        var object = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        var rules = try #require(object["applicationPerformanceRules"] as? [[String: Any]])
        try #require(rules.count == 2)
        rules[1]["trigger"] = "pauseWhenIdle"
        object["applicationPerformanceRules"] = rules
        let corrupted = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: corrupted)

        #expect(decoded.applicationPerformanceRules.map(\.bundleID) == ["com.apple.Safari"])
    }

    @Test("Settings saved with the retired app-window pause still load, and saving drops its keys")
    func retiredAppWindowPauseKeysAreIgnored() throws {
        let stored = Data(#"{"pauseOnAppWindow":true,"migrationVersion":1,"pauseOnFullScreen":false}"#.utf8)

        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: stored)

        #expect(!decoded.pauseOnFullScreen)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
        #expect(object["pauseOnAppWindow"] == nil)
        #expect(object["migrationVersion"] == nil)
    }

    private func makeHistoryEntry(_ workshopID: String) -> WPEHistoryEntry {
        WPEHistoryEntry(
            origin: WPEOrigin(
                workshopID: workshopID,
                title: "Wallpaper \(workshopID)",
                originalType: .video,
                sourceFolderBookmark: Data(workshopID.utf8),
                cacheRelativePath: "wpe-cache/\(workshopID)",
                previewFileName: "preview.gif"
            ),
            importedAt: Date(timeIntervalSince1970: Double(workshopID) ?? 0)
        )
    }

    @Test("Settings saved before the covered-area threshold existed pause at 85 percent")
    func missingCoveredAreaThresholdDecodesToDefault() throws {
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: Data("{}".utf8))
        #expect(decoded.windowOcclusionPauseFraction == 0.85)
    }

    @Test("A stored covered-area threshold outside 50...100 percent is clamped", arguments: [
        (0.1, 0.5), (0.6, 0.6), (1.7, 1.0),
    ])
    func outOfRangeCoveredAreaThresholdIsClamped(stored: Double, expected: Double) throws {
        let json = Data(#"{"windowOcclusionPauseFraction": \#(stored)}"#.utf8)
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: json)
        #expect(decoded.windowOcclusionPauseFraction == expected)
    }

    @Test("An explicit opt-out on the retired game/Low-Power toggle carries forward")
    func retiredOptOutCarriesForward() throws {
        let legacy = Data("""
        {"pauseInGameMode": false, "pauseOnFullScreen": true}
        """.utf8)
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: legacy)
        #expect(!decoded.pauseInLowPowerMode, "the stored opt-out must survive the rename")
    }

    @Test("The retired key does not override an explicit new value")
    func explicitNewValueWinsOverRetired() throws {
        let both = Data("""
        {"pauseInGameMode": false, "pauseInLowPowerMode": true}
        """.utf8)
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: both)
        #expect(decoded.pauseInLowPowerMode)
    }

    private static let shortcutOverrides: [GlobalShortcutAction.RawAction: GlobalShortcutBinding?] = [
        GlobalShortcutAction.togglePlayback.rawAction: GlobalShortcutBinding(keyCode: 49, modifiers: [.command, .shift]),
        GlobalShortcutAction.toggleMute.rawAction: .none,
        "retiredAction": GlobalShortcutBinding(keyCode: 1, modifiers: [.option]),
    ]

    @Test("One unreadable shortcut binding costs that action only, not every override")
    func unreadableShortcutBindingDropsOnlyItself() throws {
        var settings = GlobalSettings()
        settings.globalShortcuts = Self.shortcutOverrides
        settings.globalShortcuts[GlobalShortcutAction.nextWallpaper.rawAction] = GlobalShortcutBinding(keyCode: 124, modifiers: [.control])
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        var shortcuts = try #require(json["globalShortcuts"] as? [String: Any])
        shortcuts[GlobalShortcutAction.nextWallpaper.rawAction] = ["keyCode": "not-a-key-code"]
        json["globalShortcuts"] = shortcuts

        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: JSONSerialization.data(withJSONObject: json))

        #expect(decoded.globalShortcuts == Self.shortcutOverrides, "one bad binding reset every shortcut to its default")
    }
}
