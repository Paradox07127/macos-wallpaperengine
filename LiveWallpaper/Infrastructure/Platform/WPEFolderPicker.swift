#if !LITE_BUILD
import AppKit
import Foundation

enum WPEFolderPicker {
    @MainActor
    static func chooseImportFolder() -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.Panel.importProject
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}
#endif
