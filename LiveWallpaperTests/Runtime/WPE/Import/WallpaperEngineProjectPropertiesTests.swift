import Foundation
import Testing
import LiveWallpaperCore
@testable import LiveWallpaper

@Suite("Wallpaper Engine project custom properties")
struct WallpaperEngineProjectPropertiesTests {
    @Test("A UTF-16 manifest cannot hide a duplicate top-level key", arguments: [true, false])
    func utf16DuplicateKeysAreRejected(withByteOrderMark: Bool) throws {
        let folder = try makeProjectFolder(manifest: "")
        defer { try? FileManager.default.removeItem(at: folder) }
        let json = #"{"file":"index.html","type":"web","file":"other.html"}"#
        let bom: [UInt8] = withByteOrderMark ? [0xFF, 0xFE] : []
        let utf16LE = json.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        try Data(bom + utf16LE).write(to: folder.appendingPathComponent("project.json"))

        #expect(throws: WPEProjectError.self) { try WallpaperEngineProject.read(from: folder) }
    }

    @Test("A URL-shaped entry file is an unsupported type, whatever the manifest declares", arguments: [
        #"{"file":"https://example.com","type":"web"}"#, #"{"file":"HTTPS://Example.com/index.html"}"#,
    ])
    func remoteEntryFileIsUnsupported(manifest: String) throws {
        let folder = try makeProjectFolder(manifest: manifest)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(try WallpaperEngineProject.read(from: folder).type == .unknown)
    }

    @Test("An entry file of a type the Mac cannot play is unsupported, not malformed", arguments: [
        #"{"file":"wallpaper.png","type":"image"}"#, #"{"file":"wallpaper.jpg","type":"scene"}"#,
    ])
    func unplayableEntryFileIsUnsupported(manifest: String) throws {
        let folder = try makeProjectFolder(manifest: manifest)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(try WallpaperEngineProject.read(from: folder).type == .unknown)
    }

    @Test("A declared type that disagrees with a playable entry file is malformed")
    func declaredTypeMismatchIsMalformed() throws {
        let folder = try makeProjectFolder(manifest: #"{"file":"scene.json","type":"video"}"#)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(throws: WPEProjectError.manifestMalformed("Project type does not match its entry file")) {
            try WallpaperEngineProject.read(from: folder)
        }
    }

