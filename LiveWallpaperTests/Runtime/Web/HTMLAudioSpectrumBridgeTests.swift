#if !LITE_BUILD
import Foundation
import JavaScriptCore
@testable import LiveWallpaper
import Testing

/// Stands in for `window.webkit.messageHandlers`, which JavaScriptCore has no notion of.
private func makeAudioSpectrumContext() throws -> JSContext {
    let context = try #require(JSContext())
    context.evaluateScript(
        """
        var window = this;
        var hostMessages = [];
        window.webkit = {
            messageHandlers: {
                lwAudioSpectrum: {
                    postMessage: function (payload) { hostMessages.push(payload); }
                }
            }
        };
        """
    )
    context.evaluateScript(
        HTMLWallpaperRuntimeScript.audioSpectrumBridge(
            messageName: HTMLWallpaperView.audioSpectrumMessageName
        )
    )
    return context
}

@Suite("HTML audio spectrum bridge")
struct HTMLAudioSpectrumBridgeTests {
    @Test("Registering a listener defines the global and tells the host")
    func registeringAListenerNotifiesTheHost() throws {
        let context = try makeAudioSpectrumContext()

        #expect(context.evaluateScript("typeof window.wallpaperRegisterAudioListener")?.toString() == "function")
        #expect(context.evaluateScript("hostMessages.length")?.toInt32() == 0)

        context.evaluateScript("window.wallpaperRegisterAudioListener(function (a) { window.seen = a; });")

        #expect(context.evaluateScript("hostMessages.length")?.toInt32() == 1)
        #expect(context.exception == nil)
    }

    @Test("Reinstalling on an already-bridged document keeps the existing listeners")
    func reinstallKeepsExistingListeners() throws {
        let context = try makeAudioSpectrumContext()
        context.evaluateScript(
            """
            window.seen = null;
            window.wallpaperRegisterAudioListener(function (a) { window.seen = a; });
            """
        )
        context.evaluateScript(
            HTMLWallpaperRuntimeScript.audioSpectrumBridge(
                messageName: HTMLWallpaperView.audioSpectrumMessageName
            )
        )
        context.evaluateScript("window.__lwPushAudioSpectrum__([0.5]);")

        #expect(context.evaluateScript("window.seen[0]")?.toDouble() == 0.5)
    }
}

@Suite("HTML audio spectrum pump lifecycle")
@MainActor
struct HTMLAudioSpectrumPumpLifecycleTests {
    @Test("Registration, suspension, drop, resume and cleanup balance one pump and capture demand", .timeLimit(.minutes(1)))
    func lifecycleKeepsSinglePumpAndBalancedDemand() async throws {
        let manager = SystemAudioCaptureManager.shared
        // The test host's default-off capture remains off: no feature enabling or tap request.
        try #require(manager.state == .idle)
        let consumers = manager.consumerCountForTesting
        let view = HTMLWallpaperView(frame: .zero, initialEphemeral: true)
        defer { view.cleanup() }
        view.applyPerformanceProfile(.suspended)
        view.noteAudioSpectrumListenerRegistered()
        #expect(view.audioSpectrumListenerActive && view.audioSpectrumPumpTask == nil && !view.audioSpectrumCaptureRetained)
        view.applyPerformanceProfile(.quality)
        let first = try #require(view.audioSpectrumPumpTask)
        #expect(view.audioSpectrumCaptureRetained && manager.consumerCountForTesting == consumers + 1)
        view.noteAudioSpectrumListenerRegistered()
        view.reconcileAudioSpectrumPump()
        #expect(manager.consumerCountForTesting == consumers + 1)
        view.applyPerformanceProfile(.suspended)
        await first.value
        #expect(view.audioSpectrumPumpTask == nil && !view.audioSpectrumCaptureRetained && manager.consumerCountForTesting == consumers)
        view.dropAudioSpectrumListeners()
        view.applyPerformanceProfile(.quality)
        #expect(!view.audioSpectrumListenerActive && view.audioSpectrumPumpTask == nil)
        view.noteAudioSpectrumListenerRegistered()
        let second = try #require(view.audioSpectrumPumpTask)
        #expect(view.audioSpectrumCaptureRetained)
        view.cleanup()
        await second.value
        view.reconcileAudioSpectrumPump()
        #expect(view.audioSpectrumPumpTask == nil && !view.audioSpectrumCaptureRetained && manager.consumerCountForTesting == consumers)
        #expect(manager.state == .idle)
    }
}

#endif
