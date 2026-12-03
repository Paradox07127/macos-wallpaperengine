import CoreGraphics
import Foundation

public struct ScreenConfiguration: Codable, Equatable, Sendable {
    public var screenID: UInt32
    public var activeWallpaper: WallpaperContent
    public var savedVideoBookmarkData: Data?
    /// Packaged primary entry (`scene.pkg`); kept across type swap so restore stays windowed.
    public var savedVideoPackageEntryName: String?
    public var savedHTMLSource: HTMLSource?
    public var savedHTMLConfig: HTMLConfig?
    /// Restored on same-scene re-pick after a type switch (keeps propertyOverrides).
    public var savedSceneDescriptor: SceneDescriptor?
    /// Per-display, per-scene preset and edits. The legacy single slot remains for compatibility.
    public var savedSceneCustomizations: [SceneDescriptor] = []
    public var playbackSpeed: Double
    public var fitMode: VideoFitMode
    /// Shared Scene runtime identity; absent in configurations written before span support.
    public var sceneSpanGroupID: UUID?
    public var videoDisplayMode: VideoDisplayMode = .perDisplay
    public var frameRateLimit: FrameRateLimit

    /// Legacy: read only to migrate into `GlobalSettings.weatherOverlays`.
    public var particleEffect: ParticleEffect
    public var effectConfig: VideoEffectConfig
    public var scheduleSlots: [ScheduleSlot]?
    public var playlistBookmarks: [Data]?
    public var wallpaperQueue: [WallpaperQueueEntry]?
    public var automationFailures: [String: WallpaperAutomationFailure] = [:]
    /// `LibraryItem.id`s that library shuffle never picks on this display.
    public var libraryShuffleExcludedIDs: [String] = []
    public var scheduleFallback: WallpaperQueueEntry?
    /// Until this instant the daily schedule leaves the content alone; nil = not reconciled yet.
    public var scheduleSettledUntil: Date?
    public var shufflePlaylist: Bool
    /// Independent of the curated playlist interval; live library membership is never persisted here.
    public var libraryShuffleRotationMinutes: Int = 15
    public static let defaultPlaylistRotationMinutes = 15
    /// nil = use `defaultPlaylistRotationMinutes`.
    public var playlistRotationMinutes: Int?
    public var playlistAutoAdvance = true
    /// Only automatic advances stop at the last entry when off; Next and Previous always wrap.
    public var playlistLoops = true
    /// On = switch at local times that are whole multiples of the interval, counted from midnight.
    public var playlistAlignsToClock = false
    public var playlistCursorIndex: Int?
    /// Starred primary index in the visible list; nil = legacy pin at 0.
    public var playlistPrimaryIndex: Int?
    public var setAsLockScreen: Bool
    public var wallpaperMode: WallpaperMode = .playlist
    public var muted: Bool = true
    public var videoVolume: Double = 1.0
    public var videoColorSpace: VideoColorSpace = .auto
    /// Scene cursor-follow (parallax / pointer shaders). Default on.
    public var sceneMouseInteractionEnabled: Bool = true
    /// Scene hot-zone input over the scene's clickable objects.
    public var sceneClickCaptureEnabled: Bool = true
    public var wpeOrigin: WPEOrigin?

    /// EDID fingerprint fallback when `screenID` churns.
    public var displayFingerprint: String?

