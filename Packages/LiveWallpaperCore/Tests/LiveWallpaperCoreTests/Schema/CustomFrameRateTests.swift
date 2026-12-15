import Foundation
@testable import LiveWallpaperCore
import Testing

@Suite("Custom content frame rates")
struct CustomFrameRateTests {
    @Test("24 and 45 on 60 Hz distribute frames instead of collapsing to a divisor")
    func fractionalIntervals() {
        for (fps, expected) in [(24, Set([2, 3])), (45, Set([1, 2]))] {
            var cadence = FrameRateCadence()
            let ticks = (0 ..< 600).filter {
                cadence.shouldRender(at: Double($0) / 60, framesPerSecond: fps)
            }
            #expect(Set(zip(ticks.dropFirst(), ticks).map(-)) == expected)
        }
    }

    /// A saved 120 on a 60 Hz display reads "60"; committing that text on blur would clamp the
    /// saved target for every display the user never touched this control on.
    @Test("Enter or losing focus without editing never writes the display-clamped value back")
    func blurKeepsUnclampedSavedRate() throws {
        let shown = FrameRateTextEntry.text(for: .fps120, upperBound: 60)
        #expect(shown == "60")
        #expect(FrameRateTextEntry.commitDecision(text: shown, value: .fps120, upperBound: 60) == .unchanged)
        #expect(FrameRateTextEntry.commitDecision(text: " 60 ", value: .fps120, upperBound: 60) == .unchanged)
        #expect(FrameRateTextEntry.commitDecision(text: "Max", value: .matchDisplay, upperBound: 60) == .unchanged)
        let custom = try #require(FrameRateLimit(rawValue: 48))
        #expect(FrameRateTextEntry.commitDecision(text: "48", value: .fps120, upperBound: 60) == .commit(custom))
        #expect(FrameRateTextEntry.commitDecision(text: " max ", value: .fps30, upperBound: 60) == .commit(.matchDisplay))
        #expect(FrameRateTextEntry.commitDecision(text: "600", value: .fps120, upperBound: 60) == .invalid)
        #expect(FrameRateTextEntry.commitDecision(text: "0", value: .fps30, upperBound: 60) == .invalid)
        #expect(FrameRateTextEntry.commitDecision(text: "", value: .fps30, upperBound: 60) == .invalid)
    }

    @Test("Keyboard decrement steps down from the display-clamped rate instead of jumping to Max")
    func decrementStepsFromClampedRate() throws {
        let scale = FrameRateSliderScale(displayFramesPerSecond: 60)
        let fps59 = try #require(FrameRateLimit(rawValue: 59))
        let fps61 = try #require(FrameRateLimit(rawValue: 61))
        #expect(FrameRateControl.steppedValue(from: .fps120, increasing: false, scale: scale) == fps59)
        #expect(FrameRateControl.steppedValue(from: fps61, increasing: false, scale: scale) == fps59)
        #expect(FrameRateControl.steppedValue(from: .fps120, increasing: true, scale: scale) == .matchDisplay)
        #expect(FrameRateControl.steppedValue(from: .fps60, increasing: true, scale: scale) == .matchDisplay)
        #expect(FrameRateControl.steppedValue(from: .matchDisplay, increasing: false, scale: scale) == .fps60)
        #expect(FrameRateControl.steppedValue(from: .matchDisplay, increasing: true, scale: scale) == nil)
    }
}
