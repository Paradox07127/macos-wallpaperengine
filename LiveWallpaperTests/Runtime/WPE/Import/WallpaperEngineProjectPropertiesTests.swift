import Foundation
import Testing
import LiveWallpaperCore
@testable import LiveWallpaper

@Suite("Wallpaper Engine project custom properties")
struct WallpaperEngineProjectPropertiesTests {
    @Test("An includes spelling inside a quoted array member cannot replace the real call", arguments: [
        "['a.includes(b)', 'x'].includes(text.value)",
        "['x', 'a.includes(b)'].includes(text.value)",
    ])
    func quotedIncludesMember(condition: String) {
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: condition, values: ["text": .string("a.includes(b)")]
        ))
    }

    @Test("Quoted condition literals keep logical and list separators as data", arguments: [
        "text.value == 'a&&b'", "text.value == 'a||b'",
        "text.value == 'a,b'", "['other', 'a,b'].includes(text.value)",
        "text.value != 'a==b'", "text.value != 'a!=b'",
    ])
    func quotedConditionSeparators(condition: String) {
        let value = if condition.contains("a&&b") {
            "a&&b"
        } else if condition.contains("a||b") {
            "a||b"
        } else if condition.contains("a,b") {
            "a,b"
        } else {
            "other"
        }
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: condition, values: ["text": .string(value)]
        ))
    }

    @Test("Quoted separators cannot create an extra OR branch")
    func quotedConditionDoesNotIntroduceBranch() {
        #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "text.value != 'a||enabled'",
            values: ["text": .string("a||enabled"), "enabled": .bool(true)]
        ))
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

    @Test("Empty includes arrays and trailing commas do not invent an empty-string member")
    func emptyIncludesAndLegacyCoercion() {
        for condition in ["[].includes(text.value)", "['x',].includes(text.value)"] {
            #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
                condition: condition, values: ["text": .string("")]
            ))
        }
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "[''].includes(text.value)", values: ["text": .string("")]
        ))
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "kind.value == '2' && !!enabled", values: ["kind": .number(2), "enabled": .bool(true)]
        ))
    }

    @Test("Strict conditions distinguish authored primitive types and exact numeric equality")
    func strictConditionTypes() {
        let cases: [(WallpaperEngineProjectPropertyValue, String, Bool)] = [
            (.number(2), "value.value === 2", true),
            (.number(2), "value.value !== 3", true),
            (.number(2), "value.value === '2'", false),
            (.number(2), "value.value !== '2'", true),
            (.string("2"), "value.value === '2'", true),
            (.string("true"), "value.value === 'true'", true),
            (.bool(true), "value.value === true", true),
            (.bool(true), "value.value === 'true'", false),
            (.number(2.0000005), "value.value === 2", false),
            (.number(-0.0), "value.value === 0", true),
            (.number(.nan), "value.value === 2", false),
            (.string("é"), "value.value === 'e\u{301}'", false),
            (.string("\u{301}a"), "value.value === '\u{301}a'", true),
            (.string("\u{301}a"), "value.value === \"\u{301}a\"", true),
        ]
        for (value, condition, expected) in cases {
            #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
                condition: condition, values: ["value": value]
            ) == expected, "\(condition) for \(value)")
        }
        // Preserve the separately established legacy loose-coercion contract.
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "value.value == '2'", values: ["value": .number(2)]
        ))
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "value.value == 2", values: ["value": .number(2.0000005)]
        ))
    }

    @Test("Ordered numeric conditions implement inclusive bounds and preserve logical groups")
    func orderedNumericConditions() {
        for condition in ["level.value >= 2", "level.value <= 2", "level.value > 1",
                          "level.value < 3", "level.value > -2.5 && level.value <= 2e0",
                          "level.value < 0 || level.value >= 2"] {
            #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
                condition: condition, values: ["level": .number(2)]
            ), "\(condition)")
        }
        for condition in ["level.value > 2", "level.value < 2", "level.value >= 3", "level.value <= 1"] {
            #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
                condition: condition, values: ["level": .number(2)]
            ))
        }
        for value in [Double.nan, Double.infinity, -Double.infinity] {
            #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
                condition: "level.value >= 0 && level.value <= 100", values: ["level": .number(value)]
            ))
        }
    }

    @Test("Strict operator spellings inside strings are data")
    func quotedStrictOperatorLiterals() {
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "text.value === 'a>=b&&c||d'", values: ["text": .string("a>=b&&c||d")]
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

    @Test("Unresolvable condition identifiers behave like JS undefined")
    func conditionUnresolvableIdentifiers() {
        // Real-workshop typo (`value==ture` on workshop 3800044547): both
        // identifiers are undefined and `undefined == undefined` keeps the
        // property visible, matching Wallpaper Engine.
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "value==ture", values: [:]
        ))
        #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "value!=ture", values: [:]
        ))
        // A defined side never equals undefined, whichever side it sits on.
        #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "missing == 'x'", values: [:]
        ))
        #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "missing == present", values: ["present": .bool(true)]
        ))
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "missing != 'x'", values: [:]
        ))
        // A bare unquoted token is an identifier, so a defined property can
        // compare against another property's value, not just literals.
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "mode == other.value", values: ["mode": .string("a"), "other": .string("a")]
        ))
        #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "mode == other.value", values: ["mode": .string("a"), "other": .string("b")]
        ))
    }

    @Test("Loose equality compares a number and a numeric string by value")
    func looseEqualityNumericStrings() {
        for condition in ["value == '2.0'", "value == '02'", "value == \"2\"", "'2.0' == value.value"] {
            #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
                condition: condition, values: ["value": .number(2)]
            ), "\(condition)")
        }
        #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "value != '2.0'", values: ["value": .number(2)]
        ))
        #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "value == 2", values: ["value": .string("2.0")]
        ))
        #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
            condition: "value == 'two'", values: ["value": .number(2)]
        ))
    }

    @Test("Unsupported equality operands fail closed instead of reading as undefined")
    func looseEqualityUnsupportedExpressions() {
        let values: [String: WallpaperEngineProjectPropertyValue] = ["speed": .number(1), "threshold": .number(2)]
        for condition in ["speed.value + 1 == threshold.value + 1", "authorCall() == otherCall()",
                          "a b == c d", "speed.value + 1 != threshold.value"] {
            #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
                condition: condition, values: values
            ), "\(condition)")
        }
    }

    @Test("Boolean groups preserve precedence, unary negation and atomic includes calls")
    func parenthesizedConditionGroups() {
        let values: [String: WallpaperEngineProjectPropertyValue] = ["a": .bool(true), "b": .bool(false),
                                                                     "level": .number(2), "text": .string("(a||b)")]
        for condition in ["(a.value)", "((a.value || b.value) && level.value >= 2)",
                          "!(b.value || level.value < 2)", "!!(a.value && !b.value)",
                          "(['x', '(a||b)'].includes(text.value) && (a.value || b.value))",
                          "(text.value === '(a||b)')", "(a.value) == (true)", "(level.value) == 2"] {
            #expect(WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(
                condition: condition, values: values
            ), "\(condition)")
        }
        for condition in ["(a.value || b.value) && level.value > 2", "!(a.value && !b.value)"] {
            #expect(!WallpaperEngineProjectPropertySchema.visiblePropertyConditionMatches(condition: condition, values: values))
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

    @Test("Parses localized web project properties in Wallpaper Engine order")
    func parsesLocalizedProjectProperties() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(sampleManifest.utf8),
            preferredLanguages: ["zh-Hans", "en-US"]
        )

        #expect(schema.hasMeaningfulSettings)
        #expect(schema.properties.map(\.key) == [
            "text_music",
            "music",
            "bgmvolume",
            "modelresolution",
            "customtext"
        ])

        let volume = try #require(schema.properties.first { $0.key == "bgmvolume" })
        #expect(volume.displayText == "音量")
        #expect(volume.type == .slider)
        #expect(volume.minimum == 0)
        #expect(volume.maximum == 100)
        #expect(volume.step == 1)
        #expect(volume.defaultValue == .number(20))

        let resolution = try #require(schema.properties.first { $0.key == "modelresolution" })
        #expect(resolution.type == .combo)
        #expect(resolution.options.map(\.displayLabel) == ["4K", "8K"])
        #expect(resolution.defaultValue == .string("8k"))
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

    #if !LITE_BUILD
    @Test("A scene texture gets a settings row while its property value still cannot reach rendering")
    @MainActor
    func sceneTextureRowIsShownWithoutAnEditableValue() throws {
        let manifest = """
        {
          "general": {
            "properties": {
              "background": { "type": "scenetexture", "text": "Background", "value": "" }
            }
          }
        }
        """

        let schema = try WallpaperEngineProjectPropertySchema.parse(data: Data(manifest.utf8))
        let presentation = WPEProjectSettingsPresentation(schema: schema, overrides: [:])

        #expect(presentation.visibleKeys == ["background"])
        #expect(schema.properties.contains { WPESceneCustomSettingsCard.isSceneSettingCandidate($0) })
        #expect(schema.declaredEditableValues(["background": .string("/untrusted/image.png")]).isEmpty)
    }
    #endif

    @Test("Resolves raw WPE keys and identifiers to readable labels; keeps author text")
    func resolvesDisplayKeysAndIdentifiers() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(displayNameResolutionManifest.utf8),
            preferredLanguages: ["en-US"]
        )
        let labels = Dictionary(uniqueKeysWithValues: schema.properties.map { ($0.key, $0.displayText) })
        #expect(labels["pknown"] == "Scheme Color")
        #expect(labels["psnake"] == "Particle Density")
        #expect(labels["pbrowse"] == "Bloom Strength")
        #expect(labels["pcamel"] == "modelResolution")
        #expect(labels["pauthor"] == "Artist Label: Keep as Written")
        #expect(schema.properties.allSatisfy { !$0.displayText.hasPrefix("ui_browse_properties_") })
        #expect(schema.properties.allSatisfy { !$0.displayText.contains("_") })
    }

    @Test("Evaluates common Wallpaper Engine display conditions against current values")
    func evaluatesDisplayConditions() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(sampleManifest.utf8),
            preferredLanguages: ["en-US"]
        )

        let defaultValues = schema.effectiveValues(overrides: [:])
        #expect(schema.visibleProperties(values: defaultValues).contains { $0.key == "bgmvolume" })

        let mutedValues = schema.effectiveValues(overrides: ["music": .bool(false)])
        #expect(!schema.visibleProperties(values: mutedValues).contains { $0.key == "bgmvolume" })
    }

    @Test("Evaluates Wallpaper Engine OR and includes display conditions")
    func evaluatesCompoundDisplayConditions() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(compoundConditionManifest.utf8),
            preferredLanguages: ["en-US"]
        )

        let defaultValues = schema.effectiveValues(overrides: [:])
        let defaultVisible = schema.visibleProperties(values: defaultValues).map(\.key)
        #expect(defaultVisible.contains("backgroundimage"))
        #expect(defaultVisible.contains("dockslot"))

        let hiddenValues = schema.effectiveValues(overrides: [
            "backgroundsource": .number(1),
            "slotcount": .number(1)
        ])
        let hiddenVisible = schema.visibleProperties(values: hiddenValues).map(\.key)
        #expect(!hiddenVisible.contains("backgroundimage"))
        #expect(!hiddenVisible.contains("dockslot"))
    }

    @Test("Flags embedded ad/donation/link properties, keeps real settings")
    func detectsPromotionalLinkProperties() throws {
        let manifest = """
        {
          "general": {
            "properties": {
              "windspeed": { "type": "slider", "text": "Wind Speed", "value": 5, "min": 0, "max": 10 },
              "clock": { "type": "combo", "text": "<h2>🕑Clock type<h2>", "value": "1", "options": [{"label":"Digital","value":"1"}] },
              "schemecolor": { "type": "color", "text": "ui_browse_properties_scheme_color", "value": "1 1 1" },
              "koflink": { "type": "bool", "text": "<a href='https://ko-fi.com/abc'>Support me</a>", "value": true },
              "qr": { "type": "color", "text": "<img src='http://qq.com/x.png'>", "value": "1 1 1" },
              "bbyy": { "type": "bool", "text": "显示赞助信息 Display sponsorship", "value": false },
              "ahrefhttpskoficomabcdefghijklmnopqrstuvwxyz": { "type": "bool", "text": "buy me a coffee", "value": true },
              "enableparallaxdepthoffieldforbackgroundlayers": { "type": "bool", "text": "Real Setting", "value": true },
              "bgsource": { "type": "combo", "text": "Background Source", "value": "a", "options": [{"label":"Default","value":"https://example.com/default.jpg"}] },
              "sociallinks": { "type": "combo", "text": "Links", "value": "1", "options": [{"label":"<a href='https://x.com'>Follow</a>","value":"1"}] }
            }
          }
        }
        """
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(manifest.utf8),
            preferredLanguages: ["en-US"],
            includeSchemeColor: true
        )
        let promo = Dictionary(uniqueKeysWithValues: schema.properties.map { ($0.key, $0.isPromotionalLink) })

        #expect(promo["windspeed"] == false)
        #expect(promo["clock"] == false)
        #expect(promo["schemecolor"] == false)
        #expect(promo["enableparallaxdepthoffieldforbackgroundlayers"] == false)
        #expect(promo["bgsource"] == false)

        #expect(promo["koflink"] == true)
        #expect(promo["qr"] == true)
        #expect(promo["bbyy"] == true)
        #expect(promo["ahrefhttpskoficomabcdefghijklmnopqrstuvwxyz"] == true)
        #expect(promo["sociallinks"] == true)
    }

    @Test("HTMLConfig persists Wallpaper Engine project property overrides")
    func htmlConfigPersistsProjectPropertyOverrides() throws {
        let config = HTMLConfig(
            physicalPixelLayout: true,
            wallpaperEngineProjectProperties: [
                "bgmvolume": .number(33),
                "mouseactions": .bool(true),
                "modelresolution": .string("4k")
            ]
        )

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(HTMLConfig.self, from: data)

        #expect(decoded.wallpaperEngineProjectProperties["bgmvolume"] == .number(33))
        #expect(decoded.wallpaperEngineProjectProperties["mouseactions"] == .bool(true))
        #expect(decoded.wallpaperEngineProjectProperties["modelresolution"] == .string("4k"))
        #expect(decoded.physicalPixelLayout)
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

    @Test("Wallpaper Engine project identity keys are stable per HTML folder source")
    func projectIdentityKeysAreStablePerHTMLFolderSource() throws {
        let sourceA = HTMLSource.folder(bookmarkData: Data([0x01, 0x02, 0x03]), indexFileName: "index.html")
        let sourceARepeat = HTMLSource.folder(bookmarkData: Data([0x01, 0x02, 0x03]), indexFileName: "index.html")
        let sourceB = HTMLSource.folder(bookmarkData: Data([0x04, 0x05, 0x06]), indexFileName: "index.html")

        let keyA = try #require(WallpaperEngineProjectIdentity.key(source: sourceA))
        let keyARepeat = try #require(WallpaperEngineProjectIdentity.key(source: sourceARepeat))
        let keyB = try #require(WallpaperEngineProjectIdentity.key(source: sourceB))

        #expect(keyA == keyARepeat)
        #expect(keyA != keyB)
        #expect(WallpaperEngineProjectIdentity.key(source: .url(URL(string: "https://example.com")!)) == nil)
    }

    @Test("Web property bridge uses user overrides over project defaults")
    func bridgeUsesOverridesOverDefaults() throws {
        let folder = try makeProjectFolder(manifest: sampleManifest)
        defer { try? FileManager.default.removeItem(at: folder) }

        let schema = try #require(WallpaperEngineWebPropertyBridge.parseSchema(forFolder: folder))
        let script = try #require(WallpaperEngineWebPropertyBridge.bootstrapScript(
            schema: schema,
            overrides: [
                "bgmvolume": .number(33),
                "music": .bool(false),
                "modelresolution": .string("4k")
            ]
        ))

        #expect(script.contains("\"bgmvolume\":{\"value\":33}"))
        #expect(script.contains("\"music\":{\"value\":false}"))
        #expect(script.contains("\"modelresolution\":{\"value\":\"4k\"}"))
        #expect(!script.contains("\"schemecolor\""))
    }

    @Test("Inspector schema loader accepts WPE web folders even when origin metadata is absent")
    func inspectorSchemaLoaderAcceptsFolderWithoutOrigin() async throws {
        let folder = try makeProjectFolder(manifest: sampleManifest)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bookmark = try folder.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        let outcome = await WPEProjectCustomSettingsSchemaLoader.load(
            source: .folder(bookmarkData: bookmark, indexFileName: "index.html"),
            wpeOrigin: nil
        )

        let schema = try #require(outcome.schema)
        #expect(schema.hasMeaningfulSettings)
        #expect(schema.properties.contains { $0.key == "bgmvolume" })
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

    @Test("Project property schema cache separates schemecolor inclusion")
    func schemaCacheSeparatesSchemeColorInclusion() throws {
        let folder = try makeProjectFolder(manifest: sampleManifest)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WallpaperEngineProjectPropertySchemaCache(limit: 8)

        let hidden = try cache.schema(from: folder, preferredLanguages: ["en-US"], includeSchemeColor: false)
        let visible = try cache.schema(from: folder, preferredLanguages: ["en-US"], includeSchemeColor: true)

        #expect(!hidden.properties.contains { $0.key == "schemecolor" })
        #expect(visible.properties.contains { $0.key == "schemecolor" })
    }

    @Test("Scene settings presentation groups visible controls by project group and skips scheme color")
    func sceneSettingsPresentationGroupsControlsAndSkipsSchemeColor() throws {
        let manifest = """
        {
          "general": {
            "properties": {
              "schemecolor": { "type": "color", "text": "ui_browse_properties_scheme_color", "value": "1 1 1", "order": 1 },
              "mainGroup": { "type": "group", "text": "Main Settings", "order": 2 },
              "enabled": { "type": "bool", "text": "Enabled", "value": true, "order": 3 },
              "volume": { "type": "slider", "text": "Volume", "value": 20, "min": 0, "max": 100, "condition": "enabled", "order": 4 },
              "hiddenVolume": { "type": "slider", "text": "Hidden Volume", "value": 10, "min": 0, "max": 100, "condition": "!enabled", "order": 5 },
              "dockGroup": { "type": "group", "text": "Dock Settings", "order": 6 },
              "dockEnabled": { "type": "bool", "text": "Dock Enabled", "value": false, "order": 7 },
              "dockSize": { "type": "slider", "text": "Dock Size", "value": 1, "min": 0, "max": 2, "condition": "dockEnabled.value == true", "order": 8 },
              "support": { "type": "bool", "text": "<a href='https://ko-fi.com/example'>Support</a>", "value": true, "order": 9 }
            }
          }
        }
        """
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(manifest.utf8),
            preferredLanguages: ["en-US"],
            includeSchemeColor: true
        )

        let presentation = WPEProjectSettingsPresentation(
            schema: schema,
            overrides: [:],
            excludedKeys: ["schemecolor"]
        )

        #expect(presentation.sections.map(\.title) == ["Main Settings", "Dock Settings"])
        #expect(presentation.sections[0].properties.map(\.key) == ["enabled", "volume"])
        #expect(presentation.sections[1].properties.map(\.key) == ["dockEnabled"])
        #expect(!presentation.visibleKeys.contains("schemecolor"))
        #expect(!presentation.visibleKeys.contains("support"))
    }

    @Test("Scene settings presentation recomputes section children from overrides")
    func sceneSettingsPresentationRecomputesSectionsFromOverrides() throws {
        let manifest = """
        {
          "general": {
            "properties": {
              "dockGroup": { "type": "group", "text": "Dock Settings", "order": 1 },
              "dockEnabled": { "type": "bool", "text": "Dock Enabled", "value": false, "order": 2 },
              "dockSize": { "type": "slider", "text": "Dock Size", "value": 1, "min": 0, "max": 2, "condition": "dockEnabled.value == true", "order": 3 }
            }
          }
        }
        """
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(manifest.utf8),
            preferredLanguages: ["en-US"]
        )

        let presentation = WPEProjectSettingsPresentation(
            schema: schema,
            overrides: ["dockEnabled": .bool(true)],
            excludedKeys: ["schemecolor"]
        )

        #expect(presentation.sections.count == 1)
        #expect(presentation.sections[0].properties.map(\.key) == ["dockEnabled", "dockSize"])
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

    @Test("Scene settings presentation shows author text rows in their group, honours conditions and hides promotional or empty text")
    func sceneSettingsPresentationShowsAuthorTextRows() throws {
        let manifest = """
        {
          "general": {
            "properties": {
              "g": { "type": "group", "text": "g", "order": 0 },
              "showcycle": { "type": "bool", "text": "Show cycle", "value": true, "order": 1 },
              "note": { "type": "text", "text": "Day cycle: 1 = 90 s", "condition": "showcycle.value == true", "order": 2 },
              "promo": { "type": "text", "text": "<a href=\\"https://ko-fi.com/x\\">Ko-fi</a>", "order": 3 },
              "blank": { "type": "text", "text": "", "order": 4 }
            }
          }
        }
        """
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(manifest.utf8),
            preferredLanguages: ["en-US"]
        )

        let shown = WPEProjectSettingsPresentation(schema: schema, overrides: [:])
        let hidden = WPEProjectSettingsPresentation(schema: schema, overrides: ["showcycle": .bool(false)])

        #expect(shown.sections.map(\.id) == ["g"])
        #expect(shown.sections.first?.properties.map(\.key) == ["showcycle", "note"])
        #expect(shown.visibleKeys == ["showcycle"])
        #expect(hidden.sections.map(\.id) == ["g"])
        #expect(hidden.sections.first?.properties.map(\.key) == ["showcycle"])
    }

    @Test("Scene settings presentation starts with all sections collapsed")
    func sceneSettingsPresentationStartsWithAllSectionsCollapsed() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(groupedSceneSettingsManifest(propertyCount: 2).utf8),
            preferredLanguages: ["en-US"]
        )
        let presentation = WPEProjectSettingsPresentation(schema: schema, overrides: [:])

        #expect(!presentation.sections.isEmpty)
        #expect(presentation.rows(expandedSectionIDs: []).allSatisfy { row in
            if case .sectionHeader = row { return true }
            return false
        })
    }

    @Test("Scene settings presentation flattens expanded sections into all stable rows")
    func sceneSettingsPresentationFlattensExpandedSectionsIntoAllRows() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(groupedSceneSettingsManifest(propertyCount: 5).utf8),
            preferredLanguages: ["en-US"]
        )
        let presentation = WPEProjectSettingsPresentation(schema: schema, overrides: [:])

        let collapsedRows = presentation.rows(expandedSectionIDs: [])
        let expandedRows = presentation.rows(expandedSectionIDs: ["mainGroup"])

        #expect(collapsedRows.map(\.id) == ["section:mainGroup"])
        #expect(expandedRows.map(\.id) == [
            "section:mainGroup",
            "property:setting1",
            "property:setting2",
            "property:setting3",
            "property:setting4",
            "property:setting5"
        ])
    }

    @Test("Scene settings presentation includes every property in expanded large sections")
    func sceneSettingsPresentationIncludesEveryPropertyInExpandedLargeSections() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(groupedSceneSettingsManifest(propertyCount: 12).utf8),
            preferredLanguages: ["en-US"]
        )
        let presentation = WPEProjectSettingsPresentation(schema: schema, overrides: [:])
        let rows = presentation.rows(expandedSectionIDs: ["mainGroup"])

        #expect(rows.count == 13)
        #expect(rows.first?.id == "section:mainGroup")
        #expect(rows.last?.id == "property:setting12")
    }

    private var sampleManifest: String {
        """
        {
          "file": "index.html",
          "type": "Web",
          "general": {
            "localization": {
              "en-us": {
                "ui_music": "Music",
                "ui_volume": "Volume",
                "ui_custom_text": "Custom Text"
              },
              "zh-chs": {
                "ui_music": "背景音乐",
                "ui_volume": "音量",
                "ui_custom_text": "自定义文字"
              }
            },
            "properties": {
              "schemecolor": { "type": "color", "text": "ui_browse_properties_scheme_color", "value": "1 1 1", "order": 0 },
              "text_music": { "type": "text", "text": "<h4>ui_music</h4>", "order": 100, "index": 0 },
              "music": { "type": "bool", "text": "ui_music", "value": true, "order": 101, "index": 1 },
              "bgmvolume": { "type": "slider", "text": "ui_volume", "value": 20, "min": 0, "max": 100, "step": 1, "condition": "music.value == true", "order": 102, "index": 2 },
              "modelresolution": {
                "type": "combo",
                "text": "Model Resolution",
                "value": "8k",
                "order": 103,
                "index": 3,
                "options": [
                  { "label": "4K", "value": "4k" },
                  { "label": "8K", "value": "8k" }
                ]
              },
              "customtext": { "type": "textinput", "text": "ui_custom_text", "value": "Hello", "order": 104, "index": 4 }
            }
          }
        }
        """
    }

    private var compoundConditionManifest: String {
        """
        {
          "file": "index.html",
          "type": "Web",
          "general": {
            "properties": {
              "backgroundsource": { "type": "slider", "text": "Background Source", "value": 2, "min": 0, "max": 4, "order": 100 },
              "backgroundimage": { "type": "file", "text": "Background Image", "value": "", "condition": "backgroundsource.value == 2 || backgroundsource.value == 3", "order": 101 },
              "slotcount": { "type": "slider", "text": "Slot Count", "value": 2, "min": 1, "max": 5, "order": 102 },
              "dockslot": { "type": "bool", "text": "Dock Slot", "value": true, "condition": "[2, 3, 4].includes(slotcount.value)", "order": 103 }
            }
          }
        }
        """
    }

    private var displayNameResolutionManifest: String {
        """
        {
          "file": "index.html",
          "type": "Web",
          "general": {
            "properties": {
              "pknown":  { "type": "slider", "text": "ui_browse_properties_scheme_color", "value": 1, "min": 0, "max": 1, "order": 0 },
              "psnake":  { "type": "slider", "text": "particle_density", "value": 1, "min": 0, "max": 1, "order": 1 },
              "pbrowse": { "type": "slider", "text": "ui_browse_properties_bloom_strength", "value": 1, "min": 0, "max": 1, "order": 2 },
              "pcamel":  { "type": "combo", "text": "modelResolution", "value": "4k", "order": 3, "options": [ { "label": "4K", "value": "4k" } ] },
              "pauthor": { "type": "textinput", "text": "Artist Label: Keep as Written", "value": "", "order": 4 }
            }
          }
        }
        """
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

    @Test("Repeated keys below the top level, or inside string values, are not duplicates", arguments: [
        #"{"file":"index.html","type":"web","general":{"properties":{"a":{"value":1,"value":2}}}}"#,
        #"{"file":"index.html","type":"web","title":"\"file\": x","description":"{\"type\":1, [\"file\":"}"#,
        #"{"file":"index.html","type":"web","dependencies":["file","file"],"preset":{"type":1}}"#,
    ])
    func nonTopLevelRepeatsAreAccepted(manifest: String) throws {
        let folder = try makeProjectFolder(manifest: manifest)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(try WallpaperEngineProject.read(from: folder).entryFile == "index.html")
    }

    @Test("A declared type that disagrees with the entry file's extension is rejected", arguments: [
        #"{"file":"index.html","type":"video"}"#,
        #"{"file":"x.exe","type":"scene"}"#,
    ])
    func mismatchedDeclaredTypeIsRejected(manifest: String) throws {
        let folder = try makeProjectFolder(manifest: manifest)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(throws: WPEProjectError.manifestMalformed("Project type does not match its entry file")) {
            try WallpaperEngineProject.read(from: folder)
        }
    }

    @Test("The entry file's extension or URL prefix decides the type", arguments: [
        (#"{"file":"scene.json"}"#, WPEType.scene),
        (#"{"file":"SCENE.PKG","type":"Scene"}"#, WPEType.scene),
        (#"{"file":"https://example.com","type":"web"}"#, WPEType.web),
    ])
    func entryFileDecidesType(manifest: String, expected: WPEType) throws {
        let folder = try makeProjectFolder(manifest: manifest)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(try WallpaperEngineProject.read(from: folder).type == expected)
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

    private func groupedSceneSettingsManifest(propertyCount: Int) -> String {
        let settings = (1...propertyCount).map { index in
            """
              "setting\(index)": { "type": "bool", "text": "Setting \(index)", "value": false, "order": \(index + 1) }
            """
        }.joined(separator: ",\n")

        return """
        {
          "file": "scene.json",
          "type": "Scene",
          "general": {
            "properties": {
              "mainGroup": { "type": "group", "text": "Main Settings", "order": 1 },
        \(settings)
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

    @Test("Preset manifest yields base workshop id and override values")
    func parsesPresetFields() throws {
        let parsed = try project("""
        {
          "workshopid": "3509243656", "title": "Sunset Restyle", "type": "Scene",
          "dependency": "3448877775",
          "preset": { "skycolor": "1 0.4 0.2", "windspeed": 0.35, "rain": false }
        }
        """)

        #expect(parsed.scenePreset() != nil)
        #expect(parsed.presetBaseWorkshopID == "3448877775")
        #expect(parsed.presetValues?["skycolor"] == .string("1 0.4 0.2"))
        #expect(parsed.presetValues?["windspeed"] == .number(0.35))
        #expect(parsed.presetValues?["rain"] == .bool(false))
        // The base wallpaper supplies the renderable entry, so a missing `file`
        // must not read as a corrupt manifest.
        #expect(parsed.entryFile.isEmpty)
    }

    @Test("Singular dependency stays out of the plural asset-pack list")
    func presetBaseIsNotAnAssetPackDependency() throws {
        let parsed = try project("""
        {
          "workshopid": "3509243656", "file": "scene.json", "type": "Scene",
          "dependency": "3448877775",
          "dependencies": ["1234567890"],
          "preset": { "windspeed": 0.35 }
        }
        """)

        #expect(parsed.presetBaseWorkshopID == "3448877775")
        #expect(parsed.dependencyWorkshopIDs == ["1234567890"])
    }

    @Test("A dependency without a preset map is an ordinary wallpaper")
    func dependencyAloneIsNotAPreset() throws {
        let parsed = try project("""
        {
          "workshopid": "3509243656", "file": "scene.json", "type": "Scene",
          "dependency": "3448877775"
        }
        """)

        #expect(parsed.scenePreset() == nil)
        #expect(parsed.presetBaseWorkshopID == nil)
        #expect(parsed.presetValues == nil)
    }

    @Test("An empty preset map is still a preset")
    func emptyPresetMapIsStillAPreset() throws {
        let parsed = try project("""
        {
          "workshopid": "3509243656", "type": "Scene",
          "dependency": "3448877775", "preset": {}
        }
        """)

        #expect(parsed.scenePreset() != nil)
        #expect(parsed.presetValues == [:])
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

    @Test("A non-preset manifest still rejects a missing entry file")
    func missingEntryFileStillFailsForOrdinaryWallpapers() throws {
        #expect(throws: WPEProjectError.self) {
            _ = try project("""
            { "workshopid": "3509243656", "title": "Broken", "type": "Scene" }
            """)
        }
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

    @Test("Control: a preset with no file key at all is accepted")
    func absentFileKeyIsAccepted() throws {
        let parsed = try project("{ \(base) }")
        #expect(parsed.scenePreset() != nil)
        #expect(parsed.entryFile.isEmpty)
    }

    @Test("A present-but-unusable file key is malformed, even for a preset")
    func presentButUnusableFileIsMalformed() throws {
        // null / "" / whitespace all decode to a nil `file`, but they are author
        // mistakes — only an absent key means "this item has no entry".
        for bad in ["null", "\"\"", "\"   \""] {
            #expect(throws: WPEProjectError.self) {
                _ = try project("{ \(base), \"file\": \(bad) }")
            }
        }
    }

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

    @Test("Control: outside Steam's layout the manifest id still wins, even over a numeric folder name")
    func manifestIDWinsOutsideSteamLayout() throws {
        #expect(try workshopID(inFolder: "MyScene") == "2585024298")
        #expect(try workshopID(inFolder: "3159206868") == "2585024298")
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

    @Test("A decorative row's empty value cannot clobber a real default")
    func decorativeEmptyValuesAreDropped() throws {
        let schema = try schema()
        let presetLayer: [String: WallpaperEngineProjectPropertyValue] = [
            "brightness": .number(0.4),
            "_2222": .string(""),
            "maingroup": .string("")
        ]

        let filtered = schema.declaredEditableValues(presetLayer)
        #expect(filtered["_2222"] == nil)
        #expect(filtered["maingroup"] == nil)
        // Control: the real value must survive, or the filter is just breaking
        // presets a different way.
        #expect(filtered["brightness"] == .number(0.4))

        let effective = schema.effectiveValues(overrides: filtered)
        #expect(effective["brightness"] == .number(0.4))
        #expect(effective["tint"] == .string("1 1 1"))
    }

    @Test("An empty value the user really typed into a text field survives")
    func editableEmptyStringSurvives() throws {
        let filtered = try schema().declaredEditableValues(["caption": .string("")])
        #expect(filtered["caption"] == .string(""))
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

    @Test("Control: with no schema at all the layer passes through untouched")
    func emptySchemaIsPassThrough() throws {
        let empty = try WallpaperEngineProjectPropertySchema.parse(data: Data("{}".utf8))
        let layer: [String: WallpaperEngineProjectPropertyValue] = ["anything": .number(1)]
        #expect(empty.declaredEditableValues(layer) == layer)
    }

    /// The empty string an unset `file`/`directory`/`textinput` row gets is a web-delivery rule
    /// (`WallpaperEngineWebPropertyBridge`), not a schema default: promoting it here would make
    /// scene presets and `condition` evaluation see `""` where they currently see "unset".
    @Test("An unset file row stays absent from schema defaults")
    func unsetFileRowStaysAbsentFromSchemaDefaults() throws {
        let schema = try WallpaperEngineProjectPropertySchema.parse(data: Data("""
        {
          "general": {
            "properties": {
              "image": { "type": "file", "text": "Custom Image" },
              "cityname": { "type": "textinput", "text": "City" },
              "opacity": { "type": "slider", "text": "Opacity", "value": 50 }
            }
          }
        }
        """.utf8))

        #expect(schema.defaultValues["image"] == nil)
        #expect(schema.defaultValues["cityname"] == nil)
        #expect(schema.defaultValues["opacity"] == .number(50))
    }
}
