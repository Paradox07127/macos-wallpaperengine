@testable import LiveWallpaper
import Testing

@Suite("Monitor rate readout text")
struct MonitorRateTextTests {
    @Test("Rate readouts format the sample and fall back to the no-data glyph")
    func rateReadouts() {
        #expect(Format.rate(0, available: true) == "0 B/s")
        #expect(Format.rate(512, available: true) == "512 B/s")
        #expect(Format.rate(1536, available: true) == "1.5 KB/s")
        #expect(Format.rate(5_242_880, available: true) == "5.0 MB/s")
        #expect(Format.rate(.nan, available: true) == "0 B/s")
        #expect(Format.rate(5_242_880, available: false) == Design.noData)
    }
}
