#if !LITE_BUILD
import AppKit
import CoreGraphics
@testable import LiveWallpaper
import LiveWallpaperCore

/// RGBA8 view over a rendered bitmap. Coordinates are points from the top-left.
struct ProbeImage: Equatable {
    let width: Int
    let height: Int
    let scale: CGFloat
    private let buffer: [UInt8]

    init(cgImage: CGImage, viewWidth: CGFloat) {
        width = cgImage.width
        height = cgImage.height
        scale = CGFloat(cgImage.width) / viewWidth
        buffer = Self.rgba(from: cgImage)
    }

    /// Redrawn into a context of known layout: the cached rep's own format varies by backing store.
    private static func rgba(from cgImage: CGImage) -> [UInt8] {
        let width = cgImage.width
        let height = cgImage.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        }
        return data
    }

    func rgb(px x: Int, _ y: Int) -> ProbeColor {
        guard x >= 0, y >= 0, x < width, y < height else { return ProbeColor(r: -1, g: -1, b: -1) }
        let offset = (y * width + x) * 4
        return ProbeColor(r: Int(buffer[offset]), g: Int(buffer[offset + 1]), b: Int(buffer[offset + 2]))
    }

    /// Horizontal runs of matching pixels along one row, in points.
    func runs(inRow yPoints: CGFloat, _ predicate: (ProbeColor) -> Bool) -> [ProbeRun] {
        let y = Int((yPoints * scale).rounded(.down))
        var result: [ProbeRun] = []
        var start: Int?
        for x in 0 ..< width {
            if predicate(rgb(px: x, y)) {
                if start == nil {
                    start = x
                }
            } else if let s = start {
                result.append(ProbeRun(x: CGFloat(s) / scale, width: CGFloat(x - s) / scale))
                start = nil
            }
        }
        if let s = start {
            result.append(ProbeRun(x: CGFloat(s) / scale, width: CGFloat(width - s) / scale))
        }
        return result
    }

    /// First and last matching row (points) in one column.
    func verticalSpan(inColumn xPoints: CGFloat, _ predicate: (ProbeColor) -> Bool) -> (top: CGFloat, bottom: CGFloat)? {
        let x = Int((xPoints * scale).rounded(.down))
        var first = -1
        var last = -1
        for y in 0 ..< height where predicate(rgb(px: x, y)) {
            if first < 0 {
                first = y
            }
            last = y
        }
        guard first >= 0 else { return nil }
        return (CGFloat(first) / scale, CGFloat(last + 1) / scale)
    }
}

struct ProbeColor {
    let r: Int
    let g: Int
    let b: Int

    /// Saturated primaries survive the panel's translucency, so each is an unambiguous marker.
    var isRed: Bool {
        r > 150 && g < 90 && b < 90
    }

    var isBlue: Bool {
        b > 150 && r < 90 && g < 90
    }

    var isMagenta: Bool {
        r > 150 && b > 150 && g < 90
    }
}

struct ProbeRun {
    let x: CGFloat
    let width: CGFloat
}

@MainActor
enum ProbeRenderer {
    /// A flat image, used as a measurement target in views that only accept a `CGImage`.
    static func solid(_ color: NSColor, size: CGSize = CGSize(width: 64, height: 36)) -> CGImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    static let previewRed = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    static let thumbnailBlue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    static let heroMagenta = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
    static let hudCyan = NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1)
    static let inspectorYellow = NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)
}

// MARK: - Fixtures

@MainActor
enum ProbeFixtures {
    static func targets(thumbnail: CGImage?) -> [ModalDisplayTarget] {
        [
            ModalDisplayTarget(id: 1, name: "MPG321CX", shortcutIndex: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                               thumbnail: thumbnail, isPrimary: true),
            ModalDisplayTarget(id: 2, name: "MacBook Pro", shortcutIndex: 2, frame: CGRect(x: 1920, y: 0, width: 1728, height: 1080),
                               thumbnail: thumbnail, isPrimary: false),
        ]
    }
}
#endif
