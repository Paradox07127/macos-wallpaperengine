import Testing
import Foundation
import LiveWallpaperCore
@testable import LiveWallpaper

@Suite("HTMLSource diagnostic signature")
struct HTMLSourceDiagnosticSignatureTests {
    @Test("Folder source signature includes index file name")
    func folderSignatureIncludesIndex() {
        let bookmark = Data([0x01, 0x02])
        let withIndex = HTMLSource.folder(bookmarkData: bookmark, indexFileName: "index.html")
        let withOther = HTMLSource.folder(bookmarkData: bookmark, indexFileName: "main.html")
        #expect(withIndex.diagnosticSignature != withOther.diagnosticSignature)
    }
}
