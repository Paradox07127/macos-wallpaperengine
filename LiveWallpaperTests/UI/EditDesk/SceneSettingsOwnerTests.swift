#if !LITE_BUILD
import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Scene settings owner")
struct SceneSettingsOwnerTests {
    @Test("A scheduled commit lands on its original display after filtering and releasing the owner")
    func commitSurvivesQueryAndDisplayChange() async throws {
        let harness = try Harness()
        var owner: SceneSettingsOwner? = harness.owner
        harness.owner = nil
        let editor = try #require(owner?.editor)
        let property = try #require(editor.presentation?.sections[1].properties.first)
        owner?.setValue(.number(0.75), for: property, commit: .coalesced)
        let task = try #require(owner?.commitTask)
        let other = try Harness(displayID: 0xED33_0002)
        owner = nil
        await task.value
        let attempt = try #require(harness.manager.wallpaperLoads.attempt(for: harness.screen))
        guard case let .scene(descriptor) = attempt.configuration?.activeWallpaper else {
            Issue.record("The commit must retain the scene attempt")
            return
        }
        #expect(descriptor.propertyOverrides["gain"] == .number(0.75))
        #expect(other.owner.editor.overrides.isEmpty)
    }

    @Test("A pending edit cannot follow a reused display ID onto a different display")
    func pendingEditRejectsReusedDisplayID() async throws {
        let harness = try Harness(displayID: nil, displayName: "Original display")
        defer { harness.close() }
        let owner = try harness.appliedOwner { _, _, _, _ in }
        let property = try #require(owner.editor.presentation?.sections[1].properties.first)
        owner.setValue(.number(0.9), for: property, commit: .coalesced)
        let pending = try #require(owner.commitTask)
        let replacement = Screen(nsScreen: SceneSettingsTestScreen(displayID: nil, name: "Replacement display"))
        #expect(replacement.id == harness.screen.id)
        #expect(replacement.displayFingerprint != harness.screen.displayFingerprint)
        harness.registry.screens = [replacement]
        harness.manager.refreshScreens()
        let descriptor = owner.descriptor.withPropertyOverrides(["gain": .number(0.25)])
        var config = ScreenConfiguration(screenID: replacement.id, wallpaper: .scene(descriptor))
        config.displayFingerprint = replacement.displayFingerprint
        harness.manager.configurationStore.save(config)
        await pending.value
        let actual = harness.manager.getConfiguration(for: replacement)?.activeWallpaper
        #expect(actual == .scene(descriptor), "the old panel changed the replacement display")
        #expect(owner.descriptor.propertyOverrides["gain"] == .number(0.5), "a rejected edit was published as committed")
    }

    @Test("An edit equal to the layer underneath drops the override: the preset where it has the key, else the schema default")
    func editMatchingUnderlyingLayerDropsOverride() throws {
        let harness = try Harness()
        let descriptor = SceneDescriptor(
            workshopID: "probe", cacheRelativePath: "probe", entryFile: "scene.json", capabilityTier: .imageOnly
        ).withPresetLayer(id: "preset", snapshot: ["gain": .number(0.3)])
            .withPropertyOverrides(["gain": .number(0.6), "tint": .string("0 0 0")])
        let attemptID = harness.manager.wallpaperLoads.begin(for: harness.screen, title: "Probe")
        let owner = try SceneSettingsOwner(
            screen: harness.screen, screenManager: harness.manager, descriptor: descriptor,
            schema: Self.schema(), attemptID: attemptID
        )
        let sections = try #require(owner.editor.presentation?.sections)
        let properties = sections.flatMap(\.properties)
        let gain = try #require(properties.first { $0.key == "gain" })
        let tint = try #require(properties.first { $0.key == "tint" })

        owner.setValue(.number(0), for: gain, commit: .coalesced)
        #expect(owner.editor.overrides["gain"] == .number(0), "the schema default replaced the preset as the layer underneath")
        owner.setValue(.number(0.3), for: gain, commit: .coalesced)
        #expect(owner.editor.overrides["gain"] == nil)
        owner.setValue(.string("1.0 1.0 1.0"), for: tint, commit: .coalesced)
        #expect(owner.editor.overrides["tint"] == nil)
        owner.commitTask?.cancel()
    }

    @Test("A search keeps only the settings whose shown name matches, under their group's header, whether or not the group is open")
    func searchFiltersRowsByShownName() throws {
        let harness = try Harness()
        let editor = harness.owner.editor
        if editor.expandedSections.contains("layers") {
            editor.toggleSection("layers")
        }
        #expect(!editor.rows.contains { $0.id == "property:clouds" })
        let presentation = try #require(editor.presentation)
        let rows = SceneSettingsRows.rows(of: presentation, matching: "cloud", displayName: { $0.uppercased() })
        #expect(rows?.map(\.id) == ["section:layers", "property:clouds"])
        #expect(SceneSettingsRows.rows(of: presentation, matching: "missing", displayName: { $0 })?.isEmpty == true)
    }

    @Test("A value equal to the preset's, spelled differently, still matches the preset layer")
    func presetMatchToleratesSpelling() throws {
        let properties = try Self.schema().properties
        let gain = try #require(properties.first { $0.key == "gain" })
        let tint = try #require(properties.first { $0.key == "tint" })
        #expect(PropertyValueLogic.matchesUnderlyingLayer(value: .number(0.1 + 0.2), presetValue: .number(0.3), for: gain))
        #expect(PropertyValueLogic.matchesUnderlyingLayer(value: .string("1 0 0"), presetValue: .string("#ff0000"), for: tint))
        #expect(!PropertyValueLogic.matchesUnderlyingLayer(value: .number(0.4), presetValue: .number(0.3), for: gain))
    }

