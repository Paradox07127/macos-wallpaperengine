import Foundation
@testable import LiveWallpaperCore
import Testing

@Suite("Scene span configuration persistence")
struct SceneSpanConfigurationTests {
    private var descriptor: SceneDescriptor {
        .init(workshopID: "span-test", cacheRelativePath: "wpe-cache/span-test", entryFile: "scene.json", capabilityTier: .imageOnly)
    }

    @Test("Span membership round-trips while an older config remains independent")
    func roundTripAndLegacyDefault() throws {
        var configuration = ScreenConfiguration(screenID: 1, wallpaper: .scene(descriptor))
        let id = UUID()
        configuration.sceneSpanGroupID = id
        let encoded = try JSONEncoder().encode(configuration)
        #expect(try JSONDecoder().decode(ScreenConfiguration.self, from: encoded).sceneSpanGroupID == id)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "sceneSpanGroupID")
        #expect(try JSONDecoder().decode(ScreenConfiguration.self, from: JSONSerialization.data(withJSONObject: object)).sceneSpanGroupID == nil)
    }

    @Test("A playlist entry that is not a scene leaves the span group")
    func automationEntryLeavesGroup() {
        var configuration = ScreenConfiguration(screenID: 1, wallpaper: .scene(descriptor))
        configuration.sceneSpanGroupID = UUID()
        let video = configuration.applyingAutomationEntry(.init(title: "", content: .video(bookmarkData: Data([2]), packageEntryName: nil)))
        #expect(video.sceneSpanGroupID == nil)
        let page = configuration.applyingAutomationEntry(.init(title: "", content: .html(source: .inline("page"), config: .default)))
        #expect(page.sceneSpanGroupID == nil)
    }
}
