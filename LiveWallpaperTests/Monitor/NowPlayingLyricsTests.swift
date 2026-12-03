import Foundation
import os
import Testing
@testable import LiveWallpaper

// MARK: - Injected plumbing

private final class RequestLog: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [URLRequest]())
    func record(_ request: URLRequest) { lock.withLock { $0.append(request) } }
    var requests: [URLRequest] { lock.withLock { $0 } }
    var count: Int { lock.withLock { $0.count } }
    func count(matching needle: String) -> Int {
        lock.withLock { $0.filter { $0.url?.absoluteString.contains(needle) == true }.count }
    }
}

private final class ClockBox: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000_000))
    var now: Date { lock.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { lock.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

/// The fetcher requires `application/json`: a 200 carrying anything else is not
/// a catalogue row.
private func ok(_ request: URLRequest, _ data: Data) -> (Data, URLResponse) {
    (data, HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Type": "application/json"]
    )!)
}

private func status(_ request: URLRequest, _ code: Int) -> (Data, URLResponse) {
    (Data(), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
}

private let syncedFixture = "[00:10.00] first line\n[00:20.50] second line"

private func recordJSON(
    synced: String? = syncedFixture,
    instrumental: Bool = false,
    trackName: String = "Creep",
    artistName: String = "Radiohead",
    albumName: String = "Pablo Honey"
) -> Data {
    var object: [String: Any] = [
        "trackName": trackName,
        "artistName": artistName,
        "albumName": albumName,
        "instrumental": instrumental,
    ]
    if let synced { object["syncedLyrics"] = synced }
    return try! JSONSerialization.data(withJSONObject: object)
}

private func searchJSON(_ rows: [Data]) -> Data {
    let objects = rows.map { try! JSONSerialization.jsonObject(with: $0) }
    return try! JSONSerialization.data(withJSONObject: objects)
}

private func trackState(
    title: String = "Creep",
    artist: String? = "Radiohead",
    album: String? = "Pablo Honey",
    duration: Double? = 239
) -> MonitorNowPlayingState {
    var state = MonitorNowPlayingState(phase: .playing, title: title)
    state.artist = artist
    state.album = album
    state.duration = duration
    state.playerBundleID = "com.spotify.client"
    state.trackID = "spotify:track:\(title)"
    return state
}

// MARK: - Tests

@Suite("Now Playing lyrics")
struct NowPlayingLyricsTests {
    // MARK: Parsing

    @Test("Both timestamp precisions parse to the same seconds")
    func bothPrecisionsParse() {
        let lines = NowPlayingLyrics.parseLRC("[00:12.34] two digits\n[01:02.500] three digits")
        #expect(lines.count == 2)
        #expect(abs(lines[0].time - 12.34) < 0.0001)
        #expect(lines[0].text == "two digits")
        #expect(abs(lines[1].time - 62.5) < 0.0001)
        #expect(lines[1].text == "three digits")
    }

    @Test("Word tags become words; the line keeps its full text")
    func wordTagsParse() {
        let lines = NowPlayingLyrics.parseLRC("[00:10.00]<00:10.00>Hello <00:10.80>world")
        #expect(lines.count == 1)
        #expect(lines[0].text == "Hello world")
        #expect(lines[0].words?.map(\.text) == ["Hello ", "world"])
        #expect(lines[0].words?.map(\.time) == [10, 10.8])

        let repeated = NowPlayingLyrics.parseLRC("[00:10.00][00:30.00]<00:10.00>a <00:11.00>b")
        #expect(repeated.count == 2)
        #expect(repeated[0].words?.map(\.time) == [10, 11])
        #expect(repeated[1].words?.map(\.time) == [30, 31])

        #expect(NowPlayingLyrics.parseLRC("[00:10.00]plain")[0].words == nil)
    }

    @Test("Search rejects a different title even when artist and album agree")
    func rejectsDifferentRecording() {
        typealias Candidate = NowPlayingLyricsFetcher.Candidate
        let wrong = Candidate(trackName: "Other Song", artistName: "Radiohead", albumName: "Pablo Honey", syncedLyrics: syncedFixture)
        let live = Candidate(trackName: "Creep (Live)", artistName: "Radiohead", syncedLyrics: syncedFixture)
        let extended = Candidate(trackName: "Creep", artistName: "Radiohead", syncedLyrics: syncedFixture, duration: 350)
        for candidate in [wrong, live, extended] {
            #expect(NowPlayingLyricsFetcher.bestMatch(in: [candidate], artist: "Radiohead", title: "Creep", album: "Pablo Honey", duration: 239) == nil)
        }
        let normalized = Candidate(trackName: "  CREEP  ", artistName: "radiohead", syncedLyrics: syncedFixture, duration: 240)
        #expect(NowPlayingLyricsFetcher.bestMatch(in: [normalized], artist: "Radiohead", title: "Creep", album: nil, duration: 239) != nil)
    }

    @Test("System web and local-media titles never enter external lyric searches")
    func systemMediaStaysLocal() async throws {
        let log = RequestLog()
        let fetcher = NowPlayingLyricsFetcher(transport: { request in
            log.record(request)
            return ok(request, recordJSON())
        })
        var state = trackState()
        state.isSystemMedia = true
        for bundle in ["com.google.Chrome", "com.colliderli.iina"] {
            state.playerBundleID = bundle
            let lines = try await fetcher.lyrics(for: state)
            #expect(lines == nil)
        }
        #expect(log.count == 0)
        state.playerBundleID = "com.apple.Music"
        let lines = try await fetcher.lyrics(for: state)
        #expect(lines?.isEmpty == false)
        #expect(log.count == 1)
        let store = await NowPlayingLyricsStore(load: { try await fetcher.lyrics(for: $0) }, cancelOthers: { _ in })
        let cached = await store.lyrics(for: state)
        #expect(!cached.isEmpty)
        state.mediaKind = .video
        let hidden = await store.lyrics(for: state)
        let rejected = try await fetcher.lyrics(for: state)
        #expect(hidden.isEmpty)
        #expect(rejected == nil)
        #expect(log.count == 1, "Video classification must suppress lookup and cached music lyrics")
    }

    @Test("No usable match is negative-cached until the TTL expires")
    func noMatchIsNegativeCached() async throws {
        let log = RequestLog()
        let clock = ClockBox()
        let fetcher = NowPlayingLyricsFetcher(
            transport: { request in
                log.record(request)
                let url = request.url!.absoluteString
                if url.contains("/api/get") { return status(request, 404) }
                return ok(request, searchJSON([]))
            },
            now: { clock.now }
        )

        #expect(try await fetcher.lyrics(for: trackState()) == nil)
        #expect(log.count == 2)

        #expect(try await fetcher.lyrics(for: trackState()) == nil)
        #expect(log.count == 2)

        clock.advance(NowPlayingLyricsFetcher.negativeTTL + 1)
        #expect(try await fetcher.lyrics(for: trackState()) == nil)
        #expect(log.count == 4)
    }

    @Test("A body past the 512KB cap is abandoned without a retry")
    func oversizeBodyIsAbandoned() async throws {
        let log = RequestLog()
        let oversize = Data(count: NowPlayingLyricsFetcher.maxBodyBytes + 1)
        let fetcher = NowPlayingLyricsFetcher(transport: { request in
            log.record(request)
            return ok(request, oversize)
        })

        #expect(try await fetcher.lyrics(for: trackState()) == nil)
        // 2 = one exact call plus one search call, and no retry.
        #expect(log.count == 2)
        #expect(try await fetcher.lyrics(for: trackState()) == nil)
        #expect(log.count == 2)
    }
}
