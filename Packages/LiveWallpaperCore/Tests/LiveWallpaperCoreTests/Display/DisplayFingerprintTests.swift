import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("Display fingerprint identity")
struct DisplayFingerprintTests {
    @Test("Two identical serial-0 panels get different keys")
    func identicalPanelsDoNotCollide() {
        func key(uuid: String) -> String {
            DisplayFingerprint.make(
                vendor: 13929, model: 15830, serial: 0,
                uuid: uuid, localizedName: "MPG321CX OLED"
            )
        }
        #expect(key(uuid: "AAAA") != key(uuid: "BBBB"))
    }

    @Test("Without a UUID a serial-0 panel keeps the EDID key rather than losing identity")
    func zeroSerialWithoutUUIDStaysOnEDID() {
        let key = DisplayFingerprint.make(
            vendor: 13929, model: 15830, serial: 0,
            uuid: nil, localizedName: "MPG321CX OLED"
        )
        #expect(key == "13929:15830:0")
        #expect(DisplayFingerprint.legacyKey(vendor: 13929, model: 15830, serial: 0, current: key) == nil)
    }
}
