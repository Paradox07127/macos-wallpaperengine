import CoreGraphics
import Foundation
import LiveWallpaperCore

struct WallpaperURLCommand: Equatable {
    enum Action: Equatable {
        case pause, resume, next
        case set(id: String)
        case togglePlayback, previous, cyclePlaybackOrder, toggleMute, toggleMouseInteraction, toggleWallpapers
    }

    enum Display: Equatable {
        case number(Int)
        case name(String)
        case fingerprint(String)
        case id(CGDirectDisplayID)
    }

    enum Outcome: Equatable {
        case applied, noDisplay, notApplicable
    }

    let action: Action
    let display: Display?

    init(action: Action, display: Display?) {
        self.action = action
        self.display = display
    }

    init?(url: URL) {
        guard url.absoluteString.count <= 1024,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            Logger.warning("Ignoring wallpaper URL command: URL is too long or malformed", category: .general)
            return nil
        }
        let query = components.queryItems ?? []
        let value = { (name: String) in query.first { $0.name == name }?.value }
        switch components.host?.lowercased() {
        case "pause": action = .pause
        case "resume": action = .resume
        case "next": action = .next
        case "set":
            guard let id = value("id"), !id.isEmpty else {
                Logger.warning("Ignoring wallpaper URL command: set needs a non-empty id", category: .general)
                return nil
            }
            action = .set(id: id)
        default:
            Logger.warning("Ignoring wallpaper URL command: unsupported command", category: .general)
            return nil
        }
        display = value("display").map { raw in
            guard let number = Int(raw), number >= 1 else { return .name(raw) }
            return .number(number)
        }
    }
}

extension ScreenManager {
    @discardableResult
    func perform(_ command: WallpaperURLCommand) -> WallpaperURLCommand.Outcome {
        guard !isTerminating else { return .notApplicable }
        let leftToRight = screens.sorted { $0.frame.minX < $1.frame.minX }
        let targets: [Screen] = switch command.display {
        case nil: screens
        case let .number(number): leftToRight.indices.contains(number - 1) ? [leftToRight[number - 1]] : []
        case let .name(name): leftToRight.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }.map { [$0] } ?? []
        case let .fingerprint(fingerprint): screens.filter { $0.displayFingerprint == fingerprint }
        case let .id(id): screens.filter { $0.id == id }
        }
        guard !targets.isEmpty else {
            Logger.warning("Wallpaper URL command names no connected display", category: .screenManager)
            return .noDisplay
        }
        let applied: Bool
        switch command.action {
        case .pause, .resume:
            let controllable = targets.filter { $0.playbackController != nil || configurationStore.get(for: $0.id) != nil }
            for screen in controllable {
                if screen.playbackController != nil {
                    setPlayback(playing: command.action == .resume, for: screen)
                } else {
                    persistUserPause(command.action == .pause, for: screen)
                }
            }
            applied = !controllable.isEmpty
        case .togglePlayback:
            if command.display == nil {
                applied = togglePlayback()
            } else {
                applied = targets.map(togglePlayback(for:)).contains(true)
            }
        case .next:
            var advanced = false
            for screen in targets {
                let config = getConfiguration(for: screen)
                switch config?.wallpaperMode {
                case .playlist where featureCatalog.isEnabled(.playlists) && config?.canNavigatePlaylist == true: advancePlaylist(for: screen)
                case .libraryShuffle: advanceLibraryShuffle(for: screen)
                default: continue
                }
                advanced = true
            }
            applied = advanced
        case .previous:
            var regressed = false
            for screen in targets {
                let config = getConfiguration(for: screen)
                switch config?.wallpaperMode {
                case .playlist where featureCatalog.isEnabled(.playlists) && config?.canNavigatePlaylist == true: regressPlaylist(for: screen)
                case .libraryShuffle: regressLibraryShuffle(for: screen)
                default: continue
                }
                regressed = true
            }
            applied = regressed
        case .cyclePlaybackOrder:
            let ordered = targets.filter { playbackOrder(for: $0)?.next != nil }
            ordered.forEach(cyclePlaybackOrder(for:))
            applied = !ordered.isEmpty
        case .toggleMute:
            applied = toggleMute(on: targets)
        case .toggleMouseInteraction:
            applied = toggleMouseInteraction(on: targets)
        case .toggleWallpapers:
            setWallpapersEnabled(!wallpapersGloballyEnabled)
            applied = true
        case let .set(id):
            let item = SavedLibraryModel.catalogSnapshot(inputs: .live(screenManager: self)).items.first { $0.id == id }
            guard let item, let intent = ModalActions.intent(for: item) else {
                Logger.warning("Wallpaper URL command names no applicable library item", category: .screenManager)
                return .notApplicable
            }
            let router = ApplyRouter(manager: self, bookmarks: .shared, sceneCapable: featureCatalog.isEnabled(.scene))
            Task {
                for screen in targets {
                    let report = await router.apply(intent, to: screen)
                    if report.outcome != .applied {
                        Logger.warning("Wallpaper URL command did not apply on display \(screen.id)", category: .screenManager)
                    }
                }
            }
            applied = true
        }
        return applied ? .applied : .notApplicable
    }

    @discardableResult
    func toggleMute(on targets: [Screen]) -> Bool {
        let audible = targets.filter { [.video, .scene].contains(getConfiguration(for: $0)?.wallpaperType) }
        let mutedStates = audible.compactMap { getConfiguration(for: $0)?.muted }
        guard !mutedStates.isEmpty else { return false }
        let newMuted = mutedStates.contains(false)
        for screen in audible {
            updateMuted(newMuted, for: screen)
        }
        return true
    }

    @discardableResult
    func toggleMouseInteraction(on targets: [Screen]) -> Bool {
        let states: [Bool] = targets.compactMap { screen in
            guard let config = getConfiguration(for: screen) else { return nil }
            switch config.wallpaperType {
            case .scene: return config.sceneMouseInteractionEnabled
            case .html: return config.htmlConfig?.allowMouseInteraction
            default: return nil
            }
        }
        guard !states.isEmpty else { return false }
        let newEnabled = !states.contains(true)
        var changed = false
        for screen in targets {
            guard let config = getConfiguration(for: screen) else { continue }
            switch config.wallpaperType {
            case .scene:
                updateSceneMouseInteraction(newEnabled, for: screen)
                changed = true
            case .html:
                if var html = config.htmlConfig,
                   !newEnabled || UserDefaults.appScoped().bool(forKey: webInteractionAcknowledgedKey) {
                    html.allowMouseInteraction = newEnabled
                    updateHTMLConfig(html, for: screen)
                    changed = true
                }
            default:
                break
            }
        }
        return changed
    }
}
