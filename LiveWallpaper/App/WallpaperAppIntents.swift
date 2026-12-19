import AppIntents
import LiveWallpaperCore

struct WallpaperDisplayEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Display"
    static let defaultQuery = WallpaperDisplayQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name)) }
}

struct WallpaperDisplayQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [WallpaperDisplayEntity] {
        guard AppDelegate.current?.screenManager != nil else {
            return identifiers.map { WallpaperDisplayEntity(id: $0, name: $0) }
        }
        return connected().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [WallpaperDisplayEntity] {
        connected()
    }

    @MainActor
    private func connected() -> [WallpaperDisplayEntity] {
        (AppDelegate.current?.screenManager?.screens ?? []).map {
            WallpaperDisplayEntity(id: $0.displayFingerprint, name: $0.name)
        }
    }
}

enum WallpaperCommandIntentError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case noDisplay, notApplicable

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noDisplay: "No connected display matches this command."
        case .notApplicable: "The wallpaper cannot carry out this command right now."
        }
    }

    static func check(_ outcomeOrQueued: WallpaperURLCommand.Outcome?) throws {
        switch outcomeOrQueued {
        case .noDisplay?: throw noDisplay
        case .notApplicable?: throw notApplicable
        case .applied?, nil: return
        }
    }
}

protocol WallpaperCommandIntent: AppIntent {
    static var action: WallpaperURLCommand.Action { get }
    var display: WallpaperDisplayEntity? { get }
}

@MainActor
extension WallpaperCommandIntent {
    func perform() async throws -> some IntentResult {
        try WallpaperCommandIntentError.check(
            AppDelegate.current?.receive(WallpaperURLCommand(action: Self.action, display: display.map { .fingerprint($0.id) }))
        )
        return .result()
    }
}

struct PauseWallpaperIntent: WallpaperCommandIntent {
    static let title: LocalizedStringResource = "Pause"
    static let action = WallpaperURLCommand.Action.pause
    @Parameter(title: "Display") var display: WallpaperDisplayEntity?
}

struct ResumeWallpaperIntent: WallpaperCommandIntent {
    static let title: LocalizedStringResource = "Resume"
    static let action = WallpaperURLCommand.Action.resume
    @Parameter(title: "Display") var display: WallpaperDisplayEntity?
}

struct ToggleWallpaperPlaybackIntent: WallpaperCommandIntent {
    static let title: LocalizedStringResource = "Play or pause"
    static let action = WallpaperURLCommand.Action.togglePlayback
    @Parameter(title: "Display") var display: WallpaperDisplayEntity?
}

struct NextWallpaperIntent: WallpaperCommandIntent {
    static let title: LocalizedStringResource = "Next Wallpaper"
    static let action = WallpaperURLCommand.Action.next
    @Parameter(title: "Display") var display: WallpaperDisplayEntity?
}

struct PreviousWallpaperIntent: WallpaperCommandIntent {
    static let title: LocalizedStringResource = "Previous Wallpaper"
    static let action = WallpaperURLCommand.Action.previous
    @Parameter(title: "Display") var display: WallpaperDisplayEntity?
}

struct ChangePlaybackOrderIntent: WallpaperCommandIntent {
    static let title: LocalizedStringResource = "Change Playback Order"
    static let action = WallpaperURLCommand.Action.cyclePlaybackOrder
    @Parameter(title: "Display") var display: WallpaperDisplayEntity?
}

struct ToggleWallpaperMuteIntent: WallpaperCommandIntent {
    static let title: LocalizedStringResource = "Toggle Mute"
    static let action = WallpaperURLCommand.Action.toggleMute
    @Parameter(title: "Display") var display: WallpaperDisplayEntity?
}

struct ToggleWallpaperInteractionIntent: WallpaperCommandIntent {
    static let title: LocalizedStringResource = "Toggle Interaction"
    static let action = WallpaperURLCommand.Action.toggleMouseInteraction
    @Parameter(title: "Display") var display: WallpaperDisplayEntity?
}

struct ToggleWallpapersIntent: AppIntent {
    static let title: LocalizedStringResource = "Show / Hide All Wallpapers"

    @MainActor
    func perform() async throws -> some IntentResult {
        try WallpaperCommandIntentError.check(AppDelegate.current?.receive(WallpaperURLCommand(action: .toggleWallpapers, display: nil)))
        return .result()
    }
}
