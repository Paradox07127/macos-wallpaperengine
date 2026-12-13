import Foundation
import AppKit
import SwiftUI

/// Adding a case requires a default in `defaultBinding(for:)` and a branch in
/// `GlobalShortcutManager.dispatchHotKey(signatureID:)`.
public enum GlobalShortcutAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case togglePlayback
    case togglePlaybackUnderPointer
    case nextWallpaper
    case previousWallpaper
    case toggleMute
    case toggleMouseInteraction
    case toggleWallpapers
    case reloadWallpapers
    case openMainWindow = "openSettings"

    public var id: String { rawValue }

    /// Dictionary key for `GlobalSettings.globalShortcuts`. Decoupled from `RawValue` so a
    /// case rename can keep the wire format stable.
    public typealias RawAction = String

    public var rawAction: RawAction { rawValue }

    public var displayNameKey: LocalizedStringKey {
        switch self {
        case .togglePlayback:
            "Play / Pause All Wallpapers"
        case .togglePlaybackUnderPointer:
            "Pause / Resume Display Under Pointer"
        case .nextWallpaper:
            "Next Wallpaper (Active Display)"
        case .previousWallpaper:
            "Previous Wallpaper (Active Display)"
        case .toggleMute:
            "Toggle Mute"
        case .toggleMouseInteraction:
            "Toggle Interaction"
        case .toggleWallpapers:
            "Show / Hide All Wallpapers"
        case .reloadWallpapers:
            "Reload All Wallpapers"
        case .openMainWindow:
            "Open Loomscreen"
        }
    }

    public var displayName: String {
        switch self {
        case .togglePlayback:
            String(localized: "Play / Pause All Wallpapers", bundle: .appLanguage)
        case .togglePlaybackUnderPointer:
            String(localized: "Pause / Resume Display Under Pointer", bundle: .appLanguage)
        case .nextWallpaper:
            String(localized: "Next Wallpaper (Active Display)", bundle: .appLanguage)
        case .previousWallpaper:
            String(localized: "Previous Wallpaper (Active Display)", bundle: .appLanguage)
        case .toggleMute:
            String(localized: "Toggle Mute", bundle: .appLanguage)
        case .toggleMouseInteraction:
            String(localized: "Toggle Interaction", bundle: .appLanguage)
        case .toggleWallpapers:
            String(localized: "Show / Hide All Wallpapers", bundle: .appLanguage)
        case .reloadWallpapers:
            String(localized: "Reload All Wallpapers", bundle: .appLanguage)
        case .openMainWindow:
            String(localized: "Open Loomscreen", bundle: .appLanguage)
        }
    }

    public var displayDescriptionKey: LocalizedStringKey {
        displayDescriptionKey(sceneCapable: true)
    }

    /// `sceneCapable` = the build renders scenes; false (Lite) drops scenes from the copy.
    public func displayDescriptionKey(sceneCapable: Bool) -> LocalizedStringKey {
        switch self {
        case .togglePlayback:
            "Pause every active wallpaper, or resume them all."
        case .togglePlaybackUnderPointer:
            "Pause or resume the wallpaper on the display under the cursor."
        case .nextWallpaper:
            "Advance the playlist on the display under the cursor."
        case .previousWallpaper:
            "Step the playlist back on the display under the cursor."
        case .toggleMute:
            sceneCapable ? "Mute or unmute video and scene wallpapers." : "Mute or unmute video wallpapers."
        case .toggleMouseInteraction:
            sceneCapable
                ? "Controls cursor tracking in scenes and mouse interaction on web pages."
                : "Controls mouse interaction on web pages."
        case .toggleWallpapers:
            "Hide every wallpaper to reveal the desktop, or bring them back."
        case .reloadWallpapers:
            "Force every display to re-render its wallpaper."
        case .openMainWindow:
            "Bring the Loomscreen window to the front."
        }
    }

    public static func binding(
        for action: GlobalShortcutAction,
        overrides: [RawAction: GlobalShortcutBinding?]
    ) -> GlobalShortcutBinding? {
        if overrides.keys.contains(action.rawAction) {
            return overrides[action.rawAction] ?? nil
        }
        guard let fallback = defaultBinding(for: action), !overrides.values.contains(fallback) else { return nil }
        return fallback
    }

    public static func defaultBinding(for action: GlobalShortcutAction) -> GlobalShortcutBinding? {
        switch action {
        case .togglePlayback:
            GlobalShortcutBinding(keyCode: 49, modifiers: [.control, .shift])
        case .togglePlaybackUnderPointer:
            GlobalShortcutBinding(keyCode: 35, modifiers: [.control, .shift])
        case .nextWallpaper:
            GlobalShortcutBinding(keyCode: 124, modifiers: [.control, .shift])
        case .previousWallpaper:
            GlobalShortcutBinding(keyCode: 123, modifiers: [.control, .shift])
        case .toggleMute:
            GlobalShortcutBinding(keyCode: 46, modifiers: [.control, .shift])
        case .toggleMouseInteraction:
            GlobalShortcutBinding(keyCode: 34, modifiers: [.control, .shift])
        case .toggleWallpapers:
            GlobalShortcutBinding(keyCode: 4, modifiers: [.control, .shift])
        case .reloadWallpapers:
            GlobalShortcutBinding(keyCode: 15, modifiers: [.control, .shift])
        case .openMainWindow:
            GlobalShortcutBinding(keyCode: 43, modifiers: [.control, .shift])
        }
    }
}

