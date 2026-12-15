import Foundation
import Testing

@Suite("External fixture selection")
struct ExternalFixtureSelectionTests {
    @Test("External fixtures require explicit opt-in and an absolute path")
    func externalFixtureSelectionIsExplicit() {
        let key = "EXTERNAL_FIXTURE_PATH"
        let enabled = "LIVEWALLPAPER_EXTERNAL_FIXTURES"
        #expect(TestScratch.externalFixtureURL(pathKey: key, environment: [:]) == nil)
        #expect(TestScratch.externalFixtureURL(pathKey: key, environment: [key: "/tmp/corpus"]) == nil)
        #expect(TestScratch.externalFixtureURL(pathKey: key, environment: [enabled: "1"]) == nil)
        for path in ["", "relative/corpus", "~/corpus", "/tmp/invalid\0path"] {
            #expect(TestScratch.externalFixtureURL(
                pathKey: key, environment: [enabled: "1", key: path]
            ) == nil)
        }
        #expect(TestScratch.externalFixtureURL(
            pathKey: key, environment: [enabled: "1", key: "/tmp/explicit-corpus"]
        )?.path == "/tmp/explicit-corpus")
    }
}
