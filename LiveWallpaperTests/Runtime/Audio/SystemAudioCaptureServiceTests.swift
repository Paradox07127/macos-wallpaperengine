#if !LITE_BUILD
import CoreAudio
import Foundation
import Testing
@testable import LiveWallpaper

@Suite("System audio capture — channel extraction")
struct SystemAudioCaptureServiceTests {
    @available(macOS 14.2, *)
    private func runInterleaved(_ source: [Float], channelCount: Int, frameCount: Int) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: -1, count: frameCount)
        var right = [Float](repeating: -1, count: frameCount)
        source.withUnsafeBufferPointer { src in
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let srcBase = src.baseAddress,
                          let leftBase = l.baseAddress,
                          let rightBase = r.baseAddress else {
                        fatalError("Failed to unwrap interleaved base addresses")
                    }
                    SystemAudioCaptureService.writeInterleavedStereo(
                        srcBase,
                        channelCount: channelCount,
                        frameCount: frameCount,
                        left: leftBase,
                        right: rightBase
                    )
                }
            }
        }
        return (left, right)
    }

    @available(macOS 14.2, *)
    @Test("Interleaved stereo splits L/R by stride")
    func interleavedStereoSplits() {
        let source: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6]
        let (left, right) = runInterleaved(source, channelCount: 2, frameCount: 3)
        #expect(left == [0.1, 0.3, 0.5])
        #expect(right == [0.2, 0.4, 0.6])
    }

    @available(macOS 14.2, *)
    @Test("Interleaved multichannel takes channels 0 and 1")
    func interleavedMultichannelTakesFirstTwo() {
        let frame0: [Float] = [1, 2, 3, 4, 5, 6]
        let frame1: [Float] = [7, 8, 9, 10, 11, 12]
        let (left, right) = runInterleaved(frame0 + frame1, channelCount: 6, frameCount: 2)
        #expect(left == [1, 7])
        #expect(right == [2, 8])
    }

    @available(macOS 14.2, *)
    @Test("Interleaved mono duplicates into both channels")
    func interleavedMonoDuplicates() {
        let source: [Float] = [0.25, 0.5, 0.75]
        let (left, right) = runInterleaved(source, channelCount: 1, frameCount: 3)
        #expect(left == [0.25, 0.5, 0.75])
        #expect(right == left)
    }

    @available(macOS 14.2, *)
    @Test("Planar stereo copies both channels")
    func planarStereoCopies() {
        let leftSource: [Float] = [0.1, 0.2, 0.3]
        let rightSource: [Float] = [0.4, 0.5, 0.6]
        var left = [Float](repeating: -1, count: 3)
        var right = [Float](repeating: -1, count: 3)
        leftSource.withUnsafeBufferPointer { l0 in
            rightSource.withUnsafeBufferPointer { r0 in
                left.withUnsafeMutableBufferPointer { l in
                    right.withUnsafeMutableBufferPointer { r in
                        guard let l0Base = l0.baseAddress,
                              let r0Base = r0.baseAddress,
                              let lBase = l.baseAddress,
                              let rBase = r.baseAddress else {
                            Issue.record("Failed to unwrap planar base addresses")
                            return
                        }
                        SystemAudioCaptureService.writePlanarStereo(
                            left: l0Base,
                            right: r0Base,
                            frameCount: 3,
                            left: lBase,
                            right: rBase
                        )
                    }
                }
            }
        }
        #expect(left == [0.1, 0.2, 0.3])
        #expect(right == [0.4, 0.5, 0.6])
    }

    @available(macOS 14.2, *)
    @Test("Planar mono (missing right) duplicates left")
    func planarMonoDuplicates() {
        let leftSource: [Float] = [0.1, 0.2, 0.3]
        var left = [Float](repeating: -1, count: 3)
        var right = [Float](repeating: -1, count: 3)
        leftSource.withUnsafeBufferPointer { l0 in
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let l0Base = l0.baseAddress,
                          let lBase = l.baseAddress,
                          let rBase = r.baseAddress else {
                        Issue.record("Failed to unwrap planar base addresses")
                        return
                    }
                    SystemAudioCaptureService.writePlanarStereo(
                        left: l0Base,
                        right: nil,
                        frameCount: 3,
                        left: lBase,
                        right: rBase
                    )
                }
            }
        }
        #expect(left == [0.1, 0.2, 0.3])
        #expect(right == [0.1, 0.2, 0.3])
    }

    @available(macOS 14.2, *)
    @Test("Planar frame count stops at the shorter plane so the right plane is never over-read")
    func planarFrameCountUsesShorterPlane() {
        var leftSamples = [Float](repeating: 0, count: 8)
        var rightSamples = [Float](repeating: 0, count: 5)
        leftSamples.withUnsafeMutableBytes { leftBytes in
            rightSamples.withUnsafeMutableBytes { rightBytes in
                let left = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(leftBytes.count), mData: leftBytes.baseAddress)
                let right = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(rightBytes.count), mData: rightBytes.baseAddress)
                let withoutData = AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil)
                #expect(SystemAudioCaptureService.planarFrameCount(left: left, right: right) == 5)
                #expect(SystemAudioCaptureService.planarFrameCount(left: right, right: left) == 5)
                #expect(SystemAudioCaptureService.planarFrameCount(left: left, right: withoutData) == 8)
                #expect(SystemAudioCaptureService.planarFrameCount(left: left, right: nil) == 8)
            }
        }
    }
}
#endif
