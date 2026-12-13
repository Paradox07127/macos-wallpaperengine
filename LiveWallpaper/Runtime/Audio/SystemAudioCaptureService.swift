#if !LITE_BUILD
import CoreAudio
import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE

/// App-wide Core Audio process-tap → spectrum processor → shared broker (WPE-style loopback).
/// Main-thread lifecycle; IOProc is allocation-free steady-state on a dedicated queue.
/// `@unchecked Sendable`: stored state is touched only on the main actor (callers go through the @MainActor
/// `SystemAudioCaptureServing`, the format listener runs on `.main`); the IOProc reaches only `IOContext`.
final class SystemAudioCaptureService: @unchecked Sendable {
    enum CaptureError: Error, CustomStringConvertible {
        case tapCreationFailed(OSStatus)
        case tapUIDUnavailable(OSStatus)
        case tapFormatUnavailable(OSStatus)
        case unsupportedTapFormat(AudioStreamBasicDescription)
        case aggregateCreationFailed(OSStatus)
        case ioProcCreationFailed(OSStatus)
        case startFailed(OSStatus)

        var description: String {
            switch self {
            case .tapCreationFailed(let s): return "AudioHardwareCreateProcessTap failed (OSStatus \(s))"
            case .tapUIDUnavailable(let s): return "kAudioTapPropertyUID read failed (OSStatus \(s))"
            case .tapFormatUnavailable(let s): return "kAudioTapPropertyFormat read failed (OSStatus \(s))"
            case .unsupportedTapFormat(let f):
                return "tap format is not 32-bit float PCM "
                    + "(formatID \(f.mFormatID), flags \(f.mFormatFlags), bits \(f.mBitsPerChannel))"
            case .aggregateCreationFailed(let s): return "AudioHardwareCreateAggregateDevice failed (OSStatus \(s))"
            case .ioProcCreationFailed(let s): return "AudioDeviceCreateIOProcIDWithBlock failed (OSStatus \(s))"
            case .startFailed(let s): return "AudioDeviceStart failed (OSStatus \(s))"
            }
        }
    }

    /// Captured by IOProc (not `self`) so HAL cannot pin the service during teardown.
    /// The scratch buffers are touched only by the IOProc on the serial `ioQueue`; `processor` is a `let`.
    private final class IOContext: @unchecked Sendable {
        let processor: AudioSpectrumProcessor
        var scratchLeft: [Float] = []
        var scratchRight: [Float] = []

        init(processor: AudioSpectrumProcessor) {
            self.processor = processor
        }
    }

    let broker: AudioSpectrumBroker

    init(broker: AudioSpectrumBroker = AudioSpectrumBroker()) {
        self.broker = broker
    }

    private(set) var isRunning = false

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var context: IOContext?
    private var formatListener: AudioObjectPropertyListenerBlock?
    private var invalidationHandler: (@MainActor @Sendable () -> Void)?