/// Carbon virtual keyCode + platform-independent modifiers (mapped in GlobalShortcutManager).
public struct GlobalShortcutBinding: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: ModifierSet

    public init(keyCode: UInt32, modifiers: ModifierSet) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public struct ModifierSet: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt32

        public init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        public static let command  = ModifierSet(rawValue: 1 << 0)
        public static let option   = ModifierSet(rawValue: 1 << 1)
        public static let control  = ModifierSet(rawValue: 1 << 2)
        public static let shift    = ModifierSet(rawValue: 1 << 3)
    }

    /// Human-readable form, e.g. `⌃⇧Space`, with character keys named by the US layout.
    public var displayString: String {
        displayString(layoutCharacter: { _ in nil })
    }

    public func displayString(layoutCharacter: (UInt32) -> String?) -> String {
        var symbols = ""
        if modifiers.contains(.control) {
            symbols += "⌃"
        }
        if modifiers.contains(.option) {
            symbols += "⌥"
        }
        if modifiers.contains(.shift) {
            symbols += "⇧"
        }
        if modifiers.contains(.command) {
            symbols += "⌘"
        }
        return symbols + GlobalShortcutBinding.keyName(for: keyCode, layoutCharacter: layoutCharacter)
    }

    public static func keyName(for keyCode: UInt32) -> String {
        keyName(for: keyCode, layoutCharacter: { _ in nil })
    }

    /// `layoutCharacter` names a character key on the active keyboard layout; nil falls back to the
    /// US map, then to `Key \(code)`.
    public static func keyName(for keyCode: UInt32, layoutCharacter: (UInt32) -> String?) -> String {
        switch keyCode {
        case 49: return "Space"
        case 36: return "Return"
        case 48: return "Tab"
        case 51: return "Delete"
        case 53: return "Esc"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 122: return "F1"
        case 120: return "F2"
        case 99:  return "F3"
        case 118: return "F4"
        case 96:  return "F5"
        case 97:  return "F6"
        case 98:  return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        default:
            if let character = layoutCharacter(keyCode), !character.isEmpty {
                let upper = character.uppercased()
                return upper.count == character.count ? upper : character
            }
            if let scalar = printableCharacter(for: keyCode) {
                return String(scalar).uppercased()
            }
            return String(localized: "Key \(keyCode)", bundle: .appLanguage)
        }
    }

    private static func printableCharacter(for keyCode: UInt32) -> Character? {
        let map: [UInt32: Character] = [
            0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x",
            8: "c", 9: "v", 11: "b", 12: "q", 13: "w", 14: "e", 15: "r",
            16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 37: "l",
            38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "n", 46: "m", 47: "."
        ]
        return map[keyCode]
    }
}
