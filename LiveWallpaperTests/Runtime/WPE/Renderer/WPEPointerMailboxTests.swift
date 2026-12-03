#if !LITE_BUILD
import AppKit
import CoreGraphics
@testable import LiveWallpaper
import os
import simd
import Testing

@Suite("WPE pointer mailbox")
struct WPEPointerMailboxTests {
    private static let frame = CGRect(x: 100, y: 200, width: 800, height: 600)

    @Test("Published view geometry agrees with AppKit screen-to-view coordinates")
    @MainActor
    func matchesAppKitViewCoordinates() {
        let window = NSWindow(
            contentRect: Self.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        let view = NSView(frame: NSRect(origin: .zero, size: Self.frame.size))
        window.contentView = view

        let geo = WPEPointerPublisher.geometry(of: view)
        let probes = [
            CGPoint(x: 500, y: 500),
            CGPoint(x: 120, y: 780),
            CGPoint(x: 899, y: 200),
            CGPoint(x: 50, y: 50),
            CGPoint(x: 1000, y: 900)
        ]
        for probe in probes {
            let local = view.convert(window.convertPoint(fromScreen: probe), from: nil)
            let live: WPEMetalPointerSample = view.bounds.contains(local)
                ? .inside(SIMD2(Double((local.x - view.bounds.minX) / view.bounds.width),
                                Double(1 - (local.y - view.bounds.minY) / view.bounds.height)))
                : .inactive
            let boxed = WPEPointerMailbox.pointerSample(forScreenLocation: probe, geometry: geo)
            #expect(boxed == live, "probe \(probe): \(boxed) vs \(live)")
        }
    }

    @Test("Concurrent read/write stays torn-free")
    func concurrentTornFree() async {
        let mailbox = WPEPointerMailbox()
        let down = WPEPointerFrame(
            position: SIMD2<Double>(0.1, 0.9),
            clickPosition: SIMD2<Double>(0.1, 0.9),
            isDown: true,
            isRightDown: true
        )

        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for index in 0..<5000 {
                    if index.isMultiple(of: 2) {
                        mailbox.publishPointerFrame(down)
                    } else {
                        mailbox.publishPointerFrame(.neutral)
                    }
                }
                return true
            }
            group.addTask {
                for index in 0..<5000 {
                    mailbox.setClickCaptureEnabled(index.isMultiple(of: 2))
                    mailbox.publishGeometry(
                        WPEPointerMailbox.Geometry(viewFrameInScreen: Self.frame)
                    )
                    mailbox.publishMouseLocation(
                        CGPoint(x: 300 + Double(index % 200), y: 300),
                        timestampNanos: UInt64(index)
                    )
                }
                return true
            }
            group.addTask {
                var ok = true
                for _ in 0..<5000 {
                    let reading = mailbox.read()
                    let frameOK = reading.pointerFrame == down || reading.pointerFrame == .neutral
                    let sampleOK: Bool
                    if reading.pointerSample.isInsideView {
                        let p = reading.pointerSample.position
                        sampleOK = p.x >= 0 && p.x <= 1 && p.y >= 0 && p.y <= 1
                    } else {
                        sampleOK = reading.pointerSample == .inactive
                    }
                    ok = ok && frameOK && sampleOK
                }
                return ok
            }

            var allOK = true
            for await result in group { allOK = allOK && result }
            #expect(allOK)
        }
    }

    private func desktopFrame(_ down: Bool) -> WPEPointerFrame {
        var frame = WPEPointerFrame(position: SIMD2(0.25, 0.75), clickPosition: SIMD2(0.5, 0.5),
                                    isDown: down, isRightDown: false)
        frame.gesture = 7
        return frame
    }

    @Test("A native release after click capture turns off lets the next desktop click through")
    func nativeReleaseAfterCaptureOffClearsSuppression() {
        let mailbox = WPEPointerMailbox()
        mailbox.setClickCaptureEnabled(true)
        mailbox.publishPointerFrame(desktopFrame(true))
        mailbox.setClickCaptureEnabled(false)
        mailbox.publishPointerFrame(desktopFrame(false))
        #expect(mailbox.takeButtonEvents(through: mailbox.read().buttonCursor).edges.isEmpty,
                "A native frame with capture off would queue an edge")
        mailbox.publishDesktopButtonFrame(desktopFrame(true), isInsideView: true)
        mailbox.publishDesktopButtonFrame(desktopFrame(false), isInsideView: true)
        let edges = mailbox.takeButtonEvents(through: mailbox.read().buttonCursor).edges
        #expect(edges.map(\.frame) == [desktopFrame(true), desktopFrame(false)],
                "The first desktop click after capture turned off was swallowed as a held press")
        #expect(edges.map(\.fromDesktop) == [true, true])
    }
}

@Suite("WPE pointer publisher")
@MainActor
struct WPEPointerPublisherTests {
    @Test("Pointer enter publishes the inside sample before the wake callback")
    func pointerEnterPublishesMailboxBeforeWake() throws {
        let mailbox = WPEPointerMailbox()
        let window = makePointerTestWindow()
        defer { window.close() }
        let view = try #require(window.contentView)
        mailbox.publishGeometry(WPEPointerPublisher.geometry(of: view))

        let publisher = WPEPointerPublisher(mailbox: mailbox, view: view)
        var insideDuringEnter = false
        publisher.onPointerEnteredView = {
            insideDuringEnter = mailbox.read().pointerSample.isInsideView
        }

        publisher.ingestPointerLocation(CGPoint(x: 0, y: 0))
        #expect(!mailbox.read().pointerSample.isInsideView)
        publisher.ingestPointerLocation(CGPoint(x: 500, y: 500))
        #expect(insideDuringEnter)
        #expect(mailbox.read().pointerSample.isInsideView)
    }
}

@MainActor
private func makePointerTestWindow() -> NSWindow {
    let window = NSWindow(
        contentRect: CGRect(x: 100, y: 200, width: 800, height: 600),
        styleMask: .borderless,
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
    return window
}
#endif
