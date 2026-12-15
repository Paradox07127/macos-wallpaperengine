import AppKit
@testable import LiveWallpaper

@MainActor
final class FakeDisplayRegistry: DisplayRegistering {
    var screens: [Screen]
    var nsScreensByID: [CGDirectDisplayID: NSScreen]

    private(set) var currentScreensCallCount = 0

    init(
        screens: [Screen] = [],
        nsScreensByID: [CGDirectDisplayID: NSScreen] = [:]
    ) {
        self.screens = screens
        self.nsScreensByID = nsScreensByID
    }

    func currentScreens() -> [Screen] {
        currentScreensCallCount += 1
        return screens
    }

    func findNSScreen(for screenID: CGDirectDisplayID) -> NSScreen? {
        if let nsScreen = nsScreensByID[screenID] {
            return nsScreen
        }
        return screens.first(where: { $0.id == screenID })?.nsScreen
    }
}
