import Testing
import Foundation
import CoreGraphics
import LiveWallpaperCore
import SwiftUI
@testable import LiveWallpaper

@Suite("ResourceUtilities") @MainActor
struct ResourceUtilitiesTests {
    @Test("Video bookmark creation falls back to an app-owned copy when scoped bookmark creation fails")
    func videoBookmarkCreationFallsBackToAppOwnedCopy() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let appSupportRoot = root.appendingPathComponent("ApplicationSupport/LiveWallpaper", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        let sourceURL = sourceDirectory.appendingPathComponent("bg.mp4")
        try Data([0x00, 0x01, 0x02]).write(to: sourceURL)

        let bookmark = ResourceUtilities.createVideoBookmark(
            for: sourceURL,
            applicationSupportRootURL: appSupportRoot,
            secureBookmarkCreator: { _ in nil },
            localBookmarkCreator: { Data($0.path(percentEncoded: false).utf8) }
        )

        let importedRoot = appSupportRoot.appendingPathComponent("ImportedVideos", isDirectory: true)
        let importedDirectories = try fileManager.contentsOfDirectory(
            at: importedRoot,
            includingPropertiesForKeys: nil
        )
        let hashDirectoryName = try #require(importedDirectories.first?.lastPathComponent)
        let reconstructedCopiedURL = importedRoot
            .appendingPathComponent(hashDirectoryName, isDirectory: true)
            .appendingPathComponent("bg.mp4", isDirectory: false)

        #expect(bookmark == Data(reconstructedCopiedURL.path(percentEncoded: false).utf8))
        #expect(fileManager.fileExists(atPath: reconstructedCopiedURL.path(percentEncoded: false)))
        #expect(try Data(contentsOf: reconstructedCopiedURL) == Data([0x00, 0x01, 0x02]))
    }

    @Test("A failed video fallback copy leaves no import directory behind")
    func failedVideoFallbackCopyLeavesNoImportDirectory() {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let appSupportRoot = root.appendingPathComponent("ApplicationSupport/LiveWallpaper", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let result = ResourceUtilities.videoBookmark(
            for: root.appendingPathComponent("missing/bg.mp4"),
            applicationSupportRootURL: appSupportRoot,
            secureBookmarkCreator: { _ in nil },
            localBookmarkCreator: { Data($0.path(percentEncoded: false).utf8) }
        )

        #expect(result == .failure(.couldNotCopy))
        let importedRoot = appSupportRoot.appendingPathComponent("ImportedVideos", isDirectory: true)
        let leftovers = (try? fileManager.contentsOfDirectory(atPath: importedRoot.path(percentEncoded: false))) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test("Video fallback reuses the app-owned copy for the same source")
    func videoBookmarkCreationReusesAppOwnedCopyForSameSource() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let appSupportRoot = root.appendingPathComponent("ApplicationSupport/LiveWallpaper", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        let sourceURL = sourceDirectory.appendingPathComponent("bg.mp4")
        try Data([0x00, 0x01, 0x02]).write(to: sourceURL)

        let firstBookmark = ResourceUtilities.createVideoBookmark(
            for: sourceURL,
            applicationSupportRootURL: appSupportRoot,
            secureBookmarkCreator: { _ in nil },
            localBookmarkCreator: { Data($0.path(percentEncoded: false).utf8) }
        )
        let secondBookmark = ResourceUtilities.createVideoBookmark(
            for: sourceURL,
            applicationSupportRootURL: appSupportRoot,
            secureBookmarkCreator: { _ in nil },
            localBookmarkCreator: { Data($0.path(percentEncoded: false).utf8) }
        )

        let importedRoot = appSupportRoot.appendingPathComponent("ImportedVideos", isDirectory: true)
        let importedDirectories = try fileManager.contentsOfDirectory(
            at: importedRoot,
            includingPropertiesForKeys: nil
        )

        #expect(firstBookmark == secondBookmark)
        #expect(importedDirectories.count == 1)
        #expect(fileManager.fileExists(
            atPath: importedDirectories[0].appendingPathComponent("bg.mp4").path(percentEncoded: false)
        ))
    }

