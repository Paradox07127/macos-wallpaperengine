#if !LITE_BUILD
import CoreFoundation
import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE
import Metal

/// Resolves product preferences once, when a scene is loaded or reloaded.
enum WPEParityProductSettings {
    /// A Mac resource policy, not Wallpaper Engine's Windows default.
    static let defaultMSAASampleCount = 1
    static let mipMappedFrameBufferDefaultsKey = "loomscreen.wallpapers.parityMipMappedFrameBufferQuality.v1"
    /// Native046f20 normalises missing/non-bool general.reflection to true;1154c0/115a90 publish bit7.
    /// The Mac preference retains that default and refreshes only snapshots requested by active shader slots.
    static let defaultMipMappedFrameBufferEnabled = true

    /// `displayHDR`: the surface's drawable is the EDR format. `maximumPotentialEDR`: the target screen's potential
    /// EDR value, not its brightness-dependent current headroom.
    static func make(descriptor: SceneDescriptor, device: MTLDevice,
                     defaults: UserDefaults = .appScoped(), bloomEnabled: Bool = true,
                     displayHDR: Bool = false, maximumPotentialEDR: CGFloat = 1) throws -> WPEParityProgramSettings {
        let correction = try WPEParityColorCorrection(presetSnapshot: descriptor.presetSnapshot)
        let savers = WPEParityResourceSaverFlags.resolve(defaults: defaults)
        return WPEParityProgramSettings(bloom: bloomEnabled, hdrPostProcessing: true,
                                        msaaSampleCount: defaultMSAASampleCount,
                                        mipMappedFrameBufferEnabled: requestedMipMappedFrameBuffer(defaults: defaults),
                                        colorCorrection: correction, displayHDR: displayHDR,
                                        maximumPotentialEDR: Float(maximumPotentialEDR),
                                        offscreenScaleTier: savers.offscreenScaleTier,
                                        renderTargetAliasing: savers.renderTargetAliasing)
    }

    private static func requestedMipMappedFrameBuffer(defaults: UserDefaults) -> Bool {
        guard let number = defaults.object(forKey: mipMappedFrameBufferDefaultsKey) as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return defaultMipMappedFrameBufferEnabled }
        return number.boolValue
    }
}
#endif
