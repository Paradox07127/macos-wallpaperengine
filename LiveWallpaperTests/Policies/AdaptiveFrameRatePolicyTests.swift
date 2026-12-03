import Testing
@testable import LiveWallpaper

@Suite("Adaptive frame-rate policy")
struct AdaptiveFrameRatePolicyTests {
    private func occlusion(_ fraction: Double, throttled: Bool = false) -> Bool {
        AdaptiveFrameRatePolicy.shouldThrottleForOcclusion(
            occlusionFraction: fraction,
            currentlyThrottled: throttled
        )
    }

    private func combined(
        enabled: Bool = true,
        occlusionThrottled: Bool = false,
        onBattery: Bool = false,
        pausesOnBattery: Bool = false
    ) -> Bool {
        AdaptiveFrameRatePolicy.shouldThrottle(
            enabled: enabled,
            occlusionThrottled: occlusionThrottled,
            onBattery: onBattery,
            pausesOnBattery: pausesOnBattery
        )
    }

    @Test("Hysteresis keeps throttling between exit and enter")
    func hysteresisHoldsInBand() {
        #expect(occlusion(0.45, throttled: true) == true)
        #expect(occlusion(0.39, throttled: true) == false)
        #expect(occlusion(0.45, throttled: false) == false)
    }

    @Test("Battery throttle never seeds the occlusion hysteresis latch")
    func batteryDoesNotSeedOcclusionLatch() {
        #expect(combined(occlusionThrottled: occlusion(0.45), onBattery: true) == true)
        #expect(occlusion(0.45, throttled: false) == false)
        #expect(combined(occlusionThrottled: occlusion(0.45), onBattery: false) == false)
    }
}
