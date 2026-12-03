import Testing
import Foundation
import LiveWallpaperCore
@testable import LiveWallpaper

@Suite("HTMLSource(userInput:) parsing")
struct HTMLSourceParsingTests {
    @Test("Hostless http:// is rejected as URL (falls through to inline)")
    func hostlessHTTPRejected() {
        let parsed = HTMLSource(userInput: "http://")
        if case .url = parsed {
            Issue.record("Hostless http:// must not become a URL source")
        }
    }

    @Test("localhost:3000 parses as URL")
    func localhostWithPort() {
        let parsed = HTMLSource(userInput: "localhost:3000")
        guard case .url(let url) = parsed else {
            Issue.record("Expected .url for localhost:3000, got \(String(describing: parsed))")
            return
        }
        #expect(url.host == "localhost")
        #expect(url.port == 3000)
    }

    @Test("Inline JS with dot does not become a URL")
    func inlineJSDotNotURL() {
        let parsed = HTMLSource(userInput: #"console.log("hello")"#)
        if case .url = parsed {
            Issue.record("Inline JS must not be parsed as a URL")
        }
    }

    @Test("youtube.com/watch?v=ID rewrites to youtube-nocookie embed")
    func youtubeWatchToEmbed() {
        let parsed = HTMLSource(userInput: "https://www.youtube.com/watch?v=d56mG7DezGs")
        guard case .url(let url) = parsed else {
            Issue.record("Expected .url, got \(String(describing: parsed))")
            return
        }
        #expect(url.host == "www.youtube-nocookie.com")
        #expect(url.path == "/embed/d56mG7DezGs")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let names = Set(items.map(\.name))
        #expect(names.contains("autoplay"))
        #expect(names.contains("loop"))
        #expect(names.contains("playlist"))
        #expect(items.first(where: { $0.name == "playlist" })?.value == "d56mG7DezGs")
    }

    @Test("Malformed video ID does not trigger rewrite")
    func malformedIDFallback() {
        let parsed = HTMLSource(userInput: "https://www.youtube.com/watch?v=bad/id")
        guard case .url(let url) = parsed else {
            Issue.record("Expected .url, got \(String(describing: parsed))")
            return
        }
        #expect(url.host == "www.youtube.com")
    }
}
