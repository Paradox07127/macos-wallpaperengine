import CoreGraphics

enum Navigation: Hashable {
    case general
    case screen(CGDirectDisplayID, section: DetailSection? = nil)
}
