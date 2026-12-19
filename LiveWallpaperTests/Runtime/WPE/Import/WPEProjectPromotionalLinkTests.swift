import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Wallpaper Engine promotional property detection")
struct WPEProjectPromotionalLinkTests {
    @Test("Donation and community invitations are treated as promotional", arguments: [
        #"{ "type": "text", "text": "<a href=\"https://ko-fi.com/author\">Buy me a coffee</a>" }"#,
        #"{ "type": "text", "text": "Support me on Patreon: https://patreon.com/author" }"#,
        #"{ "type": "text", "text": "Join the community at discord.gg/abc123" }"#,
        #"{ "type": "text", "text": "爱发电支持作者" }"#,
        #"{ "type": "bool", "text": "Donate", "value": false }"#,
    ])
    func promotionIsDetected(property: String) throws {
        #expect(try parse(key: "note", property: property).isPromotionalLink)
    }

    @Test("A link-named key is treated as promotional whatever its text")
    func linkKeyIsDetected() throws {
        #expect(try parse(key: "ahref_author", property: #"{ "type": "text", "text": "Author" }"#).isPromotionalLink)
    }

    @Test("A description that merely contains a link is kept", arguments: [
        #"{ "type": "text", "text": "Setup guide: https://github.com/author/wallpaper/wiki" }"#,
        #"{ "type": "text", "text": "See the [manual](https://example.com/manual) for the shortcuts" }"#,
        #"{ "type": "text", "text": "Fonts from <a href=\"https://fonts.google.com\">Google Fonts</a>" }"#,
        #"{ "type": "textinput", "text": "City (see www.example.com for the list)", "value": "" }"#,
    ])
    func linkedDescriptionIsKept(property: String) throws {
        #expect(try !parse(key: "note", property: property).isPromotionalLink)
    }

    private func parse(key: String, property: String) throws -> WallpaperEngineProjectPropertySchema.Property {
        let schema = try WallpaperEngineProjectPropertySchema.parse(
            data: Data(#"{"general":{"properties":{"\#(key)":\#(property)}}}"#.utf8),
            preferredLanguages: ["en-US"]
        )
        return try #require(schema.properties.first)
    }
}
