import Foundation

enum EditDeskPreferences {
    static let shelfStyle = "loomscreen.editDesk.shelfStyle"
    static let background = "loomscreen.editDesk.background"
    static let hoverAutoplayPreview = "loomscreen.editDesk.hoverAutoplayPreview"
    static let homeDefaultState = "loomscreen.editDesk.homeDefaultState"
    static let homeRipples = "loomscreen.editDesk.homeRipples"
    static let libraryOrder = "loomscreen.editDesk.libraryOrder"

    static let shelfStyleDefault: ShelfStyle = .facingIn
    static let backgroundDefault: EditDeskBackground = .opaque
    static let hoverAutoplayPreviewDefault = true
    static let homeDefaultStateDefault: HomeDefaultState = .hidden
    static let homeRipplesDefault = true
    static let libraryOrderDefault: SavedLibraryModel.Sort = .recentlyUsed

    static var hoverAutoplayPreviewEnabled: Bool {
        UserDefaults.appScoped().object(forKey: hoverAutoplayPreview) as? Bool ?? hoverAutoplayPreviewDefault
    }
}

/// Whether the Edit Desk paints its own canvas or lets the desktop blur through it.
enum EditDeskBackground: String, CaseIterable {
    case opaque
    case frosted
}

enum HomeDefaultState: String, CaseIterable {
    case hidden
    case halfOpen
}
