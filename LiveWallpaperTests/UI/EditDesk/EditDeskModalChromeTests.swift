import AppKit
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("Edit Desk modal chrome — geometry, ESC and ⌘n dispatch")
@MainActor
struct EditDeskModalChromeTests {
    private func chrome(
        windowSize: CGSize = CGSize(width: 1280, height: 820),
        onDismiss: @escaping () -> Void = {},
        onEscape: @escaping () -> Bool = { false },
        onTargetShortcut: ((Int) -> Void)? = nil
    ) -> EditDeskModalChrome<EmptyView> {
        EditDeskModalChrome(
            windowSize: windowSize,
            onDismiss: onDismiss,
            onEscape: onEscape,
            onTargetShortcut: onTargetShortcut
        ) { _ in EmptyView() }
    }

    // MARK: Geometry

    // MARK: ESC

    @Test("A panel that consumed ESC keeps the modal open; a panel that declined it dismisses")
    func escapeReachesThePanelBeforeTheDismiss() {
        var dismissals = 0
        var panelConsumesEscape = false
        let subject = chrome(onDismiss: { dismissals += 1 }, onEscape: { panelConsumesEscape })

        subject.escape()
        #expect(dismissals == 1, Comment(rawValue: "A declined ESC must close the modal"))

        panelConsumesEscape = true
        subject.escape()
        #expect(dismissals == 1, Comment(rawValue: "ESC consumed by the panel still dismissed the modal"))
    }

    // MARK: Source contract

}

#if !LITE_BUILD
/// ← → as the user meets them: real clicks and key presses on both detail modals, in a window parked offscreen.
@Suite("Detail modal ← → beside the panel, in a window", .serialized)
@MainActor
struct ModalArrowWindowTests {
    enum Modal: CaseIterable {
        case library, workshop
    }

    /// The smallest Edit Desk window: the panel leaves a 60pt gutter each side, 372 is its middle.
    fileprivate static let size = CGSize(width: 1040, height: 700)

    @Test("The apply shortcut follows the displayed item and its applied state", .timeLimit(.minutes(1)))
    func applyShortcutFollowsPaging() async throws {
        let model = ModalShortcutProbeModel()
        let size = Self.size
        let host = FirstMouseHost(rootView: ModalShortcutProbe(model: model).frame(width: size.width, height: size.height))
        let window = ParkedTestWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.parkOffScreen()
        window.makeKey()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        for (id, applied, expected) in [("first", true, "show first"), ("second", false, "apply second"), ("second", true, "show second")] {
            model.itemID = id
            model.applied = applied
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "1", charactersIgnoringModifiers: "1",
                isARepeat: false, keyCode: 18
            ))
            NSApp.sendEvent(event)
            let deadline = ContinuousClock.now + .seconds(2)
            while model.presses.last != expected, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(model.presses.last == expected, Comment(rawValue: "expected \(expected), received \(model.presses)"))
        }
        #expect(model.presses == ["show first", "apply second", "show second"])
    }
}

@MainActor @Observable
private final class ModalShortcutProbeModel {
    var itemID = "first"
    var applied = true
    var presses: [String] = []
}

private struct ModalShortcutProbe: View {
    let model: ModalShortcutProbeModel

    var body: some View {
        let id = model.itemID
        var targets = ProbeFixtures.targets(thumbnail: nil)
        targets[0].isApplied = model.applied
        return WallpaperModal(
            content: WallpaperModalContent(itemID: id, title: id, kind: .video), targets: targets,
            actions: WallpaperModalActions(
                applyTo: { _ in model.presses.append("apply \(id)") }, applyToAllDisplays: {},
                showDisplay: { _ in model.presses.append("show \(id)") }
            ),
            requestRename: {}, requestDelete: {},
            navigation: ModalNavigation(canGoPrevious: false, canGoNext: false, previous: {}, next: {}),
            windowSize: ModalArrowWindowTests.size, titlebarInset: DesignTokens.EditDesk.Spacing.topBar,
            onDismiss: {}, onDrag: { _ in }
        )
    }
}
#endif
