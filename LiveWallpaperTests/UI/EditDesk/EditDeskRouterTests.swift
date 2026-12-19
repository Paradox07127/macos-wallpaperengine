import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Edit Desk router")
struct EditDeskRouterTests {
    @Test("Selecting a display can ask for a section, and without one leaves the shown section alone")
    func selectScreenCarriesSection() {
        let router = makeRouter(on: .home)
        router.handle(Notification(name: .selectScreenInSettings, userInfo: [
            "screenID": CGDirectDisplayID(42), "section": DetailSection.wallpaper,
        ]))
        #expect(router.detailDisplayID == 42)
        #expect(router.pendingDetailSection == .wallpaper)
        router.pendingDetailSection = nil
        router.handle(Notification(name: .selectScreenInSettings, userInfo: ["screenID": CGDirectDisplayID(42)]))
        #expect(router.pendingDetailSection == nil)
    }

    @Test("A window opened on a display section lands on that section, as a running window does")
    func coldStartScreenCarriesSection() {
        let router = makeRouter(.screen(42, section: .overlay))
        #expect(router.detailDisplayID == 42)
        #expect(router.pendingDetailSection == .overlay)
        #expect(makeRouter(.screen(42)).pendingDetailSection == nil)
    }

    @Test("Add wallpaper notification carries the display it targets and is consumed once")
    func promptAddWallpaper() {
        let router = makeRouter(on: .workshop)
        router.handle(Notification(name: .promptAddWallpaper, userInfo: [
            "kind": "html-folder", "screenID": CGDirectDisplayID(42),
        ]))
        #expect(router.pendingAddWallpaper == .init(kind: "html-folder", targetDisplayID: 42))
        #expect(router.page == .home)
        #expect(router.detailDisplayID == nil)

        router.pendingAddWallpaper = nil
        router.handle(Notification(name: .promptAddWallpaper))
        #expect(router.pendingAddWallpaper == nil)

        router.handle(Notification(name: .promptAddWallpaper, userInfo: ["kind": "any"]))
        #expect(router.pendingAddWallpaper == .init(kind: "any", targetDisplayID: nil))

        // HomePage is mounted on the overview and the library only, so the request must bring it back.
        let away = makeRouter(on: .workshop)
        away.handle(Notification(name: .promptAddWallpaper, userInfo: ["kind": "any", "screenID": CGDirectDisplayID(7)]))
        #expect(away.page == .home)
        #expect(away.pendingAddWallpaper == .init(kind: "any", targetDisplayID: 7))
        let settings = makeRouter(.general)
        settings.handle(Notification(name: .promptAddWallpaper, userInfo: ["kind": "any"]))
        #expect(settings.page == .home)
        let schemes = makeRouter(on: .schemes)
        schemes.handle(Notification(name: .promptAddWallpaper, userInfo: ["kind": "any"]))
        #expect(schemes.page == .home, "the request waits on the schemes page")
    }

    @Test("Unavailable workshop lands on home for notifications and selection")
    func unavailableWorkshop() {
        let router = EditDeskRouter(
            initialNavigation: nil, initialAddWallpaperRequest: nil, isWorkshopAvailable: { false }
        )
        router.select(.library)
        router.handle(Notification(name: .openWorkshopPane))
        #expect(router.page == .home)
        router.select(.library)
        router.select(.workshop)
        #expect(router.page == .home)
    }

    @Test("Launch page preference picks the first page", arguments: [
        (LaunchPage.home, true, EditDeskRouter.Page.home),
        (.library, true, .library),
        (.workshop, true, .workshop),
        (.workshop, false, .home),
    ])
    func launchPage(_ preference: LaunchPage, workshopAvailable: Bool, expected: EditDeskRouter.Page) {
        let router = EditDeskRouter(
            initialNavigation: nil, initialAddWallpaperRequest: nil,
            launchPage: preference, isWorkshopAvailable: { workshopAvailable }
        )
        #expect(router.page == expected)
    }

