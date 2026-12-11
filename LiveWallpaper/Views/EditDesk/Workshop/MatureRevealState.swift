#if !LITE_BUILD
import Foundation
import Observation

@MainActor
@Observable
final class MatureRevealState {
    private var revealed: Set<UInt64> = []

    func isRevealed(_ itemID: UInt64) -> Bool {
        revealed.contains(itemID)
    }

    func reveal(_ itemID: UInt64) {
        revealed.insert(itemID)
    }
}
#endif
