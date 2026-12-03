import Foundation
@testable import LiveWallpaper
import Testing

@Suite("SteamCMD subscription refresh")
struct SteamCMDSubscriptionRefreshTests {
    private let request = "[2026-10-21 01:15:36] [AppID 431960] Requesting updated subscription list\n"
    private let changed = "[2026-10-21 01:15:37] [AppID 431960] Subscribed items changed. Number of items: 1 (update time: 200)\n"

    @Test("A delayed complete response is required, then the ledger must match its version and count")
    func delayedResponseRejectsOldCache() throws {
        let log = try fixture("")
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let refresh = SteamCMDSubscriptionRefresh(logURL: log)
        try append(request, to: log)
        refresh.poll()
        #expect(refresh.completion == nil)
        // A child can flush the acknowledgement across several writes.
        try append(String(changed.dropLast(3)), to: log)
        refresh.poll()
        #expect(refresh.completion == nil)
        try append(String(changed.suffix(3)), to: log)
        refresh.poll()
        let completion = try #require(refresh.completion)
        #expect(completion.subscriptions(in: ledger(time: "100")) == nil)
        #expect(completion.subscriptions(in: ledger(id: nil)) == nil)
        #expect(completion.subscriptions(in: ledger(appID: "730")) == nil)
        #expect(completion.subscriptions(in: ledger()) == ["123"])
        #expect(completion.subscriptions(in: String(ledger().dropLast(3))) == nil)
    }

    @Test("A confirmed empty list is distinct from an absent or unconfirmed cache")
    func confirmedEmptyList() throws {
        let log = try fixture("")
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let refresh = SteamCMDSubscriptionRefresh(logURL: log)
        try append(request + changed.replacingOccurrences(of: "items: 1", with: "items: 0"), to: log)
        refresh.poll()
        let completion = try #require(refresh.completion)
        #expect(completion.subscriptions(in: ledger(id: nil)) == [])
        #expect(completion.subscriptions(in: "") == nil)
    }

    private func ledger(time: String = "200", id: String? = "123", appID: String = "431960") -> String {
        let item = id.map { "\"0\" { \"publishedfileid\" \"\($0)\" }" } ?? ""
        return "\"subscribedfiles\" { \"appid\" \"\(appID)\" \"time_last_updated\" \"\(time)\" \(item) }"
    }

    private func fixture(_ text: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let log = directory.appendingPathComponent("workshop_log.txt")
        try text.write(to: log, atomically: false, encoding: .utf8)
        return log
    }

    private func append(_ text: String, to log: URL) throws {
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }
}