    @Test("Condition budget and unterminated strings fail without executing author code")
    func conditionBudgetAndMalformedLiteral() {
        for condition in [String(repeating: "true||", count: 10000) + "false",
                          Array(repeating: "true", count: 513).joined(separator: "||"),
                          "true || text.value == 'unterminated"] {
            #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(condition: condition, values: [:]))
        }
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: Array(repeating: "true", count: 512).joined(separator: "||"), values: [:]
        ))
    }

    @Test("Malformed new operators, unsupported operands and extreme inputs fail closed")
    func conditionOperatorFailureBounds() {
        for condition in ["level.value ==== 2", "level.value >=", "level.value !==", "level.value < 2 < 3",
                          "level.value === authorCall()", "level.value >= authorCall()", "missing.value !== 2",
                          "level.value >= 0; authorCall()", "level.value === 'unterminated",
                          String(repeating: "level.value >= 0 || ", count: 10000),
                          String(repeating: " ", count: 20000) + "true", "true" + String(repeating: " ", count: 20000)] {
            #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
                condition: condition, values: ["level": .number(2)]
            ), "\(condition.prefix(80))")
        }
    }

    @Test("Grouping enforces nesting and cumulative clause budgets, including malformed unused branches")
    func conditionGroupingBudgets() {
        let nested = String(repeating: "(", count: 64) + "true" + String(repeating: ")", count: 64)
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(condition: nested, values: [:]))
        let allowed = Array(repeating: "(true && true)", count: 256).joined(separator: " || ")
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(condition: allowed, values: [:]))
        for condition in ["(" + nested + ")", Array(repeating: "(true && true)", count: 257).joined(separator: " || "),
                          "true || (false", "true || false)", "true || ( )", "true || [false)",
                          "(true) trailing)", "true || text.value === 'unterminated", "true || ()", "true || || false"] {
            #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(condition: condition, values: [:]),
                    "\(condition.prefix(80))")
        }
    }

    @Test("Parsed manifest and effective values feed the real visible-property consumer")
    func conditionManifestConsumer() throws {
        let manifest = #"{"general":{"properties":{"level":{"type":"slider","text":"Level","value":2},"dependent":{"type":"slider","text":"Dependent","value":5,"condition":"(level.value >= 2) && level.value === 2"}}}}"#
        let schema = try WallpaperEngineProjectPropertySchema.parse(data: Data(manifest.utf8))
        #expect(schema.visibleProperties(values: schema.defaultValues).contains { $0.key == "dependent" })
        #expect(!schema.visibleProperties(values: schema.effectiveValues(overrides: ["level": .number(1)]))
            .contains { $0.key == "dependent" })
        #expect(!schema.visibleProperties(values: schema.effectiveValues(overrides: ["level": .string("2")]))
            .contains { $0.key == "dependent" })
    }

    @Test("Dependency workshop IDs accept only ASCII digits")
    func dependencyWorkshopIDsRequireASCIIDigits() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpe-deps-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest = #"{"title":"T","file":"index.html","type":"web","dependencies":["１２３４５６７８９","٣٣٣٣٣٣٣٣٣","987654321"]}"#
        try Data(manifest.utf8).write(to: folder.appendingPathComponent("project.json"))

        let project = try WallpaperEngineProject.read(from: folder)
        #expect(project.dependencyWorkshopIDs == ["987654321"])
    }

    @Test("Preserves scene texture and user shortcut property identities without enabling them")
    func preservesSecuritySensitiveScenePropertyTypes() throws {
        let manifest = """
        {
          "general": {
            "properties": {
              "background": { "type": "scenetexture", "text": "Background", "value": "" },
              "launcher": { "type": "usershortcut", "text": "Launcher", "value": "" }
            }
          }
        }
        """

        let schema = try WallpaperEngineProjectPropertySchema.parse(data: Data(manifest.utf8))
        let types = Dictionary(uniqueKeysWithValues: schema.properties.map { ($0.key, $0.type) })

        #expect(types["background"] == .sceneTexture)
        #expect(types["launcher"] == .userShortcut)
        #expect(!schema.hasMeaningfulSettings)
        #expect(schema.declaredEditableValues([
            "background": .string("/untrusted/image.png"),
            "launcher": .string("/untrusted/command")
        ]).isEmpty)
    }


    @Test("HTMLConfig stores Wallpaper Engine overrides by project key")
    func htmlConfigStoresProjectPropertyOverridesByProjectKey() throws {
        var config = HTMLConfig(
            wallpaperEngineProjectProperties: [
                "bgmvolume": .number(20)
            ]
        )

        #expect(config.projectWallpaperEngineProperties(forProjectKey: "project-a")["bgmvolume"] == .number(20))

        config.setWallpaperEngineProjectProperties(
            [
                "bgmvolume": .number(33),
                "modelresolution": .string("4k")
            ],
            forProjectKey: "project-a"
        )
        config.setWallpaperEngineProjectProperties(
            [
                "bgmvolume": .number(12)
            ],
            forProjectKey: "project-b"
        )

        #expect(config.wallpaperEngineProjectProperties.isEmpty)
        #expect(config.projectWallpaperEngineProperties(forProjectKey: "project-a")["bgmvolume"] == .number(33))
        #expect(config.projectWallpaperEngineProperties(forProjectKey: "project-a")["modelresolution"] == .string("4k"))
        #expect(config.projectWallpaperEngineProperties(forProjectKey: "project-b")["bgmvolume"] == .number(12))

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(HTMLConfig.self, from: data)

        #expect(decoded.wallpaperEngineProjectProperties.isEmpty)
        #expect(decoded.projectWallpaperEngineProperties(forProjectKey: "project-a")["bgmvolume"] == .number(33))
        #expect(decoded.projectWallpaperEngineProperties(forProjectKey: "project-b")["bgmvolume"] == .number(12))
    }

    @Test("Project property schema cache invalidates when project.json changes")
    func schemaCacheInvalidatesWhenManifestChanges() throws {
        let folder = try makeProjectFolder(manifest: manifestWithProperty(key: "speed", text: "Speed"))
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WallpaperEngineProjectPropertySchemaCache(limit: 8)

        let first = try cache.schema(from: folder, preferredLanguages: ["en-US"])
        #expect(first.properties.map(\.key) == ["speed"])

        let manifestURL = folder.appendingPathComponent("project.json")
        try Data(manifestWithProperty(key: "density", text: "Density").utf8).write(to: manifestURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 2_000_000)],
            ofItemAtPath: manifestURL.path
        )

        let second = try cache.schema(from: folder, preferredLanguages: ["en-US"])
        #expect(second.properties.map(\.key) == ["density"])
    }

    @Test("Scene settings presentation hides a conditioned group without dropping ungrouped controls")
    func sceneSettingsPresentationHidesConditionedGroupWithoutDroppingUngroupedControls() throws {
        let manifest = """
        {
          "general": {
            "properties": {
              "advanced": { "type": "bool", "text": "Advanced", "value": false, "order": 1 },
              "advancedGroup": { "type": "group", "text": "Advanced Settings", "condition": "advanced.value == true", "order": 2 },
              "advancedSize": { "type": "slider", "text": "Advanced Size", "value": 1, "min": 0, "max": 2, "order": 3 }
            }
          }
        }
        """
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(manifest.utf8),
            preferredLanguages: ["en-US"]
        )

        let hidden = WPEProjectSettingsPresentation(
            schema: schema,
            overrides: [:],
            excludedKeys: ["schemecolor"]
        )
        let visible = WPEProjectSettingsPresentation(
            schema: schema,
            overrides: ["advanced": .bool(true)],
            excludedKeys: ["schemecolor"]
        )

        #expect(hidden.sections.map(\.title) == ["Settings"])
        #expect(hidden.sections[0].properties.map(\.key) == ["advanced"])
        #expect(visible.sections.map(\.title) == ["Settings", "Advanced Settings"])
        #expect(visible.sections[1].properties.map(\.key) == ["advancedSize"])
    }

    @Test("A project.json symlinked to a device is unreadable", .timeLimit(.minutes(1)))
    func deviceSymlinkManifestIsUnreadable() throws {
        let folder = try makeProjectFolder(manifest: "")
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest = folder.appendingPathComponent("project.json")
        try FileManager.default.removeItem(at: manifest)
        try FileManager.default.createSymbolicLink(atPath: manifest.path, withDestinationPath: "/dev/zero")

        #expect(throws: WPEProjectError.manifestUnreadable) { try WallpaperEngineProject.read(from: folder) }
    }

    @Test("A project.json over the size cap is unreadable")
    func oversizedManifestIsUnreadable() throws {
        let padding = String(repeating: "a", count: 5 * 1024 * 1024)
        let folder = try makeProjectFolder(manifest: #"{"file":"index.html","type":"web","description":"\#(padding)"}"#)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(throws: WPEProjectError.manifestUnreadable) { try WallpaperEngineProject.read(from: folder) }
    }

    @Test("Duplicate top-level manifest keys are rejected", arguments: [
        #"{"file":"index.html","type":"web","file":"other.html"}"#,
        #"{"file":"index.html","type":"web","file":"other.html"}"#,
    ])
    func duplicateTopLevelKeysAreRejected(manifest: String) throws {
        let folder = try makeProjectFolder(manifest: manifest)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(throws: WPEProjectError.self) { try WallpaperEngineProject.read(from: folder) }
    }

    private func makeProjectFolder(manifest: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPEProjectPropertiesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: folder.appendingPathComponent("project.json"))
        return folder
    }

    private func manifestWithProperty(key: String, text: String) -> String {
        """
        {
          "file": "scene.json",
          "type": "Scene",
          "general": {
            "properties": {
              "\(key)": { "type": "slider", "text": "\(text)", "value": 1, "min": 0, "max": 10, "order": 1 }
            }
          }
        }
        """
    }

    /// `JSONSerialization` hands back JSON `0`/`1` as `NSNumber`, and `NSNumber as? Bool`
    /// succeeds for those — so a slider whose default is 0 or 1 would collapse to `.bool(false)`.
    @Test("A slider defaulting to 0 or 1 stays numeric instead of collapsing to a bool")
    func sliderDefaultsOfZeroOrOneStayNumeric() throws {
        let manifest = """
        {
          "file": "scene.json", "type": "Scene",
          "general": { "properties": {
            "blur":       { "type": "slider", "text": "Blur",  "min": 0, "max": 1, "value": 0,   "order": 1 },
            "opacity":    { "type": "slider", "text": "Op",    "min": 0, "max": 1, "value": 1,   "order": 2 },
            "reflection": { "type": "slider", "text": "Refl",  "min": 0, "max": 1, "value": 0.9, "order": 3 },
            "water":      { "type": "bool",   "text": "Water", "value": true,  "order": 4 },
            "stars":      { "type": "bool",   "text": "Stars", "value": false, "order": 5 },
            "interp":     { "type": "combo",  "text": "Interp", "value": 0, "order": 6,
                            "options": [{"label":"Linear","value":0},{"label":"Cubic","value":1}] }
          } }
        }
        """
        let schema = try WallpaperEngineProjectPropertySchema.parse(data: Data(manifest.utf8))
        let values = schema.effectiveValues(overrides: [:])
        #expect(values["blur"] == .number(0))
        #expect(values["opacity"] == .number(1))
        // Unchanged behaviour: a non-0/1 slider and both real bools.
        #expect(values["reflection"] == .number(0.9))
        #expect(values["water"] == .bool(true))
        #expect(values["stars"] == .bool(false))
        let interp = try #require(schema.properties.first { $0.key == "interp" })
        #expect(interp.options.map(\.value) == [.number(0), .number(1)])
    }
}

