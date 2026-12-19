import AppKit
import AVFoundation
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Restoring a stored video across configuration edits", .serialized)
struct StoredVideoRestoreConfigurationEditTests {
    enum Edit: String, CaseIterable {
        case mute, playbackOrder, source, wallpaperType
    }

    @Test("An edit that leaves the prepared video alone keeps the restore; a new source or type drops it",
          .timeLimit(.minutes(1)), arguments: Edit.allCases)
    func restoreSurvivesUnrelatedEdits(edit: Edit) async throws {
        let screen = try #require(NSScreen.screens.first.map(Screen.init(nsScreen:)))
        let video = try await Self.writeMP4()
        defer { try? FileManager.default.removeItem(at: video) }
        let store = WallpaperConfigurationStore(persistence: InMemoryConfigurationPersistence())
        var stored = ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([0x51])))
        stored.displayFingerprint = screen.displayFingerprint
        stored.muted = false
        store.save(stored)
        let coordinator = PlaybackCoordinator(
            configurationStore: store,
            configurationCommands: DisplayConfigurationTestSupport.commands(for: store),
            playableVideoLoader: FakePlayableVideoLoader(),
            bookmarkResolver: SecurityScopedBookmarkResolver(resolveData: { _ in (video, false) }, refreshData: { _ in Data() }),
            applyPolicy: { _ in }, applyVideoEffects: { _, _ in },
            refreshRateLookup: { _ in 60 }, screensProvider: { [screen] },
            markSessionStateChanged: {}, releaseRuntimeSession: { $0.resetRuntimeSession() },
            notifyWallpaperSessionChanged: {},
            originReconciler: PreservingOriginReconciler()
        )
        defer {
            coordinator.transition.bumpTransition(for: screen.id)
            screen.resetRuntimeSession()
        }

        coordinator.applyConfiguration(stored, to: screen)
        let preparation = try #require(coordinator.transition.runtimePreparation(for: screen.id)?.task)
        var edited = stored
        switch edit {
        case .mute:
            coordinator.updateMuted(true, for: screen)
        case .playbackOrder:
            edited.playlistAutoAdvance = false
            edited.shufflePlaylist.toggle()
            store.save(edited)
        case .source:
            edited.activeWallpaper = .video(bookmarkData: Data([0x52]))
            store.save(edited)
        case .wallpaperType:
            edited.activeWallpaper = .html(source: .inline("<p>edited</p>"), config: .default)
            store.save(edited)
        }
        await preparation.value

        switch edit {
        case .mute, .playbackOrder:
            let player = try #require(screen.videoPlayer, "the restored video was dropped after an edit that leaves its media alone")
            #expect(player.videoURL == video)
            #expect(player.isMuted == (edit == .mute))
            #expect(store.get(for: screen.id)?.muted == (edit == .mute))
            #expect(store.get(for: screen.id)?.playlistAutoAdvance == (edit != .playbackOrder))
        case .source, .wallpaperType:
            #expect(screen.runtimeSession == nil, "a restore committed media the stored configuration no longer names")
        }
    }

    @Test("A stored restore that fails after an order edit offers the edited configuration for retry", .timeLimit(.minutes(1)))
    func failedRestoreRetriesTheEditedConfiguration() async throws {
        let screen = try #require(NSScreen.screens.first.map(Screen.init(nsScreen:)))
        let broken = FileManager.default.temporaryDirectory.appendingPathComponent("stored-video-broken-\(UUID().uuidString).mp4")
        try Data("not a movie".utf8).write(to: broken)
        defer { try? FileManager.default.removeItem(at: broken) }
        let store = WallpaperConfigurationStore(persistence: InMemoryConfigurationPersistence())
        var stored = ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([0x53])))
        stored.displayFingerprint = screen.displayFingerprint
        store.save(stored)
        var proposals: [ScreenConfiguration?] = []
        let coordinator = PlaybackCoordinator(
            configurationStore: store,
            configurationCommands: DisplayConfigurationTestSupport.commands(for: store),
            playableVideoLoader: FakePlayableVideoLoader(),
            bookmarkResolver: SecurityScopedBookmarkResolver(resolveData: { _ in (broken, false) }, refreshData: { _ in Data() }),
            applyPolicy: { _ in }, applyVideoEffects: { _, _ in },
            refreshRateLookup: { _ in 60 }, screensProvider: { [screen] },
            markSessionStateChanged: {}, releaseRuntimeSession: { $0.resetRuntimeSession() },
            notifyWallpaperSessionChanged: {},
            reportPreparationFailure: { _, _, proposal in proposals.append(proposal) },
            originReconciler: PreservingOriginReconciler()
        )
        defer {
            coordinator.transition.bumpTransition(for: screen.id)
            screen.resetRuntimeSession()
        }

        coordinator.applyConfiguration(stored, to: screen)
        let preparation = try #require(coordinator.transition.runtimePreparation(for: screen.id)?.task)
        var edited = stored
        edited.playlistAutoAdvance = false
        edited.shufflePlaylist.toggle()
        store.save(edited)
        await preparation.value

        let proposal = try #require(proposals.last ?? nil, "the failed restore was not reported")
        #expect(proposal.playlistAutoAdvance == false && proposal.shufflePlaylist == edited.shufflePlaylist,
                "retrying would save the configuration from before the edit")
    }

    private static func writeMP4() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stored-video-restore-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var created: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 48, kCVPixelFormatType_32BGRA, nil, &created)
        let frame = try #require(created)
        CVPixelBufferLockBaseAddress(frame, [])
        if let base = CVPixelBufferGetBaseAddress(frame) {
            memset(base, 0x80, CVPixelBufferGetBytesPerRow(frame) * 48)
        }
        CVPixelBufferUnlockBaseAddress(frame, [])
        for index in 0 ..< 60 {
            while !input.isReadyForMoreMediaData {
                await Task.yield()
            }
            try #require(adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 30)))
        }
        input.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        try #require(writer.status == .completed)
        return url
    }
}