    private enum CodingKeys: String, CodingKey {
        case screenID
        case activeWallpaper
        case savedVideoBookmarkData
        case savedVideoPackageEntryName
        case savedHTMLSource
        case savedHTMLConfig
        case savedSceneDescriptor
        case savedSceneCustomizations
        case playbackSpeed
        case fitMode
        case videoDisplayMode
        case sceneSpanGroupID
        case frameRateLimit
        case particleEffect
        case effectConfig
        case scheduleSlots
        case playlistBookmarks
        case wallpaperQueue
        case automationFailures
        case libraryShuffleExcludedIDs
        case scheduleFallback
        case scheduleSettledUntil
        case shufflePlaylist
        case libraryShuffleRotationMinutes
        case playlistRotationMinutes
        case playlistAutoAdvance
        case playlistLoops
        case playlistAlignsToClock
        case playlistCursorIndex
        case playlistPrimaryIndex
        case setAsLockScreen
        case wallpaperMode
        case muted
        case videoVolume
        case videoColorSpace
        case sceneMouseInteractionEnabled
        // Key differs from the property on purpose: values under the old key are never read, so they decode as on.
        case sceneClickCaptureEnabled = "sceneHotZoneInputEnabled"
        case wpeOrigin
        case displayFingerprint
    }

    public init(
        screenID: CGDirectDisplayID,
        wallpaper: WallpaperContent,
        playbackSpeed: Double = 1.0,
        fitMode: VideoFitMode = .aspectFill,
        videoDisplayMode: VideoDisplayMode = .perDisplay,
        // nil → `FrameRateLimit.naturalDefault(for:)`.
        frameRateLimit: FrameRateLimit? = nil,
        particleEffect: ParticleEffect = .none,
        effectConfig: VideoEffectConfig = .default,
        scheduleSlots: [ScheduleSlot]? = nil,
        playlistBookmarks: [Data]? = nil,
        shufflePlaylist: Bool = false,
        playlistRotationMinutes: Int? = nil,
        playlistAutoAdvance: Bool = true,
        playlistLoops: Bool = true,
        playlistCursorIndex: Int? = nil,
        setAsLockScreen: Bool = false,
        savedVideoBookmarkData: Data? = nil,
        savedVideoPackageEntryName: String? = nil
    ) {
        self.screenID = screenID
        activeWallpaper = wallpaper
        self.savedVideoBookmarkData = savedVideoBookmarkData ?? wallpaper.activeVideoBookmarkData
        self.savedVideoPackageEntryName = savedVideoPackageEntryName ?? wallpaper.packageVideoEntryName
        if case let .html(source, config) = wallpaper {
            savedHTMLSource = source
            savedHTMLConfig = config
        }
        self.playbackSpeed = playbackSpeed
        self.fitMode = fitMode
        self.videoDisplayMode = videoDisplayMode
        self.frameRateLimit = frameRateLimit
            ?? FrameRateLimit.naturalDefault(for: wallpaper.wallpaperType)
        self.particleEffect = particleEffect
        self.effectConfig = effectConfig
        self.scheduleSlots = scheduleSlots
        self.playlistBookmarks = playlistBookmarks
        self.shufflePlaylist = shufflePlaylist
        self.playlistRotationMinutes = playlistRotationMinutes
        self.playlistAutoAdvance = playlistAutoAdvance
        self.playlistLoops = playlistLoops
        self.playlistCursorIndex = playlistCursorIndex
        self.setAsLockScreen = setAsLockScreen
    }

    public init(
        screenID: CGDirectDisplayID,
        videoBookmarkData: Data,
        playbackSpeed: Double = 1.0,
        fitMode: VideoFitMode = .aspectFill,
        frameRateLimit: FrameRateLimit = .matchDisplay,
        particleEffect: ParticleEffect = .none,
        effectConfig: VideoEffectConfig = .default,
        scheduleSlots: [ScheduleSlot]? = nil,
        playlistBookmarks: [Data]? = nil,
        shufflePlaylist: Bool = false,
        playlistRotationMinutes: Int? = nil,
        playlistAutoAdvance: Bool = true,
        playlistLoops: Bool = true,
        playlistCursorIndex: Int? = nil,
        setAsLockScreen: Bool = false
    ) {
        self.init(
            screenID: screenID,
            wallpaper: .video(bookmarkData: videoBookmarkData),
            playbackSpeed: playbackSpeed,
            fitMode: fitMode,
            frameRateLimit: frameRateLimit,
            particleEffect: particleEffect,
            effectConfig: effectConfig,
            scheduleSlots: scheduleSlots,
            playlistBookmarks: playlistBookmarks,
            shufflePlaylist: shufflePlaylist,
            playlistRotationMinutes: playlistRotationMinutes,
            playlistAutoAdvance: playlistAutoAdvance,
            playlistLoops: playlistLoops,
            playlistCursorIndex: playlistCursorIndex,
            setAsLockScreen: setAsLockScreen,
            savedVideoBookmarkData: videoBookmarkData
        )
    }

