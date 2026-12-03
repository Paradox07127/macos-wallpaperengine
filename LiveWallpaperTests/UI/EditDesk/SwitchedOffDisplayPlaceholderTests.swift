import AppKit
@testable import LiveWallpaper
import Testing

@MainActor
@Suite("Switched-off display placeholder")
struct SwitchedOffDisplayPlaceholderTests {
    private static func online(_ id: CGDirectDisplayID, _ frame: CGRect) -> StageDisplay {
        StageDisplay(
            id: id, fingerprint: "online-\(id)", frame: frame, isBuiltin: false, name: "Online \(id)",
            badgeText: "", statusText: "", cover: nil, state: .ok
        )
    }

    #if !MAS_BUILD
    private static func record(_ id: CGDirectDisplayID, _ frame: CGRect) -> DisabledDisplay {
        DisabledDisplay(fingerprint: "off-\(id)", lastDisplayID: id, name: "Off \(id)", frame: frame, isBuiltin: false)
    }

    @Test("A record whose display ID an online display now uses gets no placeholder, and takes no room")
    func reusedIDIsSkipped() {
        let placeholders = HomePage.switchedOffPlaceholders(
            for: [
                Self.record(1, CGRect(x: 0, y: 0, width: 1920, height: 1080)),
                Self.record(9, CGRect(x: 0, y: 0, width: 1280, height: 1024)),
            ],
            besides: [Self.online(1, CGRect(x: 0, y: 0, width: 1512, height: 982))]
        )
        #expect(placeholders.map(\.id) == [9])
        #expect(placeholders.map(\.frame) == [CGRect(x: 1512, y: 0, width: 1280, height: 1024)])
    }
    #endif
}
