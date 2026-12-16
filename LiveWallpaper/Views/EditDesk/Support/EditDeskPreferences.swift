import Foundation
import LiveWallpaperCore

enum EditDeskPreferences {
    static let shelfStyle = "loomscreen.editDesk.shelfStyle"
    static let background = "loomscreen.editDesk.background"
    static let hoverAutoplayPreview = "loomscreen.editDesk.hoverAutoplayPreview"
    static let launchPage = "loomscreen.editDesk.launchPage"
    static let homeRipples = "loomscreen.editDesk.homeRipples"
    static let libraryOrder = "loomscreen.editDesk.libraryOrder"
    static let settingIconStyle = "loomscreen.editDesk.settingIconStyle"
    static let liquidGlass = "loomscreen.appearance.liquidGlass"

    static let shelfStyleDefault: ShelfStyle = .facingIn
    static let backgroundDefault: EditDeskBackground = .opaque
    static let hoverAutoplayPreviewDefault = true
    static let launchPageDefault: LaunchPage = .home
    static let homeRipplesDefault = true
    static let libraryOrderDefault: SavedLibraryModel.Sort = .recentlyUsed
    static let settingIconStyleDefault: SettingRowIconStyle = .color

    static var hoverAutoplayPreviewEnabled: Bool {
        UserDefaults.appScoped().object(forKey: hoverAutoplayPreview) as? Bool ?? hoverAutoplayPreviewDefault
    }
}

/// Whether the Edit Desk paints its own canvas or lets the desktop blur through it.
enum EditDeskBackground: String, CaseIterable {
    case opaque
    case frosted
}

enum LaunchPage: String, CaseIterable {
    case home
    case library
    case workshop
}
