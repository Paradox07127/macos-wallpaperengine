import Foundation
import Testing

@Suite("Shared scheme environment contracts")
struct SchemeEnvironmentContractTests {
    @Test("Profile and Archive use Release without launch diagnostics", arguments: [
        "LiveWallpaper.xcodeproj/xcshareddata/xcschemes/LiveWallpaper.xcscheme",
        "LiveWallpaper.xcodeproj/xcshareddata/xcschemes/LiveWallpaperLite.xcscheme",
        "LiveWallpaper.xcodeproj/xcshareddata/xcschemes/LiveWallpaper-Diagnostics.xcscheme",
    ])
    func shippingActionsDoNotInheritLaunchEnvironment(relativePath: String) throws {
        let document = try XMLDocument(
            contentsOf: RepositoryRoot.url(relativePath),
            options: []
        )
        let root = try #require(document.rootElement())
        let profile = try #require(root.elements(forName: "ProfileAction").first)

        #expect(profile.attribute(forName: "buildConfiguration")?.stringValue == "Release")
        #expect(profile.attribute(forName: "shouldUseLaunchSchemeArgsEnv")?.stringValue == "NO")
        #expect(profile.elements(forName: "EnvironmentVariables").isEmpty)
        #expect(profile.elements(forName: "CommandLineArguments").isEmpty)
        let archive = try #require(root.elements(forName: "ArchiveAction").first)
        #expect(archive.attribute(forName: "buildConfiguration")?.stringValue == "Release")
        let nonLaunchVariables = [profile, archive]
            .flatMap { $0.elements(forName: "EnvironmentVariables") }
            .flatMap { $0.elements(forName: "EnvironmentVariable") }
        #expect(nonLaunchVariables.allSatisfy {
            $0.attribute(forName: "key")?.stringValue != "MTL_HUD_ENABLED"
        })
    }

}