@Suite("Wallpaper Engine workshop preset manifests")
struct WallpaperEnginePresetManifestTests {
    private func project(_ manifest: String) throws -> WallpaperEngineProject {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("preset-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(manifest.utf8).write(to: folder.appendingPathComponent("project.json"))
        return try WallpaperEngineProject.read(from: folder)
    }

    @Test("Unreadable preset values are dropped, not fatal to the manifest")
    func unsupportedPresetValueShapesAreSkipped() throws {
        let parsed = try project("""
        {
          "workshopid": "3509243656", "type": "Scene",
          "dependency": "3448877775",
          "preset": { "windspeed": 0.35, "future": { "nested": 1 }, "list": [1, 2] }
        }
        """)

        #expect(parsed.scenePreset() != nil)
        #expect(parsed.presetValues?["windspeed"] == .number(0.35))
        #expect(parsed.presetValues?["future"] == nil)
        #expect(parsed.presetValues?["list"] == nil)
        #expect(parsed.presetValues?.count == 1)
    }
}
@Suite("Wallpaper Engine preset entry-file states")
struct WallpaperEnginePresetEntryFileTests {
    private func project(_ manifest: String) throws -> WallpaperEngineProject {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("entry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(manifest.utf8).write(to: folder.appendingPathComponent("project.json"))
        return try WallpaperEngineProject.read(from: folder)
    }

    private let base = #""workshopid": "3509243656", "type": "Scene", "dependency": "3448877775", "preset": {"a": 1}"#

    @Test("An unsafe file path stays malformed for a preset")
    func unsafeFileIsMalformedForPreset() {
        #expect(throws: WPEProjectError.self) {
            _ = try project("{ \(base), \"file\": \"../../escape\" }")
        }
    }

