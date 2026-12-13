import AppKit

extension NSApplication {
    var sheetHostWindow: NSWindow? {
        // Not `NSApp.windows.first`: that can be a wallpaper window.
        keyWindow ?? mainWindow
    }
}
