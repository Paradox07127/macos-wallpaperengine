import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Wallpaper URL commands parse once at the URL entry")
struct WallpaperURLCommandTests {
    private static func parse(_ string: String) -> WallpaperURLCommand? {
        WallpaperURLCommand(url: URL(string: string)!)
    }

    @Test("Each supported host parses and targets every display", arguments: [
        ("loomscreen://pause", WallpaperURLCommand.Action.pause),
        ("loomscreen://resume", .resume),
        ("loomscreen://next", .next),
        ("loomscreen://set?id=abc-123", .set(id: "abc-123")),
        ("any-scheme://PAUSE", .pause),
    ])
    func supportedHosts(url: String, action: WallpaperURLCommand.Action) {
        #expect(Self.parse(url) == WallpaperURLCommand(action: action, display: nil))
    }

    @Test("set without a non-empty id is rejected")
    func setRequiresID() {
        #expect(Self.parse("loomscreen://set") == nil)
        #expect(Self.parse("loomscreen://set?id=") == nil)
        #expect(Self.parse("loomscreen://set?display=1") == nil)
    }

    @Test("Unknown hosts are rejected")
    func unknownHost() {
        #expect(Self.parse("loomscreen://toggle") == nil)
        #expect(Self.parse("loomscreen:pause") == nil)
    }

    @Test("URLs over 1024 characters are rejected")
    func lengthLimit() {
        let prefix = "loomscreen://set?id="
        let fits = prefix + String(repeating: "a", count: 1024 - prefix.count)
        #expect(Self.parse(fits) == WallpaperURLCommand(action: .set(id: String(fits.dropFirst(prefix.count))), display: nil))
        #expect(Self.parse(fits + "a") == nil)
    }

    @Test("display selects by one-based number or by name")
    func displaySelector() {
        #expect(Self.parse("loomscreen://pause?display=2") == WallpaperURLCommand(action: .pause, display: .number(2)))
        #expect(Self.parse("loomscreen://next?display=Studio%20Display")
            == WallpaperURLCommand(action: .next, display: .name("Studio Display")))
        #expect(Self.parse("loomscreen://set?id=x&display=0") == WallpaperURLCommand(action: .set(id: "x"), display: .name("0")))
    }

    @Test("Unknown parameters are ignored")
    func unknownParameters() {
        #expect(Self.parse("loomscreen://resume?foo=bar&display=1") == WallpaperURLCommand(action: .resume, display: .number(1)))
    }
}
