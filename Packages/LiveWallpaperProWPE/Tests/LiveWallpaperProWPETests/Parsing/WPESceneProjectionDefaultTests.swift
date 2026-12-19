import Foundation
import LiveWallpaperProWPE
import Testing

struct WPESceneProjectionDefaultTests {
    private func general(_ json: String) throws -> WPESceneGeneral {
        try WPESceneDocumentParser.parse(data: Data(json.utf8), userValues: [:]).general
    }

    @Test func aGeneralWithoutOrthogonalProjectionIsPerspective() throws {
        #expect(try general(#"{"camera":{"eye":"0 0 1","center":"0 0 0","up":"0 1 0"},"general":{},"objects":[]}"#)
            .usesPerspectiveProjection)
    }

    @Test func nullIsPerspectiveAndAnObjectIsOrthographic() throws {
        let camera = #""camera":{"eye":"0 0 1","center":"0 0 0","up":"0 1 0"}"#
        #expect(try general(#"{\#(camera),"general":{"orthogonalprojection":null},"objects":[]}"#).usesPerspectiveProjection)
        #expect(try !general(#"{\#(camera),"general":{"orthogonalprojection":{"width":1920,"height":1080}},"objects":[]}"#)
            .usesPerspectiveProjection)
    }
}
