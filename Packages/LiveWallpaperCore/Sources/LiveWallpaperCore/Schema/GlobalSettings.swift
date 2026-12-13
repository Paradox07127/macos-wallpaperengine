import Foundation

/// Keys we only ever read, to carry a retired preference's intent forward.
/// Never used for encoding — the properties they fed no longer exist.
private enum RetiredKeys: String, CodingKey {
    case pauseInGameMode
}

public struct GlobalSettings: Codable, Sendable {
    public var globalPauseOnBattery: Bool
    public var preservePlaybackOnLock: Bool
    public var startOnLogin: Bool
    public var pauseOnFullScreen: Bool
    public var pauseOnWindowOcclusion: Bool
    public var windowOcclusionPauseFraction: Double
    /// Pause only displays with a visible ordinary app window. Opt-in.
    public var pauseOnAppWindow: Bool
    public var pauseInLowPowerMode: Bool
    /// Dock + Cmd+Tab (`.regular`) vs menu-bar-only (`.accessory`); live, no relaunch.
    public var showInDock: Bool
    public var weatherLocation: WeatherLocationPreference
    /// Hot keys on/off without discarding persisted per-action bindings.
    public var globalShortcutsEnabled: Bool = true

    /// `nil` value = unbound; missing key = platform default binding.
    public var globalShortcuts: [GlobalShortcutAction.RawAction: GlobalShortcutBinding?]
    /// Imported WPE items; newest first.
    public var recentWPEImports: [WPEHistoryEntry] = []
    /// Workshop IDs excluded from auto re-import after explicit deletion.
    public var deletedWorkshopIDs: [String] = []
    public var applicationPerformanceRules: [ApplicationPerformanceRule] = []
    /// Per-screen resident video budget; zero disables caching.
    public var videoCacheMaxBytesPerScreen: Int = GlobalSettings.defaultVideoCacheBytes

    /// Defaults for new/reset displays only — does not mutate live configs.
    public var displayDefaults: DisplayDefaults = DisplayDefaults()

    /// Keyed by `NSScreen.displayFingerprint`. Not on `ScreenConfiguration`: clearing a
    /// wallpaper deletes that entry, and the overlay has to outlive it.
    public var monitorOverlays: [String: MonitorOverlayConfiguration] = [:]

    /// Weather (particle) layer per display, keyed and kept here for the same reason as `monitorOverlays`.
    public var weatherOverlays: [String: WeatherOverlayConfiguration] = [:]

    /// User-assigned display names, keyed by `NSScreen.displayFingerprint`. Here for the
    /// same reason as `monitorOverlays`: it must outlive a cleared wallpaper.
    public var screenNames: [String: String] = [:]

    /// Displays the user paused by hand: `NSScreen.displayFingerprint`, or `"id:<screenID>"`
    /// when it is unknown. Not on `ScreenConfiguration`: saving that advances the revision in-flight sessions commit against.
    public var pausedDisplayKeys: [String] = []

    /// A cleared display's `ScreenConfiguration.savedSceneCustomizations`, keyed by
    /// `NSScreen.displayFingerprint`; clearing deletes the configuration that held them.
    public var clearedSceneCustomizations: [String: [SceneDescriptor]] = [:]

    /// Opt-in TCC system-audio capture for audio-reactive Pro wallpapers.
    public var audioResponseEnabled: Bool = false

    /// Lower frame rate when covered or on battery.
    public var adaptiveFrameRateEnabled: Bool = false

    /// Whether screenshots, screen recording and screen-share can read the wallpaper; off
    /// substitutes the static macOS desktop picture.
    public var wallpaperVisibleInScreenCapture: Bool = true

    /// Preset library, keyed by `ScenePreset.id`. Global rather than per-screen
    /// so one saved look can be applied to any display showing that scene.
    public var scenePresets: [String: ScenePreset] = [:]

    /// Workshop's `Preset` tag marks items that restyle another wallpaper rather than being
    /// one; off by default so Browse shows only real wallpapers.
    public var showsWorkshopPresetsInBrowse: Bool = false

    /// Browse's starting sort and time window, as the app's `WorkshopSortMode` /
    /// `WorkshopTimeFrame` raw values — strings because those enums live in the app target.
    public var workshopDefaultSort: String = "mostPopular"
    public var workshopDefaultTimeFrame: String = "oneWeek"

    public var migrationVersion: Int = GlobalSettings.currentMigrationVersion
    public static let currentMigrationVersion = 1

    public static let defaultVideoCacheBytes: Int = 150 * 1024 * 1024
    /// Settings slider ceiling (RAM / auto-policy guard).
    public static let maxVideoCacheBytes: Int = 1024 * 1024 * 1024

    /// Clamps budgets; zero remains the caching opt-out.
    public static func clampedVideoCacheBytes(_ value: Int) -> Int {
        if value < 0 { return defaultVideoCacheBytes }
        return min(value, maxVideoCacheBytes)
    }

