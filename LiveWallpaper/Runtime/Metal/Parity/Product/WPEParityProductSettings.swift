#if !LITE_BUILD
import CoreFoundation
import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE
import Metal

/// Resolves product preferences once, when a scene is loaded or reloaded.
enum WPEParityProductSettings {
    static let msaaSampleCountDefaultsKey = "loomscreen.wallpapers.parityMSAASampleCount.v1"
    /// A Mac resource policy, not Wallpaper Engine's Windows default.
    static let defaultMSAASampleCount = 1
    static let mipMappedFrameBufferDefaultsKey = "loomscreen.wallpapers.parityMipMappedFrameBufferQuality.v1"
    /// Native046f20 normalises missing/non-bool general.reflection to true;1154c0/115a90 publish bit7.
    /// The Mac preference retains that default and refreshes only snapshots requested by active shader slots.
    static let defaultMipMappedFrameBufferEnabled = true
    static let shadowQualityDefaultsKey = "loomscreen.wallpapers.parityShadowQuality.v1"
    static let volumetricsQualityDefaultsKey = "loomscreen.wallpapers.parityVolumetricsQuality.v1"
    static let ssaoQualityDefaultsKey = "loomscreen.wallpapers.paritySSAOQuality.v1"
    static let pcssDefaultsKey = "loomscreen.wallpapers.parityPCSS.v1"
    static let shadowQualityLevels = [0, 1, 2, 3, 4]
    static let ssaoQualityLevels = [0, 2, 3, 4]

    struct SceneQuality: Equatable {
        static let defaults = Self(shadows: Int(WPEEngineComboFlags().shadowQuality),
                                   volumetrics: Int(WPEEngineComboFlags().volumetricsQuality),
                                   ssao: Int(WPEEngineComboFlags().ssaoQuality), pcss: WPEEngineComboFlags().pcss)

        var shadows: Int
        var volumetrics: Int
        var ssao: Int
        var pcss: Bool

        var allowsPCSS: Bool { shadows >= 3 }

        var preset: QualityPreset? {
            let effective = Self(shadows: shadows, volumetrics: volumetrics, ssao: ssao, pcss: pcss && allowsPCSS)
            return QualityPreset.allCases.first { $0.quality == effective }
        }
    }

    enum QualityPreset: CaseIterable {
        case low, medium, high, ultra

        var quality: SceneQuality {
            switch self {
            case .low: SceneQuality(shadows: 1, volumetrics: 1, ssao: 0, pcss: false)
            case .medium: SceneQuality(shadows: 2, volumetrics: 2, ssao: 0, pcss: false)
            case .high: SceneQuality(shadows: 3, volumetrics: 3, ssao: 3, pcss: false)
            case .ultra: SceneQuality(shadows: 4, volumetrics: 4, ssao: 4, pcss: true)
            }
        }
    }

    /// `displayHDR`: the surface's drawable is the EDR format. `maximumPotentialEDR`: the target screen's potential
    /// EDR value, not its brightness-dependent current headroom.
    static func make(descriptor: SceneDescriptor,
                     defaults: UserDefaults = .appScoped(), bloomEnabled: Bool = true,
                     displayHDR: Bool = false, maximumPotentialEDR: CGFloat = 1) throws -> WPEParityProgramSettings {
        let correction = try WPEParityColorCorrection(presetSnapshot: descriptor.presetSnapshot)
        let device = MTLCreateSystemDefaultDevice()
        let samples = resolveMSAASampleCount(requested: requestedMSAASampleCount(defaults: defaults),
                                             supports: { device?.supportsTextureSampleCount($0) ?? false })
        let savers = WPEParityResourceSaverFlags.resolve(defaults: defaults)
        let quality = requestedSceneQuality(defaults: defaults)
        return WPEParityProgramSettings(bloom: bloomEnabled, hdrPostProcessing: true,
                                        msaaSampleCount: samples,
                                        mipMappedFrameBufferEnabled: requestedMipMappedFrameBuffer(defaults: defaults),
                                        colorCorrection: correction, displayHDR: displayHDR,
                                        maximumPotentialEDR: Float(maximumPotentialEDR),
                                        shadowQuality: Int32(quality.shadows),
                                        volumetricsQuality: Int32(quality.volumetrics),
                                        ssaoQuality: Int32(quality.ssao), pcss: quality.pcss && quality.allowsPCSS,
                                        offscreenScaleTier: savers.offscreenScaleTier,
                                        renderTargetAliasing: savers.renderTargetAliasing)
    }

    static func resolveMSAASampleCount(requested: Int, supports: (Int) -> Bool) -> Int {
        guard [1, 2, 4, 8].contains(requested) else { return defaultMSAASampleCount }
        return [8, 4, 2].first { $0 <= requested && supports($0) } ?? defaultMSAASampleCount
    }

    private static func requestedMSAASampleCount(defaults: UserDefaults) -> Int {
        storedInteger(forKey: msaaSampleCountDefaultsKey, defaults: defaults) ?? defaultMSAASampleCount
    }

    private static func requestedMipMappedFrameBuffer(defaults: UserDefaults) -> Bool {
        storedBool(forKey: mipMappedFrameBufferDefaultsKey, defaults: defaults) ?? defaultMipMappedFrameBufferEnabled
    }

    private static func requestedSceneQuality(defaults: UserDefaults) -> SceneQuality {
        func level(_ key: String, in levels: [Int], fallback: Int) -> Int {
            storedInteger(forKey: key, defaults: defaults).flatMap { levels.contains($0) ? $0 : nil } ?? fallback
        }
        let fallback = SceneQuality.defaults
        return SceneQuality(
            shadows: level(shadowQualityDefaultsKey, in: shadowQualityLevels, fallback: fallback.shadows),
            volumetrics: level(volumetricsQualityDefaultsKey, in: shadowQualityLevels, fallback: fallback.volumetrics),
            ssao: level(ssaoQualityDefaultsKey, in: ssaoQualityLevels, fallback: fallback.ssao),
            pcss: storedBool(forKey: pcssDefaultsKey, defaults: defaults) ?? fallback.pcss
        )
    }

    private static func storedInteger(forKey key: String, defaults: UserDefaults) -> Int? {
        guard let number = defaults.object(forKey: key) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number.doubleValue)
    }

    private static func storedBool(forKey key: String, defaults: UserDefaults) -> Bool? {
        guard let number = defaults.object(forKey: key) as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}
#endif
