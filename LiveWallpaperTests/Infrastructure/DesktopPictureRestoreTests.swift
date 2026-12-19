import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Desktop picture restore", .serialized)
struct DesktopPictureRestoreTests {
    @MainActor
    private final class Workspace {
        var current: URL?
        var options: [NSWorkspace.DesktopImageOptionKey: Any] = [:]
        var installed: [URL] = []
        var installedOptions: [[NSWorkspace.DesktopImageOptionKey: Any]] = []
    }

    private let workspace = Workspace()
    private let suiteName: String
    private let defaults: UserDefaults
    private let restorer: DesktopPictureRestorer
    private let capture = DesktopPictureFrameExtractor.picturesDirectory
        .appendingPathComponent("LiveWallpaper_LockScreen_1_\(UUID().uuidString).png")

    init(function: String = #function) throws {
        let suite = try TestScratch.defaultsSuite(prefix: "DesktopPictureRestoreTests", function: function)
        suiteName = suite.name
        defaults = suite.defaults
        let workspace = workspace
        restorer = DesktopPictureRestorer(
            defaults: defaults,
            currentPicture: { _ in workspace.current },
            currentOptions: { _ in workspace.options },
            install: { url, _, options in
                workspace.installed.append(url)
                workspace.installedOptions.append(options)
                workspace.current = url
            }
        )
    }

    @Test("Quitting after a capture puts the user's own picture back and forgets it")
    func captureThenQuitRestores() throws {
        let screen = try #require(NSScreen.screens.first)
        let original = try makeOriginal()
        defer { cleanUp(original) }
        workspace.current = original

        restorer.rememberOriginal(for: screen)
        workspace.current = capture
        restorer.restoreOriginal(for: screen)

        #expect(workspace.installed == [original], "the captured frame stayed as the desktop picture")
        #expect(workspace.current == original)
        #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("desktopPictureOriginal.") })
    }

    @Test("Restoring puts back the scaling, clipping and fill colour the user's picture had")
    func restoreKeepsOriginalOptions() throws {
        let screen = try #require(NSScreen.screens.first)
        let original = try makeOriginal()
        defer { cleanUp(original) }
        workspace.current = original
        workspace.options = [
            .imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
            .allowClipping: NSNumber(value: false),
            .fillColor: NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1),
        ]

        restorer.rememberOriginal(for: screen)
        workspace.current = capture
        workspace.options = [:]
        restorer.restoreOriginal(for: screen)

