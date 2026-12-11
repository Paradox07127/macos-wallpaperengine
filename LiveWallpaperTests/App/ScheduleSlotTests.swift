import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("ScheduleSlot")
struct ScheduleSlotTests {
    @Test("A slot saved with only whole hours decodes to the same minutes")
    func hourOnlySlotDecodesToMinutes() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","startHour":22,"endHour":6,"label":"Night"}"#
        let slot = try JSONDecoder().decode(ScheduleSlot.self, from: Data(json.utf8))
        #expect(slot.startMinute == 1320)
        #expect(slot.endMinute == 360)
    }

    @Test("Invalid persisted schedule times throw instead of overflowing or reaching the dial", arguments: [
        ("startHour", Int.max), ("endHour", Int.min), ("startHour", 24), ("endHour", 25),
        ("startMinute", -1), ("startMinute", 1440), ("endMinute", -1), ("endMinute", Int.max),
    ])
    func invalidStoredTimesAreRejected(key: String, value: Int) throws {
        var payload: [String: Any] = [
            "id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "startHour": 6, "endHour": 12, "label": "Range",
        ]
        payload[key] = value
        let data = try JSONSerialization.data(withJSONObject: payload)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ScheduleSlot.self, from: data)
        }
    }

    @Test("A slot across midnight includes its start minute and excludes its end minute")
    func minuteRangeAcrossMidnight() {
        let slot = ScheduleSlot(startMinute: 1350, endMinute: 375, label: "Night")
        #expect(!slot.containsMinute(1349))
        #expect(slot.containsMinute(1350))
        #expect(slot.containsMinute(0))
        #expect(slot.containsMinute(374))
        #expect(!slot.containsMinute(375))
    }
}