    @Test("Spaces around a search are ignored")
    func searchIgnoresSurroundingSpaces() throws {
        let harness = try Harness()
        let presentation = try #require(harness.owner.editor.presentation)
        let rows = SceneSettingsRows.rows(of: presentation, matching: " cloud ", displayName: { $0 })
        #expect(rows?.map(\.id) == ["section:layers", "property:clouds"])
        #expect(SceneSettingsRows.rows(of: presentation, matching: "   ", displayName: { $0 }) == nil, "a blank query hid every setting")
    }

    @Test("A section tab from a replaced editor, or one whose selection changed, is not mistaken for the current tab")
    func sectionTagsFromDifferentEditorsDiffer() {
        let previous = WPESceneCustomSettingsCard.Editor()
        let current = WPESceneCustomSettingsCard.Editor()
        let stale = SceneSettingsSectionTag(rowID: "section:layers", title: "Layers", editorID: ObjectIdentifier(previous), isSelected: false) {
            previous.selectedSectionID = "layers"
        }
        let fresh = SceneSettingsSectionTag(rowID: "section:layers", title: "Layers", editorID: ObjectIdentifier(current), isSelected: false) {
            current.selectedSectionID = "layers"
        }
        #expect(stale != fresh, "the preference keeps the stale tab, whose selection goes to the discarded editor")
        let selected = SceneSettingsSectionTag(rowID: "section:layers", title: "Layers", editorID: ObjectIdentifier(current), isSelected: true) {
            current.selectedSectionID = "layers"
        }
        #expect(selected != fresh, "the preference keeps the old highlight after another tab is chosen")
    }

    private static func schema() throws -> WallpaperEngineProjectPropertySchema {
        let json = #"{"general":{"properties":{"layers":{"type":"group","text":"Layers","order":0},"stars":{"type":"bool","text":"Stars","value":true,"order":1},"clouds":{"type":"bool","text":"Clouds","value":true,"order":2},"effects":{"type":"group","text":"Effects","order":3},"gain":{"type":"slider","text":"Gain","value":0,"min":0,"max":1,"order":4},"colors":{"type":"group","text":"Colors","order":5},"tint":{"type":"color","text":"Tint","value":"1 1 1","order":6}}}}"#
        return try WallpaperEngineProjectPropertySchema.parse(data: Data(json.utf8))
    }

    @MainActor
    private final class Harness {
        let screen: Screen
        let registry: FakeDisplayRegistry
        let manager: ScreenManager
        var owner: SceneSettingsOwner!

        init(displayID: UInt32? = 0xED33_0001, displayName: String = "Scene settings test", onUndoableChange: SceneSettingsOwner.UndoableChange? = nil) throws {
            screen = Screen(nsScreen: SceneSettingsTestScreen(displayID: displayID, name: displayName))
            registry = FakeDisplayRegistry(screens: [screen])
            manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
                restoreSavedWallpapers: false, startAutomation: false,
                powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
                playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: registry,
                featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
            ))
            let descriptor = SceneDescriptor(
                workshopID: "probe", cacheRelativePath: "probe", entryFile: "scene.json", capabilityTier: .imageOnly
            )
            let attemptID = manager.wallpaperLoads.begin(for: screen, title: "Probe")
            manager.wallpaperLoads.update(attemptID, for: screen) {
                $0.configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .scene(descriptor))
            }
            owner = try SceneSettingsOwner(
                screen: screen, screenManager: manager, descriptor: descriptor,
                schema: SceneSettingsOwnerTests.schema(), attemptID: attemptID, onUndoableChange: onUndoableChange
            )
        }

        /// What the display runs.
        var applied: WallpaperContent? {
            manager.getConfiguration(for: screen)?.activeWallpaper
        }

        var attemptOverrides: [String: WallpaperEngineProjectPropertyValue] {
            manager.wallpaperLoads.attempt(for: screen)?.configuration?.activeWallpaper.sceneDescriptor?.propertyOverrides ?? [:]
        }

        /// An owner of the wallpaper the display runs, whose commits land at once: wallpapers are off, so no session is built.
        func appliedOwner(onUndoableChange: @escaping SceneSettingsOwner.UndoableChange) throws -> SceneSettingsOwner {
            let descriptor = SceneDescriptor(
                workshopID: "probe", cacheRelativePath: "probe", entryFile: "scene.json", capabilityTier: .imageOnly
            ).withPropertyOverrides(["gain": .number(0.5)])
            var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .scene(descriptor))
            configuration.displayFingerprint = screen.displayFingerprint
            manager.configurationStore.save(configuration)
            manager.wallpapersGloballyEnabled = false
            return try SceneSettingsOwner(
                screen: screen, screenManager: manager, descriptor: descriptor,
                schema: SceneSettingsOwnerTests.schema(), onUndoableChange: onUndoableChange
            )
        }

        func close() {
            manager.tearDownForTermination()
            manager.configurationStore.remove(for: screen.id)
        }
    }
}

private final class SceneSettingsTestScreen: NSScreen {
    let displayID: UInt32?
    let name: String

    init(displayID: UInt32?, name: String = "Scene settings test") {
        self.displayID = displayID
        self.name = name
        super.init()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        displayID.map { [NSDeviceDescriptionKey("NSScreenNumber"): $0] } ?? [:]
    }

    override var localizedName: String {
        name
    }

    override var maximumFramesPerSecond: Int {
        60
    }
}
#endif
