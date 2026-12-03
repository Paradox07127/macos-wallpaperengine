import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Playlist entry titles")
struct PlaylistEntryTitleTests {
    @Test("A saved scene variant keeps its own title instead of the first card with its Workshop ID")
    func sceneVariantKeepsItsOwnTitle() {
        func scene(preset: String?) -> WallpaperContent {
            .scene(SceneDescriptor(
                workshopID: "42", cacheRelativePath: "wpe-cache/42", entryFile: "scene.json",
                capabilityTier: .imageOnly, presetID: preset
            ))
        }
        let base = WallpaperBookmark(label: "Lantern Festival", content: scene(preset: nil))
        let variant = WallpaperBookmark(label: "Lantern Festival (Blue)", content: scene(preset: "blue"))
        var inputs = SavedLibraryModel.Inputs()
        inputs.bookmarks = { [base, variant] }
        let library = SavedLibraryModel(inputs: inputs)
        let entry = WallpaperQueueEntry(title: "Lantern Festival (Blue)", content: variant.content)

        let title = WallpaperAutomationSheet.rowTitle(for: entry, in: library)
        #expect(title == "Lantern Festival (Blue)".translatedWallpaperName)
    }
}
