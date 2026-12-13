import Foundation

@MainActor
enum OverlayLibrarySample {
    static let board = MonitorBoardPreviewFixture.sample()

    #if !MAS_BUILD
    static let music: MonitorSnapshot = {
        var snapshot = board.snapshot
        var track = MonitorNowPlayingState(phase: .playing, title: AddOverlayTileFace.name(.music))
        track.duration = 245
        track.position = 61.5
        track.positionSampledAt = board.capturedAt.timeIntervalSince1970
        snapshot.nowPlaying = track
        return snapshot
    }()
    #endif
}
