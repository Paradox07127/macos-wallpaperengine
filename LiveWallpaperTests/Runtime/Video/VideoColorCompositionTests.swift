import AppKit
@preconcurrency import AVFoundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Public video color composition")
@MainActor
struct VideoColorCompositionTests {
    @Test("Rec.2020 preserves nil, SDR, PQ and HLG transfers instead of manufacturing HDR", arguments: [
        String?.none,
        AVVideoTransferFunction_ITU_R_709_2,
        AVVideoTransferFunction_SMPTE_ST_2084_PQ,
        AVVideoTransferFunction_ITU_R_2100_HLG,
    ])
    func rec2020PreservesTransfer(transfer: String?) {
        let result = VideoColorCompositionController.applying(.rec2020HDR, to: makeBase(transfer: transfer))
        #expect(result.colorPrimaries == AVVideoColorPrimaries_ITU_R_2020)
        #expect(result.colorYCbCrMatrix == AVVideoYCbCrMatrix_ITU_R_2020)
        #expect(result.colorTransferFunction == transfer)
    }

    @Test("a cancelled late base build cannot restore a superseded color preference")
    func staleBuildDoesNotPublish() async {
        let gate = CompositionGate()
        let controller = VideoColorCompositionController { _ in try await gate.wait() }
        var publications = 0
        let oldTask = controller.update(
            base: nil,
            asset: AVMutableComposition(),
            preference: .displayP3
        ) { publications += 1 }
        while gate.continuation == nil {
            await Task.yield()
        }
        controller.update(base: nil, asset: nil, preference: .auto) { publications += 1 }
        gate.continuation?.resume(returning: makeBase(transfer: nil))
        await oldTask?.value
        #expect(controller.composition == nil)
        #expect(publications == 0)
    }

    @Test("player color changes preserve effects ownership and auto restores the original composition")
    func playerPreservesCompositionOwner() {
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/color-policy-test.mov"),
            frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            loadImmediately: false
        )
        defer { player.cleanup() }
        let base = makeBase(transfer: nil)
        player.setVideoComposition(base, owner: .effects)
        player.setVideoColorSpace(.displayP3)
        #expect(player.videoCompositionOwner == .effects)
        #expect(player.currentVideoComposition === base)
        #expect(player.effectiveVideoComposition?.colorPrimaries == AVVideoColorPrimaries_P3_D65)
        player.setVideoColorSpace(.auto)
        #expect(player.videoCompositionOwner == .effects)
        #expect(player.effectiveVideoComposition === base)
    }

    private func makeBase(transfer: String?) -> AVVideoComposition {
        let base = AVMutableVideoComposition()
        base.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        base.colorTransferFunction = transfer
        base.frameDuration = CMTime(value: 1, timescale: 24)
        base.renderSize = CGSize(width: 320, height: 180)
        base.renderScale = 0.5
        base.sourceTrackIDForFrameTiming = 7
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
        base.instructions = [instruction]
        return base
    }
}

@MainActor
private final class CompositionGate {
    var continuation: CheckedContinuation<AVVideoComposition, Error>?

    func wait() async throws -> AVVideoComposition {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }
}
