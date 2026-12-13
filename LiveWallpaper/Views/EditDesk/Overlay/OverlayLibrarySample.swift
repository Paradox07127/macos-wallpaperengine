import Foundation

@MainActor
enum OverlayLibrarySample {
    static let board = MonitorBoardPreviewFixture.sample()

    static let weather = WeatherReactiveService.WeatherReading(
        locationLabel: nil, condition: .clear, intensity: .moderate, isDaylight: true, wind: nil,
        particleEffect: .none, effectAdjustments: .neutral, fetchedAt: board.capturedAt
    )

    #if !MAS_BUILD
    /// Computed: its track title follows an in-app language change.
    static var music: MonitorSnapshot {
        var snapshot = board.snapshot
        var track = MonitorNowPlayingState(phase: .playing, title: AddOverlayTileFace.name(.music))
        track.duration = 245
        track.position = 61.5
        track.positionSampledAt = board.capturedAt.timeIntervalSince1970
        snapshot.nowPlaying = track
        return snapshot
    }
    #endif
}
