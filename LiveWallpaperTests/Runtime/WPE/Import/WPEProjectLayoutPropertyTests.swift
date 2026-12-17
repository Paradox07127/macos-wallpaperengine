import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Wallpaper Engine layout-only user properties")
struct WPEProjectLayoutPropertyTests {
    private typealias Schema = WallpaperEngineProjectPropertySchema

    @Test("The six layout types parse with their own fields and carry no value")
    func layoutTypesParse() throws {
        let schema = try parse("""
        {
          "t": { "type": "title", "text": "Heading", "order": 1 },
          "warn": { "type": "text", "text": "Careful", "alerttype": "warning", "value": "", "order": 2 },
          "plain": { "type": "text", "text": "Plain", "alerttype": "bogus", "value": "", "order": 3 },
          "img": { "type": "image", "image": "assets\\\\sub\\\\logo.png", "alignment": "fit", "url": "https://example.com/x", "value": "", "order": 4 },
          "rule": { "type": "divider", "text": "Section", "value": "", "order": 5 },
          "pulse": { "type": "divider", "style": "pulse", "color": "1 0 0", "value": "", "order": 6 },
          "pulsedefault": { "type": "divider", "style": "pulse", "order": 7 },
          "wave": { "type": "divider", "style": "wave", "hue": 0.75, "order": 8 },
          "unknown": { "type": "divider", "style": "nonsense", "order": 9 },
          "g": { "type": "group", "text": "Group", "open": true, "value": "", "order": 10 },
          "closed": { "type": "group", "text": "Closed", "open": "true", "order": 11 },
          "end": { "type": "groupend", "order": 12 }
        }
        """)
        let byKey = Dictionary(uniqueKeysWithValues: schema.properties.map { ($0.key, $0) })

        #expect(schema.properties.map(\.type) == [.title, .text, .text, .image, .divider, .divider, .divider, .divider, .divider, .group, .group, .groupEnd])
        #expect(schema.properties.allSatisfy { $0.defaultValue == nil })
        #expect(!schema.hasMeaningfulSettings)
        #expect(byKey["warn"]?.alertStyle == .warning)
        #expect(byKey["plain"]?.alertStyle == nil)

        let image = try #require(byKey["img"]?.image)
        #expect(image.path == "assets/sub/logo.png")
        #expect(image.fitsWidth)
        #expect(image.link == URL(string: "https://example.com/x"))

        #expect(byKey["rule"]?.divider == nil)
        #expect(byKey["rule"]?.displayText == "Section")
        #expect(byKey["pulse"]?.divider?.style == .pulse)
        #expect(byKey["pulse"]?.divider?.accent == [1, 0, 0])
        #expect(byKey["pulsedefault"]?.divider?.accent == [0.933333, 0.933333, 0.933333])
        let wave = try #require(byKey["wave"]?.divider)
        #expect(wave.style == .wave)
        #expect(abs(wave.hueRotation - 360 * (0.75 - 198.571429 / 360)) < 0.0001)
        #expect(byKey["unknown"]?.divider?.style == .fade)
        #expect(byKey["g"]?.opensByDefault == true)
        #expect(byKey["closed"]?.opensByDefault == false)
    }

