import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Edit Desk screen presentation")
struct ScreenPresentationTests {
    @Test("Badge text for each display kind")
    func badgeTextForEachKind() {
        #expect(ScreenPresentation.badgeText(kind: .macBookPro, diagonalInches: 16, refreshRate: 120) == "MACBOOK PRO · 16″ · 120 Hz")
        #expect(ScreenPresentation.badgeText(kind: .macBookAir, diagonalInches: 13, refreshRate: 60) == "MACBOOK AIR · 13″ · 60 Hz")
        #expect(ScreenPresentation.badgeText(kind: .builtinOther, diagonalInches: 24, refreshRate: 60) == "BUILT-IN · 24″ · 60 Hz")
        #expect(ScreenPresentation.badgeText(kind: .studioDisplay, diagonalInches: 27, refreshRate: 60) == "STUDIO DISPLAY · 27″ · 60 Hz")
        #expect(ScreenPresentation.badgeText(kind: .proDisplayXDR, diagonalInches: 32, refreshRate: 60) == "PRO DISPLAY XDR · 32″ · 60 Hz")
        #expect(ScreenPresentation.badgeText(kind: .external, diagonalInches: 32, refreshRate: 240) == "EXTERNAL · 32″ · 240 Hz")
    }
}