    public var wallpaperType: WallpaperType {
        activeWallpaper.wallpaperType
    }

    /// 0 = the playlist does not advance on its own.
    public var effectivePlaylistRotationMinutes: Int {
        playlistAutoAdvance ? (playlistRotationMinutes ?? Self.defaultPlaylistRotationMinutes) : 0
    }

    public var videoBookmarkData: Data? {
        activeWallpaper.activeVideoBookmarkData ?? savedVideoBookmarkData
    }

    /// Primary spliced at `playlistPrimaryIndex`; nil/OOB → legacy `[primary]+extras`.
    public var combinedPlaylist: [Data] {
        guard let primary = savedVideoBookmarkData else { return [] }
        let extras = playlistBookmarks ?? []
        let total = extras.count + 1
        let target = max(0, min(playlistPrimaryIndex ?? 0, total - 1))
        if target <= 0 {
            return [primary] + extras
        }
        if target >= extras.count {
            return extras + [primary]
        }
        return Array(extras[0 ..< target]) + [primary] + Array(extras[target...])
    }

    public var hasConfiguredVideoSource: Bool {
        if let bookmarkData = activeWallpaper.activeVideoBookmarkData, !bookmarkData.isEmpty {
            return true
        }
        if let savedVideoBookmarkData, !savedVideoBookmarkData.isEmpty {
            return true
        }
        return false
    }

    /// Explicit universal queues work across types; dormant legacy video lists retain their scope.
    public var canNavigatePlaylist: Bool {
        (wallpaperQueue != nil || wallpaperType == .video)
            && wallpaperMode == .playlist && effectiveWallpaperQueue.count > 1
    }

    public var htmlSource: HTMLSource? {
        activeWallpaper.htmlSource
    }

