import Carbon.HIToolbox
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("GlobalShortcutBinding: rendering & defaults")
struct GlobalShortcutBindingTests {
    @MainActor
    @Test("Character keys are named by the active keyboard layout, with the US map as fallback")
    func characterKeysFollowKeyboardLayout() {
        let azerty: (UInt32) -> String? = { [12: "a", 0: "q"][$0] }
        #expect(ShortcutKeyLabel.keyText(for: 12, layoutCharacter: azerty) == "A")
        #expect(GlobalShortcutBinding(keyCode: 12, modifiers: [.command]).displayString(layoutCharacter: azerty) == "⌘A")
        #expect(ShortcutKeyLabel.keyText(for: 12, layoutCharacter: { _ in nil }) == "Q")
        #expect(ShortcutKeyLabel.keyText(for: 49, layoutCharacter: { _ in "x" }) == "Space")
    }

    @Test("Restoring a default that another action now uses is refused and names that action")
    func resetRefusesDefaultTakenByAnotherAction() throws {
        let playbackDefault = try #require(GlobalShortcutAction.defaultBinding(for: .togglePlayback))
        var table = ShortcutBindingTable(overrides: [:])
        #expect(table.assign(nil, to: .togglePlayback) == .applied)
        #expect(table.assign(playbackDefault, to: .openMainWindow) == .applied)
        let beforeReset = table

        #expect(table.resetToDefault(.togglePlayback) == .duplicate(playbackDefault, usedBy: .openMainWindow))
        #expect(table == beforeReset, "a refused reset must leave both bindings as they were")
        #expect(table.binding(for: .togglePlayback) == nil)
    }

    @Test("A binding saved under the open-settings key still belongs to the open-main-window action")
    func savedOpenSettingsBindingDecodesToOpenMainWindow() throws {
        let saved = GlobalShortcutBinding(keyCode: 31, modifiers: [.command, .option])
        let data = try JSONEncoder().encode(["openSettings": saved])
        let overrides = try JSONDecoder().decode([GlobalShortcutAction.RawAction: GlobalShortcutBinding?].self, from: data)

        #expect(GlobalShortcutAction(rawValue: "openSettings") == .openMainWindow)
        #expect(ShortcutBindingTable(overrides: overrides).binding(for: .openMainWindow) == saved)
    }

    @Test("Pausing the display under the pointer has a default that no other action uses")
    func displayPlaybackDefaultIsUnique() throws {
        let binding = try #require(GlobalShortcutAction.defaultBinding(for: .togglePlaybackUnderPointer))
        #expect(binding == GlobalShortcutBinding(keyCode: 35, modifiers: [.control, .shift]))
        let owners = GlobalShortcutAction.allCases.filter { GlobalShortcutAction.defaultBinding(for: $0) == binding }
        #expect(owners == [.togglePlaybackUnderPointer])
    }

    @Test("A new action's default yields to a key the user already gave another action")
    func defaultYieldsToUserBinding() throws {
        let pointerDefault = try #require(GlobalShortcutAction.defaultBinding(for: .togglePlaybackUnderPointer))
        let table = ShortcutBindingTable(overrides: [GlobalShortcutAction.toggleMute.rawAction: pointerDefault])
        #expect(table.binding(for: .toggleMute) == pointerDefault)
        #expect(table.binding(for: .togglePlaybackUnderPointer) == nil)
    }

    @MainActor
    @Test("A hot key the system refuses reads back as failed for that action")
    func refusedRegistrationReadsBackAsFailed() {
        let screens = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: []),
            featureCatalog: FeatureCatalog(capabilities: .pro), originReconciler: PreservingOriginReconciler()
        ))
        let status = GlobalShortcutRegistrationStatus()
        let refused = OSStatus(eventHotKeyExistsErr)
        let manager = GlobalShortcutManager(
            screenManager: screens,
            onOpenMainWindow: {},
            registrationStatus: status,
            registerHotKey: { _, _, _ in (refused, nil) }
        )

        manager.register([.toggleMute: GlobalShortcutBinding(keyCode: 46, modifiers: [.control, .shift])])

        #expect(status.states == [.toggleMute: .failed(refused)])
    }
}
