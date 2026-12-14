import CoreGraphics
import LiveWallpaperCore

@MainActor
final class InMemoryConfigurationPersistence: ScreenConfigurationPersisting {
    private var values: [ScreenConfiguration]
    private(set) var saves = 0
    var onSave: ((ScreenConfiguration) -> Void)?

    init(_ configurations: [ScreenConfiguration] = []) {
        values = configurations
    }

    func getConfiguration(for screenID: CGDirectDisplayID) -> ScreenConfiguration? {
        values.first { $0.screenID == screenID }
    }

    func saveConfiguration(_ configuration: ScreenConfiguration) {
        values.removeAll { $0.screenID == configuration.screenID }
        values.append(configuration)
        saves += 1
        onSave?(configuration)
    }

    func cleanSettingsForScreen(_ screenID: CGDirectDisplayID) {
        values.removeAll { $0.screenID == screenID }
    }

    func loadConfigurations() -> [ScreenConfiguration] {
        values
    }

    func replaceAllConfigurations(_ configurations: [ScreenConfiguration]) {
        values = configurations
    }
}
