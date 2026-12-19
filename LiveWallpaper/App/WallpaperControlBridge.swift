import CoreGraphics
import LiveWallpaperCore

@MainActor
final class WallpaperControlBridge: WallpaperControlling {
    private weak var manager: ScreenManager?

    init(manager: ScreenManager) {
        self.manager = manager
    }

    func controlState(for displayID: CGDirectDisplayID) -> WallpaperControlState? {
        guard let manager, let screen = manager.screens.first(where: { $0.id == displayID }),
              let config = manager.getConfiguration(for: screen) else { return nil }
        let summary = manager.wallpaperSummary(for: screen)
        let steps: (previous: Bool, next: Bool) = switch config.wallpaperMode {
        case .libraryShuffle: (!manager.libraryShuffleDeck(for: screen).played.isEmpty, true)
        case .playlist where manager.featureCatalog.isEnabled(.playlists) && config.canNavigatePlaylist: (true, true)
        default: (false, false)
        }
        let name = summary.wallpaperType == .scene ? config.wpeOrigin?.title : nil
        let queueCount = config.effectiveWallpaperQueue.count
        let stopsAtLastEntry = !config.playlistLoops && !config.shufflePlaylist
            && max(0, min(config.playlistCursorIndex ?? 0, queueCount - 1)) == queueCount - 1
        let mouseInteraction: Bool? = switch config.wallpaperType {
        case .scene: config.sceneMouseInteractionEnabled
        case .html: config.htmlConfig?.allowMouseInteraction
        default: nil
        }
        return WallpaperControlState(
            displayName: screen.name,
            wallpaperName: [name, manager.wallpaperDisplayName(for: screen)].compactMap(\.self).first { !$0.isEmpty },
            isPlaying: summary.activity == .active,
            intendsToPlay: screen.playbackController?.userIntendsToPlay == true,
            canTogglePlayback: summary.supportsPlaybackControl,
            hasPrevious: steps.previous,
            hasNext: steps.next,
            order: manager.playbackOrder(for: screen),
            muted: [.video, .scene].contains(config.wallpaperType) ? config.muted : nil,
            mouseInteraction: mouseInteraction,
            rotation: config.wallpaperMode == .libraryShuffle || config.canNavigatePlaylist && !stopsAtLastEntry
                ? manager.automationCoordinator.rotationInterval(for: screen.id, configuration: config) : nil
        )
    }

    func perform(_ action: WallpaperControlAction, on displayID: CGDirectDisplayID) {
        guard let manager, let screen = manager.screens.first(where: { $0.id == displayID }) else { return }
        let command: WallpaperURLCommand.Action
        switch action {
        case .togglePlayback: command = .togglePlayback
        case .previous: command = .previous
        case .next: command = .next
        case .cyclePlaybackOrder: command = .cyclePlaybackOrder
        case .toggleMute: command = .toggleMute
        case .toggleMouseInteraction: command = .toggleMouseInteraction
        case let .openSettings(anchor):
            DesktopSettingsPanel.shared.show(for: screen, manager: manager, anchor: anchor)
            return
        }
        manager.perform(WallpaperURLCommand(action: command, display: .id(screen.id)))
    }
}
