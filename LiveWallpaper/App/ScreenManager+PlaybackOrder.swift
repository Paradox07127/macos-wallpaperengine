import LiveWallpaperCore

enum PlaybackOrder: Equatable {
    case sequential, shuffled, manual

    init(_ config: ScreenConfiguration) {
        self = !config.playlistAutoAdvance ? .manual : config.shufflePlaylist ? .shuffled : .sequential
    }

    var next: PlaybackOrder {
        switch self {
        case .sequential: .shuffled
        case .shuffled: .manual
        case .manual: .sequential
        }
    }
}

extension ScreenManager {
    func playbackOrder(for screen: Screen) -> PlaybackOrder? {
        guard featureCatalog.isEnabled(.playlists), let config = getConfiguration(for: screen),
              config.canNavigatePlaylist else { return nil }
        return PlaybackOrder(config)
    }

    func cyclePlaybackOrder(for screen: Screen) {
        guard let order = playbackOrder(for: screen)?.next, let config = getConfiguration(for: screen) else { return }
        updateWallpaperAutomation(
            queue: config.effectiveWallpaperQueue, slots: config.scheduleSlots ?? [], fallback: config.scheduleFallback,
            mode: config.wallpaperMode, rotationMinutes: config.playlistRotationMinutes,
            autoAdvance: order != .manual, loops: config.playlistLoops, alignsToClock: config.playlistAlignsToClock,
            shuffle: order == .manual ? config.shufflePlaylist : order == .shuffled,
            libraryShuffleRotationMinutes: config.libraryShuffleRotationMinutes,
            libraryShuffleExcludedIDs: config.libraryShuffleExcludedIDs, for: screen
        )
    }
}
