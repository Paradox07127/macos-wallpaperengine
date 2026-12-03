import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Bug report system wallpaper extension processes")
struct BugReporterExtensionProcessTests {
    private let bundled = "/Applications/Loomscreen.app/Contents/Extensions/SystemWallpaperProvider.appex"
    private let elsewhere = "/Users/alice/Library/Developer/Xcode/DerivedData/LW/Build/Products/Debug/Loomscreen.app/Contents/Extensions/SystemWallpaperProvider.appex"

    @Test("Each running copy gets a line, marked by whether it is the bundled one")
    func bundledAndForeignCopiesAreMarked() {
        let lines = BugReporter.extensionProcessLines(
            running: [
                (pid: 101, path: "\(bundled)/Contents/MacOS/SystemWallpaperProvider"),
                (pid: 202, path: "\(elsewhere)/Contents/MacOS/SystemWallpaperProvider"),
                (pid: 303, path: "/System/Applications/Safari.app/Contents/MacOS/Safari"),
                (pid: 404, path: "/Applications/Loomscreen.app/Contents/Extensions/Other.appex/Contents/MacOS/Other"),
            ],
            bundledAppexPath: bundled,
            form: .english
        )
        #expect(lines.count == 2)
        #expect(lines.first?.contains("pid 101") == true)
        #expect(lines.first?.hasSuffix("bundled copy: yes") == true)
        #expect(lines.last?.contains("pid 202") == true)
        #expect(lines.last?.hasSuffix("bundled copy: no") == true)
        #expect(!lines.joined().contains("alice"), "an extension path leaked the user name")
    }
}
