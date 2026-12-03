#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Workshop mature reveal owner")
@MainActor
struct MatureRevealStateTests {
    @Test("A reveal is keyed by item, so it survives paging and leaves its neighbours blurred")
    func revealIsPerItem() {
        let state = MatureRevealState()
        state.reveal(42)
        #expect(state.isRevealed(42))
        #expect(state.isRevealed(43) == false)
        state.reveal(43)
        #expect(state.isRevealed(42))
        #expect(state.isRevealed(43))
    }
}
#endif
