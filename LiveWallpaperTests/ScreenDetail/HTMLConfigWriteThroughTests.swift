@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@MainActor
@Suite("HTMLConfig write-through binding")
struct HTMLConfigWriteThroughTests {
    @MainActor
    private final class Store {
        var config = HTMLConfig.default
        var commits: [HTMLConfig] = []

        var binding: Binding<HTMLConfig> {
            Binding(get: { self.config }, set: { self.config = $0 })
        }
    }

    @Test("Writing the current value neither stores nor commits")
    func unchangedValueIsDropped() {
        let store = Store()
        let before = store.config
        let muted = store.binding.writingThrough(\.muteAudio) { store.commits.append($0) }

        muted.wrappedValue = before.muteAudio

        #expect(store.config == before)
        #expect(store.commits.isEmpty)
    }

    @Test("A changed value is stored and committed exactly once")
    func changedValueCommitsOnce() {
        let store = Store()
        let muted = store.binding.writingThrough(\.muteAudio) { store.commits.append($0) }
        let target = !store.config.muteAudio

        muted.wrappedValue = target

        #expect(store.config.muteAudio == target)
        #expect(store.commits == [store.config])
    }

    @Test("The whole-config key path commits only real changes")
    func identityKeyPathCommitsOnlyChanges() {
        let store = Store()
        let whole = store.binding.writingThrough(\.self) { store.commits.append($0) }
        var next = store.config
        next.allowJavaScript.toggle()

        whole.wrappedValue = store.config
        whole.wrappedValue = next

        #expect(store.config == next)
        #expect(store.commits == [next])
    }
}