    @Test("A preset converts to a library entry; an ordinary wallpaper does not")
    func presetConvertsToScenePreset() throws {
        let preset = try #require(try project("{ \(base), \"title\": \"Sunset\" }").scenePreset())
        #expect(preset.id == "3509243656")
        #expect(preset.baseWorkshopID == "3448877775")
        #expect(preset.name == "Sunset")
        #expect(preset.source == .workshop(workshopID: preset.id))

        let ordinary = try project(#"{ "workshopid": "3509243656", "type": "Scene", "file": "scene.pkg" }"#)
        #expect(ordinary.scenePreset() == nil)
    }
}

@Suite("Wallpaper Engine project workshop id")
struct WallpaperEngineProjectWorkshopIDTests {
    /// A re-upload whose author kept the original item's `workshopid`.
    private static let manifest = #"{ "workshopid": "2585024298", "title": "Lunar Tear [4K]", "type": "Scene", "file": "scene.pkg" }"#

    private func workshopID(inFolder relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("workshop-id-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(Self.manifest.utf8).write(to: folder.appendingPathComponent("project.json"))
        return try WallpaperEngineProject.read(from: folder).workshopID
    }

    @Test("In Steam's Workshop folder the folder name is the item id, whatever the manifest says")
    func steamFolderNameWinsOverManifestID() throws {
        #expect(try workshopID(inFolder: "steamapps/workshop/content/431960/3159206868") == "3159206868")
    }
}

/// A Workshop preset's `preset` map mirrors the manifest's whole property list,
/// decorative rows included; those rows carry an empty string.
@Suite("Preset layer is filtered to declared editable properties")
struct ScenePresetLayerFilterTests {
    private let manifest = """
    {
      "general": { "properties": {
        "brightness":  { "type": "slider", "value": 1.0, "min": 0, "max": 2, "text": "Brightness" },
        "tint":        { "type": "color",  "value": "1 1 1", "text": "Tint" },
        "caption":     { "type": "textinput", "value": "hello", "text": "Caption" },
        "_2222":       { "type": "text",   "value": "", "text": "— section label —" },
        "maingroup":   { "type": "group",  "value": "", "text": "Main settings" }
      } }
    }
    """

    private func schema() throws -> WallpaperEngineProjectPropertySchema {
        try WallpaperEngineProjectPropertySchema.parse(
            data: Data(manifest.utf8), preferredLanguages: ["en-US"]
        )
    }

    @Test("Keys this wallpaper no longer declares are dropped")
    func undeclaredKeysAreDropped() throws {
        let filtered = try schema().declaredEditableValues([
            "brightness": .number(0.4),
            "removedInAnUpdate": .number(9)
        ])
        #expect(filtered["removedInAnUpdate"] == nil)
        #expect(filtered.count == 1)
    }
}
