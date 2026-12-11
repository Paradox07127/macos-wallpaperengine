import Foundation
@testable import LiveWallpaper
import Testing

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
}