    @Test("Explicit navigation and add requests override the launch page preference")
    func launchPageYieldsToExplicitNavigation() {
        let settings = EditDeskRouter(
            initialNavigation: .general, initialAddWallpaperRequest: nil,
            launchPage: .library, isWorkshopAvailable: { true }
        )
        #expect(settings.page == .settings)
        let screen = EditDeskRouter(
            initialNavigation: .screen(42), initialAddWallpaperRequest: nil,
            launchPage: .workshop, isWorkshopAvailable: { true }
        )
        #expect(screen.page == .home)
        #expect(screen.detailDisplayID == 42)
        let adding = EditDeskRouter(
            initialNavigation: nil, initialAddWallpaperRequest: .init(kind: "any", targetDisplayID: nil),
            launchPage: .workshop, isWorkshopAvailable: { true }
        )
        #expect(adding.page == .home)
    }

    @Test("Screen refresh clears vanished detail and editor displays while preserving present ones")
    func screensRefreshed() {
        let router = makeRouter(.screen(42))
        router.overlayEditorDisplayID = 7
        router.screensRefreshed(availableDisplayIDs: [42])
        #expect(router.detailDisplayID == 42)
        #expect(router.overlayEditorDisplayID == nil)

        router.overlayEditorDisplayID = 7
        router.screensRefreshed(availableDisplayIDs: [7])
        #expect(router.detailDisplayID == nil)
        #expect(router.overlayEditorDisplayID == 7)
        router.screensRefreshed(availableDisplayIDs: [])
        #expect(router.overlayEditorDisplayID == nil)
    }

    @Test("A library target lasts while the library page shows and drops a display that disconnects")
    func libraryTargetLifetime() {
        let router = makeRouter()
        router.libraryTarget = 7
        router.select(.library)
        router.select(.library)
        #expect(router.libraryTarget == 7)
        router.select(.home)
        #expect(router.libraryTarget == nil)

        router.libraryTarget = 7
        router.select(.library)
        router.showDetail(7)
        #expect(router.libraryTarget == nil)

        router.libraryTarget = 7
        router.select(.library)
        router.screensRefreshed(availableDisplayIDs: [7])
        #expect(router.libraryTarget == 7)
        router.screensRefreshed(availableDisplayIDs: [])
        #expect(router.libraryTarget == nil)
    }

    @Test("Showing a library item opens the library page with that item requested")
    func showLibraryItemRequestsItemOnLibrary() {
        let router = makeRouter(on: .workshop)
        router.showDetail(7)
        router.showLibraryItem("workshop:42")
        #expect(router.page == .library)
        #expect(router.pendingLibraryItem == "workshop:42")
        #expect(router.detailDisplayID == nil, "the display detail still covers the library")
    }

    @Test("Leaving settings returns to the page settings was opened from")
    func leaveSettingsReturnsToPreviousPage() {
        let router = makeRouter(on: .schemes)
        router.openSettings(.general)
        router.openSettings(.advanced)
        router.leaveSettings()
        #expect(router.page == .schemes)

        let launched = makeRouter(.general)
        launched.leaveSettings()
        #expect(launched.page == .home)
    }

    @Test("System Wallpaper opens as a settings section")
    func systemWallpaperOpensInSettings() {
        let router = makeRouter(on: .schemes)
        router.handle(Notification(name: .openSettingsSection, userInfo: ["destination": SettingsNavigation.systemWallpaper.rawValue]))
        #expect(router.page == .settings)
        #expect(router.settingsSelection == .systemWallpaper)
    }

    private func makeRouter(_ navigation: Navigation? = nil, on page: EditDeskRouter.Page? = nil) -> EditDeskRouter {
        let router = EditDeskRouter(
            initialNavigation: navigation, initialAddWallpaperRequest: nil, isWorkshopAvailable: { true }
        )
        if let page {
            router.select(page)
        }
        return router
    }
}
