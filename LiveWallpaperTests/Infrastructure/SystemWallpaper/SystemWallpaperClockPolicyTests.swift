import AppKit
import Foundation
@testable import LiveWallpaper
import Testing
import WebKit

@Suite("System wallpaper clock widget names")
struct SystemWallpaperClockPolicyTests {
    @Test("Widget names match in Swift", arguments: [
        "Clock", "show_clock", "HideDateTime", "dateText", "weekdayWidget", "时钟", "日付", "Fecha", "hour hand", "digitalClock",
    ])
    func widgetNames(name: String) {
        #expect(SystemWallpaperClockPolicy.isWidgetName(name))
    }

    @Test("Ordinary uses of time do not match in Swift", arguments: [
        "timeline", "animation", "weather", "musicPlayer", "clockwork", "dayNightCycle", "",
    ])
    func nonWidgetNames(name: String) {
        #expect(!SystemWallpaperClockPolicy.isWidgetName(name))
    }

    @Test("The web export script carries the same name pattern and translated words")
    func webScriptWordList() {
        let script = SystemWallpaperClockPolicy.webScript
        #expect(script.contains(#"""
            const name = /^(?:show|hide|enable|display)?(?:clock|calendar|datetime|dateandtime|date|time|day|weekday)(?:top|bottom|left|right|text|widget|container|group|display|enabled|visible)?$/i;
            const translated = ['时钟', '時鐘', '时间', '時間', '日期', '日历', '日曆', '時計', 'カレンダー', '日付', 'reloj', 'calendario', 'fecha'];
        """#))
    }

    @MainActor
    @Test("The web export script hides the names Swift hides and spares a named timer inside a player", .timeLimit(.minutes(1)))
    func webScriptMatchesSwiftNames() async throws {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        webView.loadHTMLString("""
        <body><div id="Reloj">a</div><div class="digitalClock">b</div><div class="player"><span class="time">c</span></div><div id="weather">d</div></body>
        """, baseURL: nil)
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while ContinuousClock.now < deadline {
            let loaded = try? await webView.evaluateJavaScript("document.readyState === 'complete' && !!document.getElementById('weather')") as? Bool
            if loaded == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        _ = try await webView.evaluateJavaScript(SystemWallpaperClockPolicy.webScript)
        let hidden = try await webView.evaluateJavaScript(
            "[...document.querySelectorAll('[data-loomscreen-clock-hidden]')].map(e => e.id || e.className).join(',')"
        ) as? String

        #expect(hidden == "Reloj,digitalClock")
    }
}
