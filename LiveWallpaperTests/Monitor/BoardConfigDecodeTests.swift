import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("Monitor board config decode (MonitorOverlayConfiguration boundary)")
struct BoardConfigDecodeTests {
    private func decodeBoard(_ boardJSON: String) throws -> MonitorBoardConfiguration {
        let json = "{\"enabled\":true,\"level\":\"desktop\",\"board\":\(boardJSON)}"
        return try JSONDecoder().decode(MonitorOverlayConfiguration.self, from: Data(json.utf8)).board
    }

    private func encodeString(_ overlay: MonitorOverlayConfiguration) throws -> String {
        String(data: try JSONEncoder().encode(overlay), encoding: .utf8) ?? ""
    }

    @Test("A widgets-only config keeps exactly the placements it lists")
    func widgetsOnlyConfigKeepsPlacements() throws {
        let board = try decodeBoard(#"{"widgets":[{"kind":"network","size":"s","x":0.1,"y":0.1}]}"#)
        #expect(board.widgets.map(\.kind) == [.network])
    }

    @Test("A retired kind (clock/health) is dropped on decode, keeping the rest")
    func retiredKindsAreDropped() throws {
        let board = try decodeBoard("""
        {"widgets":[{"kind":"clock","size":"s","x":0.1,"y":0.1},{"kind":"health","size":"s","x":0.3,"y":0.1},{"kind":"cpu","size":"m","x":0.5,"y":0.1}]}
        """)
        #expect(board.widgets.map(\.kind) == [.cpu])
    }

    @Test("A corrupt display entry is dropped without taking the other displays with it")
    func corruptEntryDropsOnlyItself() throws {
        let json = """
        {
          "monitorOverlays": {
            "broken": {"enabled":true,"board":{"widgets":"corrupt-not-an-array"}},
            "1552:16843:0": {"enabled":true,"level":"front"}
          }
        }
        """
        let settings = try JSONDecoder().decode(GlobalSettings.self, from: Data(json.utf8))
        #expect(settings.monitorOverlays["broken"] == nil)
        #expect(settings.monitorOverlays["1552:16843:0"]?.level == .front)
    }

    @Test("An unreadable clock loses the clock, not the display's whole overlay")
    func corruptClockKeepsTheRestOfTheEntry() throws {
        let json = """
        {
          "monitorOverlays": {
            "1552:16843:0": {"enabled":true,"level":"front","clock":{"width":"large"}}
          }
        }
        """
        let settings = try JSONDecoder().decode(GlobalSettings.self, from: Data(json.utf8))
        let entry = settings.monitorOverlays["1552:16843:0"]
        #expect(entry?.level == .front)
        #expect(entry?.clock.enabled == false)
    }

    @Test("A board config round-trips unchanged through MonitorOverlayConfiguration")
    func boardRoundTrip() throws {
        var board = MonitorBoardConfiguration()
        board.refreshHz = 1.0
        board.mouseInteractionEnabled = true
        board.widgets = [
            MonitorWidgetPlacement(kind: .cpu, size: .medium, x: 0.0, y: 0.0),
            MonitorWidgetPlacement(kind: .fleet, size: .medium, x: 0.4, y: 0.2),
        ]
        let overlay = MonitorOverlayConfiguration(enabled: true, level: .front, board: board)

        let decoded = try JSONDecoder().decode(
            MonitorOverlayConfiguration.self,
            from: Data(try encodeString(overlay).utf8)
        )
        #expect(decoded == overlay)
    }
}