    @Test("HTML folder index inference preserves actual file name casing")
    func htmlFolderIndexInferencePreservesActualFileNameCasing() {
        let entries = ["Index.HTML", "about.html"]

        let index = ResourceUtilities.inferHTMLIndexFileName(from: entries)

        #expect(index == "Index.HTML")
    }
}

@Suite("SettingsManager") @MainActor
struct SettingsManagerTests {
    private let bookmarksKey = "WallpaperBookmarks.v1"
    private let trustedHostsKey = "TrustedHTMLHosts.v1"

    @Test("Clean all settings clears trusted hosts and saved bookmarks")
    func cleanAllSettingsClearsTrustAndBookmarks() async throws {
        // Must be a fully isolated manager: running this wipe against `SettingsManager.shared`
        // would delete the user's real defaults keys (engine-assets and aerials bookmarks).
        let scratch = try TestScratch.defaultsSuite("LiveWallpaperTests.cleanAllSettings")
        let defaults = scratch.defaults
        defer { scratch.discard() }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cleanAllSettings-\(UUID().uuidString)", isDirectory: true)

        defaults.set(["trusted.example"], forKey: trustedHostsKey)
        defaults.set(Data([0x01, 0x02]), forKey: bookmarksKey)

        let manager = SettingsManager(
            directory: ConfigurationDirectory(root: root),
            defaults: defaults
        )
        manager.cleanAllSettings(applyLoginSetting: false)

        #expect(defaults.object(forKey: trustedHostsKey) == nil)
        #expect(defaults.object(forKey: bookmarksKey) == nil)
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("Invalid local HTML bookmark fails configuration validation")
    func invalidLocalHTMLBookmarkFailsValidation() {
        let manager = SettingsManager.shared
        let previousConfigurations = manager.loadConfigurations()
        defer { manager.replaceAllConfigurations(previousConfigurations) }

        let screenID: CGDirectDisplayID = 909_001
        let config = ScreenConfiguration(
            screenID: screenID,
            wallpaper: .html(source: .file(bookmarkData: Data([0x01, 0x02])), config: .default)
        )
        manager.replaceAllConfigurations([config])

        #expect(!manager.validateConfiguration(for: screenID))
    }
}

@Suite("PlainVideoFrameRateCompositionPolicy")
struct PlainVideoFrameRateCompositionPolicyTests {
    @Test("Explicit caps are passed to the player for source-cadence resolution")
    func explicitCapsReachPlayer() {
        #expect(PlainVideoFrameRateCompositionPolicy.compositionLimit(frameRateLimit: .fps15, screenRefreshRate: 60) == 15)
        #expect(PlainVideoFrameRateCompositionPolicy.compositionLimit(frameRateLimit: .fps30, screenRefreshRate: 60) == 30)
        #expect(PlainVideoFrameRateCompositionPolicy.compositionLimit(frameRateLimit: .fps60, screenRefreshRate: 120) == 60)
    }
}

@Suite("ScheduleSlot")
struct ScheduleSlotTests {
    @Test("A slot saved with only whole hours decodes to the same minutes")
    func hourOnlySlotDecodesToMinutes() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","startHour":22,"endHour":6,"label":"Night"}"#
        let slot = try JSONDecoder().decode(ScheduleSlot.self, from: Data(json.utf8))
        #expect(slot.startMinute == 1320)
        #expect(slot.endMinute == 360)
    }

    @Test("Invalid persisted schedule times throw instead of overflowing or reaching the dial", arguments: [
        ("startHour", Int.max), ("endHour", Int.min), ("startHour", 24), ("endHour", 25),
        ("startMinute", -1), ("startMinute", 1440), ("endMinute", -1), ("endMinute", Int.max),
    ])
    func invalidStoredTimesAreRejected(key: String, value: Int) throws {
        var payload: [String: Any] = [
            "id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "startHour": 6, "endHour": 12, "label": "Range",
        ]
        payload[key] = value
        let data = try JSONSerialization.data(withJSONObject: payload)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ScheduleSlot.self, from: data)
        }
    }

    @Test("A slot across midnight includes its start minute and excludes its end minute")
    func minuteRangeAcrossMidnight() {
        let slot = ScheduleSlot(startMinute: 1350, endMinute: 375, label: "Night")
        #expect(!slot.containsMinute(1349))
        #expect(slot.containsMinute(1350))
        #expect(slot.containsMinute(0))
        #expect(slot.containsMinute(374))
        #expect(!slot.containsMinute(375))
    }
}