        let options = try #require(workspace.installedOptions.first, "the original was not reinstalled")
        #expect(options[.imageScaling] as? NSNumber == NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
                "the original came back with the default scaling")
        #expect(options[.allowClipping] as? NSNumber == NSNumber(value: false))
        #expect(options[.fillColor] as? NSColor == NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("desktopPictureOriginal.") })
    }

    @Test("A record saved before options were kept still restores, with default options")
    func recordWithoutOptionsRestores() throws {
        let screen = try #require(NSScreen.screens.first)
        let original = try makeOriginal()
        defer { cleanUp(original) }
        defaults.set(original, forKey: "desktopPictureOriginal.\(screen.displayFingerprint)")
        workspace.current = capture

        restorer.restoreOriginal(for: screen)

        #expect(workspace.installed == [original])
        #expect(workspace.installedOptions.first?.isEmpty == true)
    }

    @Test("A picture the user chose after the capture is left alone and the record is dropped")
    func userChangedPictureIsKept() throws {
        let screen = try #require(NSScreen.screens.first)
        let original = try makeOriginal()
        let chosen = try makeOriginal()
        defer {
            cleanUp(original)
            cleanUp(chosen)
        }
        workspace.current = original
        restorer.rememberOriginal(for: screen)
        workspace.current = capture

        workspace.current = chosen
        restorer.restoreOriginal(for: screen)
        workspace.current = capture
        restorer.restoreOriginal(for: screen)

        #expect(workspace.installed.isEmpty, "the user's own later choice was overwritten")
    }

    @Test("A picture that is already one of our captures is never remembered")
    func captureIsNotRemembered() throws {
        let screen = try #require(NSScreen.screens.first)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        workspace.current = capture

        restorer.rememberOriginal(for: screen)
        restorer.restoreOriginal(for: screen)

        #expect(workspace.installed.isEmpty, "a capture was restored as if it were the user's picture")
        #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("desktopPictureOriginal.") })
    }

    @Test("An original that cannot be reached is skipped and restored once it is back")
    func unreachableOriginalIsRestoredLater() throws {
        let screen = try #require(NSScreen.screens.first)
        let original = try makeOriginal()
        defer { cleanUp(original) }
        workspace.current = original
        restorer.rememberOriginal(for: screen)
        workspace.current = capture
        try FileManager.default.removeItem(at: original)

        restorer.restoreOriginal(for: screen)
        #expect(workspace.installed.isEmpty, "a missing original was installed")
        try Data().write(to: original)
        restorer.restoreOriginal(for: screen)

        #expect(workspace.installed == [original], "the record was dropped while the original was unreachable")
    }

    @Test("Resetting a display's settings puts its own desktop picture back")
    func resetDisplaySettingsRestores() throws {
        try expectManagerRestores(displayID: 0xD5C0_0001) { manager, screen in
            manager.resetDisplaySettings(for: screen)
        }
    }

    @Test("Turning the desktop picture setting off puts every display's own picture back")
    func globalSwitchOffRestores() throws {
        try #require(!SettingsManager.shared.loadGlobalSettings().preservePlaybackOnLock)
        try expectManagerRestores(displayID: 0xD5C0_0002) { manager, _ in
            manager.lastSeenPreservePlaybackOnLock = true
            manager.handleGlobalSettingsChanged()
        }
    }

    @Test("An unrelated settings change with the desktop picture setting already off keeps a display's captured frame")
    func unrelatedSettingsChangeKeepsCapture() throws {
        try #require(!SettingsManager.shared.loadGlobalSettings().preservePlaybackOnLock)
        try expectManagerRestores(displayID: 0xD5C0_0004, restores: false) { manager, _ in
            manager.handleGlobalSettingsChanged()
        }
    }

    @Test("Clearing a display's wallpaper puts its own desktop picture back")
    func clearWallpaperRestores() throws {
        try expectManagerRestores(displayID: 0xD5C0_0003) { manager, screen in
            manager.clearWallpaperForScreen(screen)
        }
    }

    @Test("Turning all wallpapers off puts every display's own desktop picture back")
    func wallpapersOffRestores() throws {
        let defaults = UserDefaults.appScoped()
        let original = defaults.object(forKey: ScreenManager.globallyEnabledDefaultsKey)
        defer {
            if let original {
                defaults.set(original, forKey: ScreenManager.globallyEnabledDefaultsKey)
            } else {
                defaults.removeObject(forKey: ScreenManager.globallyEnabledDefaultsKey)
            }
        }
        try expectManagerRestores(displayID: 0xD5C0_0005) { manager, _ in
            manager.wallpapersGloballyEnabled = true
            manager.setWallpapersEnabled(false)
        }
    }

    @Test("Switching a display from video to its saved web page puts its own desktop picture back")
    func switchFromVideoToHTMLRestores() throws {
        try expectManagerRestores(displayID: 0xD5C0_0006) { manager, screen in
            guard var configuration = manager.getConfiguration(for: screen) else { return }
            configuration.savedHTMLSource = .inline("<p>saved</p>")
            manager.configurationStore.save(configuration)
            manager.switchToHTMLWallpaper(for: screen)
            #expect(manager.getConfiguration(for: screen)?.wallpaperType == .html, "the switch to the web page never committed")
        }
    }

    @Test("Applying a new web page over a video puts the display's own desktop picture back")
    func setWebPageOverVideoRestores() throws {
        try expectManagerRestores(displayID: 0xD5C0_0007) { manager, screen in
            manager.setHTMLWallpaper(source: .inline("<p>new</p>"), for: screen)
            #expect(manager.getConfiguration(for: screen)?.wallpaperType == .html, "the web page never committed")
        }
    }

    private func expectManagerRestores(
        displayID: UInt32, restores: Bool = true, _ action: (ScreenManager, Screen) -> Void
    ) throws {
        let nsScreen = RestoreTestScreen(displayID: displayID)
        let screen = Screen(nsScreen: nsScreen)
        let state = ScreenManagerFixtureState()
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            configurationStore: WallpaperConfigurationStore(persistence: state), globalSettings: state,
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        defer { manager.tearDownForTermination() }
        manager.wallpapersGloballyEnabled = false
        var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([7])))
        configuration.displayFingerprint = screen.displayFingerprint
        configuration.setAsLockScreen = true
        manager.configurationStore.save(configuration)

        let original = try makeOriginal()
        defer { try? FileManager.default.removeItem(at: original) }
        let workspace = workspace
        let probe = DesktopPictureRestorer(
            currentPicture: { _ in workspace.current },
            currentOptions: { _ in [:] },
            install: { url, _, _ in workspace.installed.append(url) }
        )
        workspace.current = original
        probe.rememberOriginal(for: nsScreen)

        action(manager, screen)
        workspace.current = capture
        probe.restoreOriginal(for: nsScreen)

        if restores {
            #expect(workspace.installed.isEmpty, "the captured frame stayed as the desktop picture")
        } else {
            #expect(workspace.installed == [original], "the captured frame was replaced by the user's own picture")
        }
    }

    private func makeOriginal() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("original-\(UUID().uuidString).png")
        try Data().write(to: url)
        return url
    }

    private func cleanUp(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        defaults.removePersistentDomain(forName: suiteName)
    }
}

private final class RestoreTestScreen: NSScreen {
    let displayID: UInt32

    init(displayID: UInt32) {
        self.displayID = displayID
        super.init()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var visibleFrame: NSRect {
        frame
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        "Restore test"
    }

    override var maximumFramesPerSecond: Int {
        60
    }
}
