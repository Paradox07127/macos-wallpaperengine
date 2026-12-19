#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@MainActor
@Suite("Web wallpaper property groups")
struct WPEWebPropertyGroupTests {
    private let schema: WallpaperEngineProjectPropertySchema

    init() throws {
        schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(#"""
            {"general":{"properties":{
              "show": { "type": "bool", "text": "Show extras", "value": false, "order": 1 },
              "open": { "type": "group", "text": "Open", "open": true, "order": 2 },
              "speed": { "type": "slider", "text": "Speed", "value": 1, "min": 0, "max": 2, "order": 3 },
              "folder": { "type": "directory", "text": "Folder", "order": 4 },
              "closed": { "type": "group", "text": "Closed", "order": 5 },
              "tint": { "type": "color", "text": "Tint", "value": "1 0 0", "order": 6 },
              "extras": { "type": "group", "text": "Extras", "open": true, "condition": "show.value == true", "order": 7 },
              "note": { "type": "text", "text": "Extra note", "order": 8 },
              "label": { "type": "textinput", "text": "Label", "value": "", "order": 9 },
              "end": { "type": "groupend", "order": 10 }
            }}}
            """#.utf8),
            preferredLanguages: ["en-US"]
        )
    }

    @Test("A group opens by its declared state, and its children hide with it")
    func groupsFollowOpenStateAndCondition() {
        let rows = WPEProjectCustomSettingsCard.rows(schema: schema, overrides: [:], toggledSections: [])

        #expect(rows.map(\.id) == [
            "section:__ungrouped", "property:show",
            "section:open", "property:speed", "property:folder",
            "section:closed",
        ])
    }

    @Test("Toggling a section flips it from its declared state; a satisfied condition shows the group")
    func toggledSectionsAndSatisfiedCondition() {
        let rows = WPEProjectCustomSettingsCard.rows(
            schema: schema, overrides: ["show": .bool(true)], toggledSections: ["open", "closed"]
        )

        #expect(rows.map(\.id) == [
            "section:__ungrouped", "property:show",
            "section:open",
            "section:closed", "property:tint",
            "section:extras", "property:note", "property:label",
        ])
    }
}
#endif