    private static let tapFormatAddress = AudioObjectPropertyAddress(
        mSelector: kAudioTapPropertyFormat,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    func setInvalidationHandler(_ handler: @escaping @MainActor @Sendable () -> Void) {
        invalidationHandler = handler
    }

    private let ioQueue = DispatchQueue(label: "com.livewallpaper.audio.capture.ioproc", qos: .userInitiated)

    // MARK: - Lifecycle

    func start() throws {
        guard !isRunning else { return }

        // Global stereo private tap of every process (`isExclusive` + empty processes).
        let description = CATapDescription()
        description.name = "\(BundleIdentity.productDisplayName) System Audio"
        description.processes = []
        description.isExclusive = true
        description.isMixdown = true
        description.isMono = false
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
            throw CaptureError.tapCreationFailed(tapStatus)
        }
        tapID = newTapID

        let tapUID: CFString
        do {
            tapUID = try readTapUID(tapID)
        } catch {
            teardown()
            throw error
        }

        var asbd = AudioStreamBasicDescription()
        let formatStatus = readTapFormat(tapID, into: &asbd)
        guard formatStatus == noErr, asbd.mSampleRate > 0 else {
            teardown()
            throw CaptureError.tapFormatUnavailable(formatStatus)
        }

        // IOProc expects Float PCM — refuse other formats.
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mBitsPerChannel == 32 else {
            Logger.error(
                "[AudioCapture] unsupported tap format "
                    + "formatID=\(asbd.mFormatID) flags=\(asbd.mFormatFlags) "
                    + "bits=\(asbd.mBitsPerChannel) — expected 32-bit float PCM",
                category: .audioCapture
            )
            teardown()
            throw CaptureError.unsupportedTapFormat(asbd)
        }

        let aggregateUID = UUID().uuidString
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "\(BundleIdentity.productDisplayName) Audio Capture",
            kAudioAggregateDeviceUIDKey as String: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: tapUID,
                    kAudioSubTapDriftCompensationKey as String: true
                ]
            ]
        ]

        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary,
            &newAggregateID
        )
        guard aggregateStatus == noErr, newAggregateID != AudioObjectID(kAudioObjectUnknown) else {
            teardown()
            throw CaptureError.aggregateCreationFailed(aggregateStatus)
        }
        aggregateID = newAggregateID

        let processor = AudioSpectrumProcessor(captureSampleRate: asbd.mSampleRate)
        let ioContext = IOContext(processor: processor)
        context = ioContext
        broker.attachAnalyzer(processor)

        let channelCount = Int(asbd.mChannelsPerFrame)
        let isInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0

        var newIOProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(
            &newIOProcID,
            aggregateID,
            ioQueue
        ) { _, inInputData, _, _, _ in
            Self.handleIO(
                input: inInputData,
                channelCount: channelCount,
                isInterleaved: isInterleaved,
                context: ioContext
            )
        }
        guard ioStatus == noErr, let resolvedIOProcID = newIOProcID else {
            teardown()
            throw CaptureError.ioProcCreationFailed(ioStatus)
        }
        ioProcID = resolvedIOProcID

        let startStatus = AudioDeviceStart(aggregateID, resolvedIOProcID)
        guard startStatus == noErr else {
            teardown()
            throw CaptureError.startFailed(startStatus)
        }

        isRunning = true
        startFormatListener(expected: asbd)
        Logger.notice(
            "[AudioCapture] started — tap=\(tapID) aggregate=\(aggregateID) "
                + "rate=\(Int(asbd.mSampleRate)) ch=\(channelCount) "
                + "interleaved=\(isInterleaved)",
            category: .audioCapture
        )
    }

    func stop() {
        guard isRunning || tapID != AudioObjectID(kAudioObjectUnknown) else { return }
        teardown()
        broker.resetToSilence()
        Logger.notice("[AudioCapture] stopped", category: .audioCapture)
    }

    deinit {
        teardown()
    }

    // MARK: - Teardown

    /// HAL dispatches non-IO property listeners asynchronously onto the queue passed here (`.main`).
    private func startFormatListener(expected: AudioStreamBasicDescription) {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                var current = AudioStreamBasicDescription()
                let status = self.readTapFormat(self.tapID, into: &current)
                guard status != noErr || !Self.sameFormat(current, expected) else { return }
                // Stopping removes this listener; do it after the HAL callback has returned.
                Task { @MainActor [weak self] in self?.invalidationHandler?() }
            }
        }
        var address = Self.tapFormatAddress
        let status = AudioObjectAddPropertyListenerBlock(tapID, &address, .main, listener)
        if status == noErr {
            formatListener = listener
        } else {
            Logger.warning("[AudioCapture] tap format listener unavailable (OSStatus \(status))", category: .audioCapture)
        }
    }

    private static func sameFormat(_ lhs: AudioStreamBasicDescription, _ rhs: AudioStreamBasicDescription) -> Bool {
        withUnsafeBytes(of: lhs) { left in withUnsafeBytes(of: rhs) { left.elementsEqual($0) } }
    }

    private func teardown() {
        if let formatListener {
            var address = Self.tapFormatAddress
            AudioObjectRemovePropertyListenerBlock(tapID, &address, .main, formatListener)
            self.formatListener = nil
        }
        if let ioProcID, aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil

        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        // A retired service's deinit runs after its replacement attached; detaching again would unhook the new analyzer.
        if context != nil {
            broker.attachAnalyzer(nil)
        }
        context = nil
        isRunning = false
    }

    // MARK: - IOProc (realtime-ish; runs on ioQueue)

    private static func handleIO(
        input: UnsafePointer<AudioBufferList>,
        channelCount: Int,
        isInterleaved: Bool,
        context: IOContext
    ) {
        let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard bufferList.count > 0 else { return }

        let timestampNanos = AudioConvertHostTimeToNanos(AudioGetCurrentHostTime())

        if isInterleaved || bufferList.count == 1 {
            let buffer = bufferList[0]
            guard let raw = buffer.mData else { return }
            let channels = max(Int(buffer.mNumberChannels), channelCount, 1)
            let frameCount = channels > 0 ? Int(buffer.mDataByteSize) / (MemoryLayout<Float>.stride * channels) : 0
            guard frameCount > 0 else { return }
            ensureScratch(context, frameCount: frameCount)
            let source = raw.assumingMemoryBound(to: Float.self)
            context.scratchLeft.withUnsafeMutableBufferPointer { left in
                context.scratchRight.withUnsafeMutableBufferPointer { right in
                    writeInterleavedStereo(
                        source,
                        channelCount: channels,
                        frameCount: frameCount,
                        left: left.baseAddress!,
                        right: right.baseAddress!
                    )
                }
            }
            ingest(context, timestampNanos: timestampNanos)
        } else {
            // Non-interleaved: buffer0=L, buffer1=R.
            let leftBuffer = bufferList[0]
            guard let leftRaw = leftBuffer.mData else { return }
            let rightBuffer = bufferList.count > 1 ? bufferList[1] : nil
            let frameCount = planarFrameCount(left: leftBuffer, right: rightBuffer)
            guard frameCount > 0 else { return }
            ensureScratch(context, frameCount: frameCount)
            let leftSource = UnsafePointer(leftRaw.assumingMemoryBound(to: Float.self))
            var rightSource: UnsafePointer<Float>?
            if let rightRaw = rightBuffer?.mData {
                rightSource = UnsafePointer(rightRaw.assumingMemoryBound(to: Float.self))
            }
            context.scratchLeft.withUnsafeMutableBufferPointer { left in
                context.scratchRight.withUnsafeMutableBufferPointer { right in
                    writePlanarStereo(
                        left: leftSource,
                        right: rightSource,
                        frameCount: frameCount,
                        left: left.baseAddress!,
                        right: right.baseAddress!
                    )
                }
            }
            ingest(context, timestampNanos: timestampNanos)
        }
    }

    /// Ring write + cursor bump only — no FFT, no allocation on the IO thread.
    private static func ingest(_ context: IOContext, timestampNanos: UInt64) {
        context.processor.ingest(
            left: context.scratchLeft,
            right: context.scratchRight,
            timestampNanos: timestampNanos
        )
    }

    /// Resize scratch only when hardware buffer size changes (steady-state alloc-free).
    private static func ensureScratch(_ context: IOContext, frameCount: Int) {
        if context.scratchLeft.count != frameCount {
            context.scratchLeft = [Float](repeating: 0, count: frameCount)
        }
        if context.scratchRight.count != frameCount {
            context.scratchRight = [Float](repeating: 0, count: frameCount)
        }
    }

    // MARK: - Channel extraction (pure, unit-tested)

    /// Mono duplicated; >2 takes ch 0/1.
    static func writeInterleavedStereo(
        _ source: UnsafePointer<Float>,
        channelCount: Int,
        frameCount: Int,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        if channelCount <= 1 {
            for index in 0..<frameCount {
                let sample = source[index]
                left[index] = sample
                right[index] = sample
            }
        } else {
            for index in 0..<frameCount {
                left[index] = source[index * channelCount]
                right[index] = source[index * channelCount + 1]
            }
        }
    }

    /// Frames readable from both planes; a right plane without data is absent and gets the left duplicated.
    static func planarFrameCount(left: AudioBuffer, right: AudioBuffer?) -> Int {
        let leftFrames = Int(left.mDataByteSize) / MemoryLayout<Float>.stride
        guard let right, right.mData != nil else { return leftFrames }
        return min(leftFrames, Int(right.mDataByteSize) / MemoryLayout<Float>.stride)
    }

    /// Planar → stereo L/R (missing right duplicates left).
    static func writePlanarStereo(
        left source0: UnsafePointer<Float>,
        right source1: UnsafePointer<Float>?,
        frameCount: Int,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        for index in 0..<frameCount {
            left[index] = source0[index]
        }
        if let source1 {
            for index in 0..<frameCount {
                right[index] = source1[index]
            }
        } else {
            for index in 0..<frameCount {
                right[index] = source0[index]
            }
        }
    }

    // MARK: - Core Audio property reads

    private func readTapUID(_ tap: AudioObjectID) throws -> CFString {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var uid: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &uid)
        guard status == noErr, let resolved = uid?.takeRetainedValue() else {
            throw CaptureError.tapUIDUnavailable(status)
        }
        return resolved
    }

    private func readTapFormat(_ tap: AudioObjectID, into asbd: inout AudioStreamBasicDescription) -> OSStatus {
        var address = Self.tapFormatAddress
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        return AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd)
    }
}
extension AudioSpectrumProcessor {
    convenience init(captureSampleRate: Double) {
        self.init(configuration: .init(sampleRate: Float(captureSampleRate)),
                  minimumRawSamples: WPEParityAudioProvider.sampleWindow(for: captureSampleRate).frameSamples)
    }
}
#endif