@Suite("VideoEffectConfig")
struct VideoEffectConfigTests {
    @Test("Legacy JSON without particleDensity decodes to 1.0")
    func legacyJsonDefaultsParticleDensityToOne() throws {
        let legacyJSON = """
        {
            "blurRadius": 0,
            "saturation": 1.0,
            "brightness": 0,
            "warmth": 6500,
            "vignetteIntensity": 0,
            "autoTimeTint": false,
            "weatherReactive": false
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(VideoEffectConfig.self, from: legacyJSON)
        #expect(decoded.particleDensity == 1.0)
    }
}

@Suite("ScreenConfiguration custom decoder")
struct ScreenConfigurationDecoderTests {
    @Test("Switching from HTML back to video restores the saved bookmark")
    func switchingBackToVideoRestoresSavedBookmark() {
        let bookmark = Data([0x10, 0x20, 0x30])
        var configuration = ScreenConfiguration(
            screenID: 314,
            videoBookmarkData: bookmark
        )

        configuration.setHTMLWallpaper(source: .url(URL(string: "https://example.com/live")!))
        let restored = configuration.activateSavedVideoWallpaper()

        #expect(restored == true)
        #expect(configuration.activeWallpaper == .video(bookmarkData: bookmark))
        #expect(configuration.videoBookmarkData == bookmark)
    }

    private static func decodedWithoutPlaybackSwitches(_ config: ScreenConfiguration) throws -> ScreenConfiguration {
        let encoded = try JSONEncoder().encode(config)
        var dict = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(dict["playlistAutoAdvance"] as? Bool == config.playlistAutoAdvance)
        #expect(dict["playlistLoops"] as? Bool == config.playlistLoops)
        dict.removeValue(forKey: "playlistAutoAdvance")
        dict.removeValue(forKey: "playlistLoops")
        return try JSONDecoder().decode(ScreenConfiguration.self, from: JSONSerialization.data(withJSONObject: dict))
    }

    private static func htmlQueue(_ count: Int) -> [WallpaperQueueEntry] {
        (0 ..< count).map { WallpaperQueueEntry(id: "row\($0)", title: "", content: .html(source: .inline("row\($0)"), config: .default)) }
    }

    @Test("Legacy JSON: a multi-entry list without an interval stays manual; loop defaults on")
    func legacyManualListStaysManual() throws {
        var config = ScreenConfiguration(screenID: 5, wallpaper: .html(source: .inline("row0"), config: .default))
        config.wallpaperQueue = Self.htmlQueue(2)
        let decoded = try Self.decodedWithoutPlaybackSwitches(config)
        #expect(decoded.playlistRotationMinutes == nil)
        #expect(decoded.playlistAutoAdvance == false)
        #expect(decoded.playlistLoops == true)
    }

    @Test("Legacy JSON: a list with an interval keeps advancing")
    func legacyTimedListKeepsAdvancing() throws {
        var config = ScreenConfiguration(screenID: 6, wallpaper: .html(source: .inline("row0"), config: .default))
        config.wallpaperQueue = Self.htmlQueue(2)
        config.playlistRotationMinutes = 30
        let decoded = try Self.decodedWithoutPlaybackSwitches(config)
        #expect(decoded.playlistAutoAdvance == true)
        #expect(decoded.playlistLoops == true)
    }

    @Test("Legacy JSON: a video list kept only in bookmarks without an interval stays manual")
    func legacyBookmarkVideoListStaysManual() throws {
        let config = ScreenConfiguration(screenID: 8, videoBookmarkData: Data([0x01]), playlistBookmarks: [Data([0x02])])
        #expect(config.wallpaperQueue == nil)
        let decoded = try Self.decodedWithoutPlaybackSwitches(config)
        #expect(decoded.playlistAutoAdvance == false)
    }
}