    public init(
        globalPauseOnBattery: Bool = false,
        preservePlaybackOnLock: Bool = false,
        startOnLogin: Bool = false,
        pauseOnFullScreen: Bool = true,
        pauseOnWindowOcclusion: Bool = true,
        windowOcclusionPauseFraction: Double = 0.85,
        pauseOnAppWindow: Bool = false,
        pauseInLowPowerMode: Bool = true,
        showInDock: Bool = true,
        weatherLocation: WeatherLocationPreference = .default,
        globalShortcutsEnabled: Bool = true,
        globalShortcuts: [GlobalShortcutAction.RawAction: GlobalShortcutBinding?] = [:],
        recentWPEImports: [WPEHistoryEntry] = [],
        deletedWorkshopIDs: [String] = [],
        applicationPerformanceRules: [ApplicationPerformanceRule] = [],
        videoCacheMaxBytesPerScreen: Int = GlobalSettings.defaultVideoCacheBytes,
        displayDefaults: DisplayDefaults = DisplayDefaults(),
        monitorOverlays: [String: MonitorOverlayConfiguration] = [:],
        weatherOverlays: [String: WeatherOverlayConfiguration] = [:],
        screenNames: [String: String] = [:],
        pausedDisplayKeys: [String] = [],
        audioResponseEnabled: Bool = false,
        adaptiveFrameRateEnabled: Bool = false,
        wallpaperVisibleInScreenCapture: Bool = true,
        showsWorkshopPresetsInBrowse: Bool = false,
        workshopDefaultSort: String = "mostPopular",
        workshopDefaultTimeFrame: String = "oneWeek"
    ) {
        self.globalPauseOnBattery = globalPauseOnBattery
        self.preservePlaybackOnLock = preservePlaybackOnLock
        self.startOnLogin = startOnLogin
        self.pauseOnFullScreen = pauseOnFullScreen
        self.pauseOnWindowOcclusion = pauseOnWindowOcclusion
        self.windowOcclusionPauseFraction = windowOcclusionPauseFraction
        self.pauseOnAppWindow = pauseOnAppWindow
        self.pauseInLowPowerMode = pauseInLowPowerMode
        self.showInDock = showInDock
        self.weatherLocation = weatherLocation
        self.globalShortcutsEnabled = globalShortcutsEnabled
        self.globalShortcuts = globalShortcuts
        self.recentWPEImports = recentWPEImports
        self.deletedWorkshopIDs = deletedWorkshopIDs
        self.applicationPerformanceRules = applicationPerformanceRules
        self.videoCacheMaxBytesPerScreen = Self.clampedVideoCacheBytes(videoCacheMaxBytesPerScreen)
        self.displayDefaults = displayDefaults
        self.monitorOverlays = monitorOverlays
        self.weatherOverlays = weatherOverlays
        self.screenNames = screenNames
        self.pausedDisplayKeys = pausedDisplayKeys
        self.audioResponseEnabled = audioResponseEnabled
        self.adaptiveFrameRateEnabled = adaptiveFrameRateEnabled
        self.wallpaperVisibleInScreenCapture = wallpaperVisibleInScreenCapture
        self.showsWorkshopPresetsInBrowse = showsWorkshopPresetsInBrowse
        self.workshopDefaultSort = workshopDefaultSort
        self.workshopDefaultTimeFrame = workshopDefaultTimeFrame
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        globalPauseOnBattery = try c.decodeIfPresent(Bool.self, forKey: .globalPauseOnBattery) ?? false
        preservePlaybackOnLock = try c.decodeIfPresent(Bool.self, forKey: .preservePlaybackOnLock) ?? false
        startOnLogin = try c.decodeIfPresent(Bool.self, forKey: .startOnLogin) ?? false
        pauseOnFullScreen = try c.decodeIfPresent(Bool.self, forKey: .pauseOnFullScreen) ?? true
        // Predates-key installs → true; explicit false still wins once encoded.
        pauseOnWindowOcclusion = (try? c.decodeIfPresent(Bool.self, forKey: .pauseOnWindowOcclusion)) ?? true
        let storedOcclusionFraction = (try? c.decodeIfPresent(Double.self, forKey: .windowOcclusionPauseFraction)) ?? 0.85
        windowOcclusionPauseFraction = min(1, max(0.5, storedOcclusionFraction))
        pauseOnAppWindow = (try? c.decodeIfPresent(Bool.self, forKey: .pauseOnAppWindow)) ?? false
        // Absent → true. When the retired `pauseInGameMode` key is present, inherit it: switching
        // that off was opting out of this too. Read but never re-encoded.
        if let stored = (try? c.decodeIfPresent(Bool.self, forKey: .pauseInLowPowerMode)) ?? nil {
            pauseInLowPowerMode = stored
        } else if let legacy = try? decoder.container(keyedBy: RetiredKeys.self),
                  let inherited = (try? legacy.decodeIfPresent(Bool.self, forKey: .pauseInGameMode)) ?? nil {
            pauseInLowPowerMode = inherited
        } else {
            pauseInLowPowerMode = true
        }
        // Existing installs keep their menu-bar-only behavior when the key predates this setting.
        showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? false
        weatherLocation = (try? c.decodeIfPresent(WeatherLocationPreference.self, forKey: .weatherLocation)) ?? .default
        globalShortcutsEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .globalShortcutsEnabled)) ?? true
        globalShortcuts = c.decodeLossyStringDictionary(forKey: .globalShortcuts) ?? [:]
        recentWPEImports = Self.decodeLossyArray(WPEHistoryEntry.self, from: c, forKey: .recentWPEImports)
        deletedWorkshopIDs = (try? c.decodeIfPresent([String].self, forKey: .deletedWorkshopIDs)) ?? []
        applicationPerformanceRules = Self.decodeLossyArray(ApplicationPerformanceRule.self, from: c, forKey: .applicationPerformanceRules)
        let storedCache = (try? c.decodeIfPresent(Int.self, forKey: .videoCacheMaxBytesPerScreen)) ?? GlobalSettings.defaultVideoCacheBytes
        videoCacheMaxBytesPerScreen = GlobalSettings.clampedVideoCacheBytes(storedCache)
        displayDefaults = (try? c.decodeIfPresent(DisplayDefaults.self, forKey: .displayDefaults)) ?? DisplayDefaults()
        monitorOverlays = c.decodeLossyStringDictionary(forKey: .monitorOverlays) ?? [:]
        weatherOverlays = c.decodeLossyStringDictionary(forKey: .weatherOverlays) ?? [:]
        screenNames = (try? c.decodeIfPresent([String: String].self, forKey: .screenNames)) ?? [:]
        pausedDisplayKeys = (try? c.decodeIfPresent([String].self, forKey: .pausedDisplayKeys)) ?? []
        clearedSceneCustomizations = c.decodeLossyStringDictionary(forKey: .clearedSceneCustomizations) ?? [:]
        audioResponseEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .audioResponseEnabled)) ?? false
        adaptiveFrameRateEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .adaptiveFrameRateEnabled)) ?? false
        // Installs that predate the key get the new default (visible), not the old hard-coded behaviour.
        wallpaperVisibleInScreenCapture = (try? c.decodeIfPresent(Bool.self, forKey: .wallpaperVisibleInScreenCapture)) ?? true
        scenePresets = c.decodeLossyStringDictionary(forKey: .scenePresets) ?? [:]
        showsWorkshopPresetsInBrowse = (try? c.decodeIfPresent(Bool.self, forKey: .showsWorkshopPresetsInBrowse)) ?? false
        workshopDefaultSort = (try? c.decodeIfPresent(String.self, forKey: .workshopDefaultSort)) ?? "mostPopular"
        workshopDefaultTimeFrame = (try? c.decodeIfPresent(String.self, forKey: .workshopDefaultTimeFrame)) ?? "oneWeek"
        migrationVersion = (try? c.decodeIfPresent(Int.self, forKey: .migrationVersion)) ?? 0
    }

    /// Skip malformed elements; absent/non-array → empty.
    static func decodeLossyArray<Element: Decodable, Key: CodingKey>(
        _ type: Element.Type,
        from container: KeyedDecodingContainer<Key>,
        forKey key: Key
    ) -> [Element] {
        guard var unkeyed = try? container.nestedUnkeyedContainer(forKey: key) else { return [] }
        var result: [Element] = []
        if let count = unkeyed.count { result.reserveCapacity(count) }
        while !unkeyed.isAtEnd {
            let indexBefore = unkeyed.currentIndex
            if let element = try? unkeyed.decode(Element.self) {
                result.append(element)
            } else {
                _ = try? unkeyed.decode(AnyDecodableSkip.self)
            }
            // Bail if the cursor did not advance (avoid infinite loop).
            if unkeyed.currentIndex == indexBefore { break }
        }
        return result
    }
}

/// Advances a lossy unkeyed decoder past one failed element.
private struct AnyDecodableSkip: Decodable {
    init(from decoder: Decoder) throws {
        _ = try? decoder.singleValueContainer()
    }
}

/// Arbitrary strings (display fingerprints, preset ids, property names) as
/// coding keys for dictionary-shaped JSON.
public struct StringDictionaryKey: CodingKey, Sendable {
    public let stringValue: String
    public var intValue: Int? { nil }
    public init?(stringValue: String) { self.stringValue = stringValue }
    public init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer {
    /// One unreadable value drops that entry, not the whole map. `nil` when the key is absent
    /// or not an object — distinct from "present but empty".
    public func decodeLossyStringDictionary<Value: Decodable>(
        forKey key: Key
    ) -> [String: Value]? {
        guard contains(key) else { return nil }
        guard let nested = try? nestedContainer(keyedBy: StringDictionaryKey.self, forKey: key) else {
            return nil
        }
        var result: [String: Value] = [:]
        for nestedKey in nested.allKeys {
            guard let value = try? nested.decode(Value.self, forKey: nestedKey) else { continue }
            result[nestedKey.stringValue] = value
        }
        return result
    }
}
