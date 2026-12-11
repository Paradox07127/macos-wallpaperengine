#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Wallpaper Engine import origin kind")
struct WallpaperEngineImportOriginKindTests {
    @Test("A numeric folder directly under the Wallpaper Engine workshop content root is a Workshop import")
    func workshopContentItemIsWorkshopImport() {
        let folder = URL(fileURLWithPath: "/Library/Steam/steamapps/workshop/content/431960/123", isDirectory: true)

        #expect(WallpaperEngineImportService.originKind(forSourceFolder: folder) == .workshopImport)
    }

    @Test(
        "Folders outside the Wallpaper Engine workshop content root are user-local",
        arguments: [
            "/Library/Steam/steamapps/workshop/content/431961/123",
            "/Library/Steam/steamapps/workshop/content/431960/abc",
            "/Library/Steam/steamapps/workshop/downloads/431960/123",
            "/Library/Steam/steamapps/workshop/content/431960/123/sub",
            "/steamapps/workshop/content/431960",
            "/Users/me/Wallpapers/123",
        ]
    )
    func otherFoldersAreUserLocal(path: String) {
        let folder = URL(fileURLWithPath: path, isDirectory: true)

        #expect(WallpaperEngineImportService.originKind(forSourceFolder: folder) == .userLocal)
    }
}
#endif