    public var htmlConfig: HTMLConfig? {
        activeWallpaper.htmlConfig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        screenID = try c.decode(UInt32.self, forKey: .screenID)
        playbackSpeed = try c.decodeIfPresent(Double.self, forKey: .playbackSpeed) ?? 1.0
        fitMode = try c.decodeIfPresent(VideoFitMode.self, forKey: .fitMode) ?? .aspectFill
        sceneSpanGroupID = try c.decodeIfPresent(UUID.self, forKey: .sceneSpanGroupID)
        videoDisplayMode = try c.decodeIfPresent(VideoDisplayMode.self, forKey: .videoDisplayMode) ?? .perDisplay
        let decodedFrameRateLimit = try c.decodeIfPresent(FrameRateLimit.self, forKey: .frameRateLimit)
        particleEffect = try c.decodeIfPresent(ParticleEffect.self, forKey: .particleEffect) ?? .none
        effectConfig = try c.decodeIfPresent(VideoEffectConfig.self, forKey: .effectConfig) ?? .default
        scheduleSlots = try c.decodeIfPresent([ScheduleSlot].self, forKey: .scheduleSlots)
        playlistBookmarks = try c.decodeIfPresent([Data].self, forKey: .playlistBookmarks)
        wallpaperQueue = try c.decodeIfPresent([WallpaperQueueEntry].self, forKey: .wallpaperQueue)
        scheduleFallback = try c.decodeIfPresent(WallpaperQueueEntry.self, forKey: .scheduleFallback)
        scheduleSettledUntil = try c.decodeIfPresent(Date.self, forKey: .scheduleSettledUntil)
        shufflePlaylist = try c.decodeIfPresent(Bool.self, forKey: .shufflePlaylist) ?? false
        playlistRotationMinutes = try c.decodeIfPresent(Int.self, forKey: .playlistRotationMinutes)
        playlistCursorIndex = try c.decodeIfPresent(Int.self, forKey: .playlistCursorIndex)
        playlistPrimaryIndex = try c.decodeIfPresent(Int.self, forKey: .playlistPrimaryIndex)
        setAsLockScreen = try c.decodeIfPresent(Bool.self, forKey: .setAsLockScreen) ?? false
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? true
        videoVolume = try Self.clampedVideoVolume(
            c.decodeIfPresent(Double.self, forKey: .videoVolume) ?? 1.0
        )
        videoColorSpace = (try? c.decodeIfPresent(VideoColorSpace.self, forKey: .videoColorSpace)) ?? .auto
        sceneMouseInteractionEnabled = try c.decodeIfPresent(Bool.self, forKey: .sceneMouseInteractionEnabled) ?? true
        sceneClickCaptureEnabled = try c.decodeIfPresent(Bool.self, forKey: .sceneClickCaptureEnabled) ?? true

        automationFailures = try c.decodeIfPresent([String: WallpaperAutomationFailure].self, forKey: .automationFailures) ?? [:]
        libraryShuffleExcludedIDs = try c.decodeIfPresent([String].self, forKey: .libraryShuffleExcludedIDs) ?? []
        wallpaperMode = try c.decodeIfPresent(WallpaperMode.self, forKey: .wallpaperMode) ?? .playlist
        libraryShuffleRotationMinutes = try max(1, c.decodeIfPresent(Int.self, forKey: .libraryShuffleRotationMinutes) ?? 15)

        savedHTMLSource = try c.decodeIfPresent(HTMLSource.self, forKey: .savedHTMLSource)
        savedHTMLConfig = try c.decodeIfPresent(HTMLConfig.self, forKey: .savedHTMLConfig)
        savedSceneDescriptor = try c.decodeIfPresent(SceneDescriptor.self, forKey: .savedSceneDescriptor)
        savedSceneCustomizations = try c.decodeIfPresent([SceneDescriptor].self, forKey: .savedSceneCustomizations) ?? []
        wpeOrigin = (try? c.decodeIfPresent(WPEOrigin.self, forKey: .wpeOrigin)) ?? nil
        displayFingerprint = try c.decodeIfPresent(String.self, forKey: .displayFingerprint)
        // Loose video → nil; refined below when active is packaged.
        savedVideoPackageEntryName = try c.decodeIfPresent(String.self, forKey: .savedVideoPackageEntryName)

        let decodedWallpaper = try c.decode(WallpaperContent.self, forKey: .activeWallpaper)
        activeWallpaper = decodedWallpaper
        // A config written before this key existed records no cap. Resolve it the same way the
        // memberwise init does — per wallpaper type — so the two entry points cannot disagree
        // about what "unset" means (a scene would otherwise decode as uncapped, never .fps30).
        frameRateLimit = decodedFrameRateLimit
            ?? FrameRateLimit.naturalDefault(for: decodedWallpaper.wallpaperType)
        savedVideoBookmarkData = try c.decodeIfPresent(Data.self, forKey: .savedVideoBookmarkData)
            ?? decodedWallpaper.activeVideoBookmarkData
        if savedVideoPackageEntryName == nil {
            savedVideoPackageEntryName = decodedWallpaper.packageVideoEntryName
        }
        if savedHTMLSource == nil, case let .html(source, config) = decodedWallpaper {
            savedHTMLSource = source
            savedHTMLConfig = config
        }
        if savedSceneDescriptor == nil, case let .scene(descriptor) = decodedWallpaper {
            savedSceneDescriptor = descriptor
        }
        playlistLoops = try c.decodeIfPresent(Bool.self, forKey: .playlistLoops) ?? true
        playlistAlignsToClock = try c.decodeIfPresent(Bool.self, forKey: .playlistAlignsToClock) ?? false
        // Without the key, a list of two or more with no interval was manual. Runs last: older video lists exist only in the bookmark fields.
        playlistAutoAdvance = try c.decodeIfPresent(Bool.self, forKey: .playlistAutoAdvance)
            ?? ((playlistRotationMinutes ?? 0) > 0 || effectiveWallpaperQueue.count < 2)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(screenID, forKey: .screenID)
        try c.encode(activeWallpaper, forKey: .activeWallpaper)
        try c.encodeIfPresent(savedVideoBookmarkData, forKey: .savedVideoBookmarkData)
        try c.encodeIfPresent(savedVideoPackageEntryName, forKey: .savedVideoPackageEntryName)
        try c.encodeIfPresent(savedHTMLSource, forKey: .savedHTMLSource)
        try c.encodeIfPresent(savedHTMLConfig, forKey: .savedHTMLConfig)
        try c.encodeIfPresent(savedSceneDescriptor, forKey: .savedSceneDescriptor)
        if !savedSceneCustomizations.isEmpty {
            try c.encode(savedSceneCustomizations, forKey: .savedSceneCustomizations)
        }
        try c.encode(playbackSpeed, forKey: .playbackSpeed)
        try c.encode(fitMode, forKey: .fitMode)
        try c.encode(videoDisplayMode, forKey: .videoDisplayMode)
        try c.encodeIfPresent(sceneSpanGroupID, forKey: .sceneSpanGroupID)
        try c.encode(frameRateLimit, forKey: .frameRateLimit)
        try c.encode(particleEffect, forKey: .particleEffect)
        try c.encode(effectConfig, forKey: .effectConfig)
        try c.encodeIfPresent(scheduleSlots, forKey: .scheduleSlots)
        try c.encodeIfPresent(playlistBookmarks, forKey: .playlistBookmarks)
        try c.encodeIfPresent(wallpaperQueue, forKey: .wallpaperQueue)
        if !automationFailures.isEmpty {
            try c.encode(automationFailures, forKey: .automationFailures)
        }
        if !libraryShuffleExcludedIDs.isEmpty {
            try c.encode(libraryShuffleExcludedIDs, forKey: .libraryShuffleExcludedIDs)
        }
        try c.encodeIfPresent(scheduleFallback, forKey: .scheduleFallback)
        try c.encodeIfPresent(scheduleSettledUntil, forKey: .scheduleSettledUntil)
        try c.encode(shufflePlaylist, forKey: .shufflePlaylist)
        try c.encodeIfPresent(playlistRotationMinutes, forKey: .playlistRotationMinutes)
        try c.encode(playlistAutoAdvance, forKey: .playlistAutoAdvance)
        try c.encode(playlistLoops, forKey: .playlistLoops)
        try c.encode(playlistAlignsToClock, forKey: .playlistAlignsToClock)
        try c.encodeIfPresent(playlistCursorIndex, forKey: .playlistCursorIndex)
        try c.encodeIfPresent(playlistPrimaryIndex, forKey: .playlistPrimaryIndex)
        try c.encode(setAsLockScreen, forKey: .setAsLockScreen)
        try c.encode(wallpaperMode, forKey: .wallpaperMode)
        try c.encode(libraryShuffleRotationMinutes, forKey: .libraryShuffleRotationMinutes)
        try c.encode(muted, forKey: .muted)
        try c.encode(videoVolume, forKey: .videoVolume)
        try c.encode(videoColorSpace, forKey: .videoColorSpace)
        try c.encode(sceneMouseInteractionEnabled, forKey: .sceneMouseInteractionEnabled)
        try c.encode(sceneClickCaptureEnabled, forKey: .sceneClickCaptureEnabled)
        try c.encodeIfPresent(wpeOrigin, forKey: .wpeOrigin)
        try c.encodeIfPresent(displayFingerprint, forKey: .displayFingerprint)
    }