    @Test("An image path outside the project's assets folder is refused", arguments: [
        "../logo.png", "assets/../logo.png", "assets/./logo.png", "assets//logo.png", "C:/assets/logo.png",
        "assets/lo:go.png", "logo.png", "images/logo.png", "assets/logo.exe", "assets/", "/assets/logo.png",
    ])
    func unsafeImagePathIsRefused(path: String) throws {
        let schema = try parse(#"{ "img": { "type": "image", "image": "\#(path)" } }"#)
        #expect(schema.properties.first?.image == nil)
    }

    @Test("Only http(s), mailto and the two Steam pages are accepted as links", arguments: [
        "javascript:alert(1)", "file:///etc/passwd", "https://user:pw@example.com", "https://", "https://exa mple.com",
        "https://example.com/%zz", "steam://url/OtherPage/1", "steam://run/431960", "steam://url/CommunityFilePage/abc",
        "steam://url/WorkshopEula/1/", "mailto:a@b.com?subject=x", "mailto:a@b.com,c@d.com",
        "https://example.com/" + String(repeating: "a", count: 2000),
    ])
    func unsafeLinkIsRefused(link: String) throws {
        #expect(Schema.validatedLink(link) == nil)
        let schema = try parse(#"{ "img": { "type": "image", "image": "assets/logo.png", "url": "\#(link)" } }"#)
        #expect(schema.properties.first?.image?.link == nil)
    }

    @Test("Accepted links", arguments: [
        ("https://example.com/a?b=c#d", "https://example.com/a?b=c#d"),
        ("www.example.com", "https://www.example.com"),
        ("mailto:someone@example.com", "mailto:someone@example.com"),
        ("steam://url/CommunityFilePage/123456", "steam://url/CommunityFilePage/123456"),
        ("steam://url/WorkshopEula/431960/", "steam://url/WorkshopEula/431960/"),
    ])
    func acceptedLink(link: String, expected: String) {
        #expect(Schema.validatedLink(link)?.absoluteString == expected)
    }

    @Test("Text labels keep their line breaks")
    func textKeepsLineBreaks() throws {
        let schema = try parse(#"{ "t": { "type": "text", "text": "first\nsecond<br>third" } }"#)
        #expect(schema.properties.first?.displayText == "first\nsecond\nthird")
    }

    @Test("Bold, italic, strikethrough, links and line breaks")
    func markdownSubset() throws {
        let rendered = WPEPropertyMarkdown.attributedString("**bold** *it* ~~gone~~ [site](https://example.com)\nnext")
        #expect(String(rendered.characters) == "bold it gone site\nnext")
        #expect(intent(of: "bold", in: rendered) == .stronglyEmphasized)
        #expect(intent(of: "it", in: rendered) == .emphasized)
        #expect(intent(of: "gone", in: rendered) == .strikethrough)
        let site = try #require(rendered.range(of: "site"))
        #expect(rendered[site].link == URL(string: "https://example.com"))
        #expect(rendered.runs.allSatisfy { $0.link == nil || $0.link == URL(string: "https://example.com") })
    }

    @Test("Escapes are literal and a refused link stays text")
    func markdownEscapesAndRefusedLinks() {
        let escaped = WPEPropertyMarkdown.attributedString(#"\*not\* \~\~kept\~\~ \[a\]\(b\) \\"#)
        #expect(String(escaped.characters) == #"*not* ~~kept~~ [a](b) \"#)
        #expect(escaped.runs.allSatisfy { $0.inlinePresentationIntent == nil && $0.link == nil })

        let refused = WPEPropertyMarkdown.attributedString("[x](javascript:alert(1))")
        #expect(String(refused.characters) == "[x](javascript:alert(1))")
        #expect(refused.runs.allSatisfy { $0.link == nil })
    }

    @Test("Formatting nests around a link the way the 2.9 browser renders it")
    func markdownNestsAroundLink() throws {
        let rendered = WPEPropertyMarkdown.attributedString("**see [here](mailto:a@b.com)**")
        #expect(String(rendered.characters) == "see here")
        let here = try #require(rendered.range(of: "here"))
        #expect(rendered[here].link == URL(string: "mailto:a@b.com"))
        #expect(rendered[here].inlinePresentationIntent == .stronglyEmphasized)
    }

    #if !LITE_BUILD
    @Test("groupend closes the block, a new group closes the previous one, open picks the initial state")
    func groupBoundaries() throws {
        let schema = try parse("""
        {
          "a": { "type": "bool", "text": "A", "value": true, "order": 1 },
          "g1": { "type": "group", "text": "First", "open": true, "order": 2 },
          "b": { "type": "bool", "text": "B", "value": true, "order": 3 },
          "g2": { "type": "group", "text": "Second", "order": 4 },
          "c": { "type": "bool", "text": "C", "value": true, "order": 5 },
          "end": { "type": "groupend", "order": 6 },
          "d": { "type": "bool", "text": "D", "value": true, "order": 7 },
          "heading": { "type": "title", "text": "Heading", "order": 8 },
          "rule": { "type": "divider", "style": "dots", "order": 9 }
        }
        """)
        let presentation = WPEProjectSettingsPresentation(schema: schema, overrides: [:])

        #expect(presentation.sections.map { $0.properties.map(\.key) } == [["a"], ["b"], ["c"], ["d", "heading", "rule"]])
        #expect(presentation.sections.map(\.opensByDefault) == [true, true, false, true])
        #expect(Set(presentation.sections.map(\.id)).count == 4)
        #expect(presentation.visibleKeys == ["a", "b", "c", "d"])
    }

    @MainActor
    @Test("A group declared open starts expanded; the rest start collapsed")
    func editorOpensDeclaredGroups() throws {
        let schema = try parse("""
        {
          "g1": { "type": "group", "text": "First", "open": true, "order": 1 },
          "b": { "type": "bool", "text": "B", "value": true, "order": 2 },
          "g2": { "type": "group", "text": "Second", "open": false, "order": 3 },
          "c": { "type": "bool", "text": "C", "value": true, "order": 4 }
        }
        """)
        let editor = WPESceneCustomSettingsCard.Editor()
        editor.load(
            identity: .init(screenID: 1, workshopID: "probe", cacheRelativePath: "probe", entryFile: "scene.json"),
            schema: schema,
            descriptor: SceneDescriptor(workshopID: "probe", cacheRelativePath: "probe", entryFile: "scene.json", capabilityTier: .imageOnly),
            excludedKeys: []
        )

        #expect(editor.expandedSections == ["g1"])
        #expect(editor.rows.map(\.id) == ["section:g1", "property:b", "section:g2"])
    }
    #endif

    @Test("A layout image is read from the project folder")
    func layoutImageIsLoadedWithTheSchema() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPEProjectLayoutPropertyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        try bytes.write(to: folder.appendingPathComponent("assets/logo.png"))
        try Data(#"{"general":{"properties":{"img":{"type":"image","image":"assets/logo.png"},"gone":{"type":"image","image":"assets/missing.png"}}}}"#.utf8)
            .write(to: folder.appendingPathComponent("project.json"))

        let schema = try WallpaperEngineProjectPropertySchemaCache().schema(from: folder)
        let byKey = Dictionary(uniqueKeysWithValues: schema.properties.map { ($0.key, $0) })
        #expect(byKey["img"]?.image?.data == bytes)
        #expect(byKey["gone"]?.image != nil)
        #expect(byKey["gone"]?.image?.data == nil)
    }

    @Test("A layout image that links outside the project or is too large is not read")
    func layoutImageStaysInsideTheProjectAndUnderTheCap() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPEProjectLayoutPropertyTests-\(UUID().uuidString)", isDirectory: true)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPEProjectLayoutPropertyTests-outside-\(UUID().uuidString).png")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("assets"), withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: outside)
        }
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("assets/escape.png"),
                                                   withDestinationURL: outside)
        try Data(count: 16 * 1024 * 1024 + 1).write(to: folder.appendingPathComponent("assets/huge.png"))
        try Data(#"{"general":{"properties":{"escape":{"type":"image","image":"assets/escape.png"},"huge":{"type":"image","image":"assets/huge.png"}}}}"#.utf8)
            .write(to: folder.appendingPathComponent("project.json"))

        let schema = try WallpaperEngineProjectPropertySchemaCache().schema(from: folder)
        let byKey = Dictionary(uniqueKeysWithValues: schema.properties.map { ($0.key, $0) })
        #expect(byKey["escape"]?.image != nil)
        #expect(byKey["escape"]?.image?.data == nil)
        #expect(byKey["huge"]?.image != nil)
        #expect(byKey["huge"]?.image?.data == nil)
    }

    private func parse(_ properties: String) throws -> Schema {
        try Schema.parse(
            data: Data(#"{"general":{"properties":\#(properties)}}"#.utf8),
            preferredLanguages: ["en-US"]
        )
    }

    private func intent(of word: String, in text: AttributedString) -> InlinePresentationIntent? {
        text.range(of: word).flatMap { text[$0].inlinePresentationIntent }
    }
}