    private static func clampedVideoVolume(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, 0), 1)
    }

    public mutating func setHTMLWallpaper(source: HTMLSource, config: HTMLConfig = .default) {
        sceneSpanGroupID = nil
        preserveCurrentVideoBookmarkIfNeeded()
        savedHTMLSource = source
        savedHTMLConfig = config
        activeWallpaper = .html(source: source, config: config)
    }

    /// Must run on the load path: without it, editing or deleting a preset would leave
    /// every screen still rendering the values it captured.
    public func refreshingScenePresets(in library: [String: ScenePreset]) -> ScreenConfiguration {
        var refreshed = self
        if case let .scene(descriptor) = activeWallpaper {
            refreshed.activeWallpaper = .scene(descriptor.refreshingPresetSnapshot(in: library))
        }
        if let saved = savedSceneDescriptor {
            refreshed.savedSceneDescriptor = saved.refreshingPresetSnapshot(in: library)
        }
        refreshed.savedSceneCustomizations = savedSceneCustomizations.map { $0.refreshingPresetSnapshot(in: library) }
        refreshed.wallpaperQueue = wallpaperQueue?.map { $0.refreshingScenePresets(in: library) }
        refreshed.scheduleFallback = scheduleFallback?.refreshingScenePresets(in: library)
        refreshed.scheduleSlots = scheduleSlots?.map { slot in
            var slot = slot
            slot.wallpaper = slot.wallpaper?.refreshingScenePresets(in: library)
            return slot
        }
        return refreshed
    }

    public mutating func setSceneWallpaper(_ descriptor: SceneDescriptor, origin: WPEOrigin?) {
        sceneSpanGroupID = nil
        rememberCurrentSceneCustomization()
        preserveCurrentVideoBookmarkIfNeeded()
        preserveCurrentHTMLIfNeeded()
        let resolved = rememberedLook(of: descriptor)
        activeWallpaper = .scene(resolved)
        wpeOrigin = origin
        savedSceneDescriptor = resolved
    }

    /// For a configuration just created on a display whose wallpaper was cleared. Its scene slots
    /// are resolved first: remembering the bare descriptor `init` put there would replace the look.
    public func adoptingClearedSceneCustomizations(_ remembered: [SceneDescriptor]) -> ScreenConfiguration {
        var adopted = self
        adopted.savedSceneCustomizations = remembered
        if case let .scene(descriptor) = activeWallpaper {
            adopted.activeWallpaper = .scene(adopted.rememberedLook(of: descriptor))
        }
        adopted.savedSceneDescriptor = savedSceneDescriptor.map { adopted.rememberedLook(of: $0) }
        return adopted
    }

    private func rememberedLook(of descriptor: SceneDescriptor) -> SceneDescriptor {
        // Both layers travel together: restoring the increment without the preset it was
        // authored against would apply the edits to bare scene defaults.
        guard descriptor.propertyOverrides.isEmpty,
              descriptor.presetID == nil,
              let saved = savedSceneCustomizations.last(where: { $0.isSameScene(as: descriptor) }),
              !saved.propertyOverrides.isEmpty || saved.presetID != nil else { return descriptor }
        return descriptor
            .withPresetLayer(id: saved.presetID, snapshot: saved.presetSnapshot)
            .withPropertyOverrides(saved.propertyOverrides)
    }

    public mutating func rememberCurrentSceneCustomization() {
        // Migrate the old slot before recording the active scene; the active descriptor wins.
        if let savedSceneDescriptor {
            rememberSceneCustomization(savedSceneDescriptor)
        }
        if case let .scene(current) = activeWallpaper {
            rememberSceneCustomization(current)
        }
    }

    private mutating func rememberSceneCustomization(_ descriptor: SceneDescriptor) {
        savedSceneCustomizations.removeAll { $0.isSameScene(as: descriptor) }
        savedSceneCustomizations.append(descriptor)
    }

    @discardableResult
    public mutating func activateSavedVideoWallpaper() -> Bool {
        let bookmarkData: Data
        let packageEntryName: String?
        if let saved = savedVideoBookmarkData {
            bookmarkData = saved
            packageEntryName = savedVideoPackageEntryName
        } else if let active = activeWallpaper.activeVideoBookmarkData {
            bookmarkData = active
            packageEntryName = activeWallpaper.packageVideoEntryName
        } else {
            return false
        }
        sceneSpanGroupID = nil
        preserveCurrentHTMLIfNeeded()
        activeWallpaper = .video(bookmarkData: bookmarkData, packageEntryName: packageEntryName)
        savedVideoBookmarkData = bookmarkData
        savedVideoPackageEntryName = packageEntryName
        playlistCursorIndex = 0
        return true
    }

    @discardableResult
    public mutating func activateSavedHTMLWallpaper() -> Bool {
        guard let source = savedHTMLSource else { return false }
        let config = savedHTMLConfig ?? .default
        sceneSpanGroupID = nil
        preserveCurrentVideoBookmarkIfNeeded()
        activeWallpaper = .html(source: source, config: config)
        return true
    }

    /// Packaged entry name when bookmark → `scene.pkg`; nil for a loose file.
    public mutating func replacePrimaryVideo(bookmarkData: Data, packageEntryName: String? = nil) {
        sceneSpanGroupID = nil
        preserveCurrentHTMLIfNeeded()
        savedVideoBookmarkData = bookmarkData
        savedVideoPackageEntryName = packageEntryName
        activeWallpaper = .video(bookmarkData: bookmarkData, packageEntryName: packageEntryName)
        playlistCursorIndex = 0
        playlistPrimaryIndex = nil
    }

    private mutating func preserveCurrentVideoBookmarkIfNeeded() {
        if savedVideoBookmarkData == nil {
            savedVideoBookmarkData = activeWallpaper.activeVideoBookmarkData
            savedVideoPackageEntryName = activeWallpaper.packageVideoEntryName
        }
    }

    private mutating func preserveCurrentHTMLIfNeeded() {
        if case let .html(source, config) = activeWallpaper {
            savedHTMLSource = source
            savedHTMLConfig = config
        }
    }

    public func withUpdatedActiveBookmark(_ bookmarkData: Data) -> ScreenConfiguration {
        var copy = self
        let oldActive = copy.activeWallpaper.activeVideoBookmarkData

        if case let .video(_, packageEntryName) = copy.activeWallpaper {
            // Same logical video: keep package entry (avoid raw-pkg downgrade).
            copy.activeWallpaper = .video(bookmarkData: bookmarkData, packageEntryName: packageEntryName)
        }

        guard let oldActive else { return copy }
        copy.wallpaperQueue = copy.wallpaperQueue?.map { $0.replacingVideoBookmark(oldActive, with: bookmarkData) }
        copy.scheduleFallback = copy.scheduleFallback?.replacingVideoBookmark(oldActive, with: bookmarkData)
        copy.scheduleSlots = copy.scheduleSlots?.map { slot in
            var slot = slot
            slot.wallpaper = slot.wallpaper?.replacingVideoBookmark(oldActive, with: bookmarkData)
            return slot
        }

        if oldActive == copy.savedVideoBookmarkData {
            copy.savedVideoBookmarkData = bookmarkData
            return copy
        }

        if var additional = copy.playlistBookmarks,
           let index = additional.firstIndex(of: oldActive) {
            additional[index] = bookmarkData
            copy.playlistBookmarks = additional
            return copy
        }

        if var slots = copy.scheduleSlots {
            for index in slots.indices where slots[index].videoBookmarkData == oldActive {
                slots[index].videoBookmarkData = bookmarkData
                copy.scheduleSlots = slots
                return copy
            }
        }

        return copy
    }

    /// CAS local-HTML grant on active + saved sources. `nil` if user re-granted
    /// after resolve started — callers must not overwrite that newer choice.
    public func replacingHTMLBookmark(
        matching original: Data,
        with refreshed: Data
    ) -> ScreenConfiguration? {
        var copy = self
        var didReplace = false

        if let savedHTMLSource = copy.savedHTMLSource,
           let updated = savedHTMLSource.replacingLocalBookmark(
               matching: original,
               with: refreshed
           ) {
            copy.savedHTMLSource = updated
            didReplace = true
        }
        if case let .html(source, config) = copy.activeWallpaper,
           let updated = source.replacingLocalBookmark(
               matching: original,
               with: refreshed
           ) {
            copy.activeWallpaper = .html(source: updated, config: config)
            didReplace = true
        }
        copy.wallpaperQueue = copy.wallpaperQueue?.map { $0.replacingHTMLBookmark(original, with: refreshed) }
        copy.scheduleFallback = copy.scheduleFallback?.replacingHTMLBookmark(original, with: refreshed)
        copy.scheduleSlots = copy.scheduleSlots?.map { slot in
            var slot = slot
            slot.wallpaper = slot.wallpaper?.replacingHTMLBookmark(original, with: refreshed)
            return slot
        }
        didReplace = didReplace || copy.wallpaperQueue != wallpaperQueue
            || copy.scheduleFallback != scheduleFallback || copy.scheduleSlots != scheduleSlots

        return didReplace ? copy : nil
    }

    public func replacingWPEOriginBookmark(
        workshopID: String,
        matching original: Data,
        with refreshed: Data
    ) -> ScreenConfiguration? {
        guard let origin = wpeOrigin,
              origin.workshopID == workshopID,
              let updatedOrigin = origin.replacingSourceFolderBookmark(
                  matching: original,
                  with: refreshed
              ) else { return nil }

        var copy = self
        copy.wpeOrigin = updatedOrigin
        if let updatedHTML = copy.replacingHTMLBookmark(
            matching: original,
            with: refreshed
        ) {
            copy = updatedHTML
        }
        return copy
    }

    /// nil when nothing here references an origin `matches` accepts.
    public func repointingWPEOrigin(
        where matches: (WPEOrigin) -> Bool,
        to origin: WPEOrigin,
        content replacement: WallpaperContent
    ) -> ScreenConfiguration? {
        func repoint(_ entry: WallpaperQueueEntry) -> WallpaperQueueEntry {
            entry.repointingWPEOrigin(where: matches, to: origin, content: replacement) ?? entry
        }
        var copy = self
        if let current = wpeOrigin, matches(current) {
            let active = activeWallpaper.repointed(to: replacement)
            copy.wpeOrigin = origin
            copy.activeWallpaper = active
            if let old = activeWallpaper.activeVideoBookmarkData, savedVideoBookmarkData == old,
               let new = active.activeVideoBookmarkData {
                copy.savedVideoBookmarkData = new
                copy.savedVideoPackageEntryName = active.packageVideoEntryName
            }
            if let old = activeWallpaper.htmlSource, savedHTMLSource == old, case let .html(source, config) = active {
                copy.savedHTMLSource = source
                copy.savedHTMLConfig = config
            }
            if let old = activeWallpaper.sceneDescriptor, let saved = savedSceneDescriptor, saved.isSameScene(as: old),
               case .scene = active {
                copy.savedSceneDescriptor = WallpaperContent.scene(saved).repointed(to: active).sceneDescriptor
            }
        }
        copy.wallpaperQueue = wallpaperQueue?.map(repoint)
        copy.scheduleFallback = scheduleFallback.map(repoint)
        copy.scheduleSlots = scheduleSlots?.map { slot in
            var slot = slot
            slot.wallpaper = slot.wallpaper.map(repoint)
            return slot
        }
        copy.automationFailures = automationFailures.mapValues { failure in
            var failure = failure
            failure.entry = repoint(failure.entry)
            return failure
        }
        return copy == self ? nil : copy
    }
}
