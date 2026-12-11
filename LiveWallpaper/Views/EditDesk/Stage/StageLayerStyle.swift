import AppKit
import LiveWallpaperCore
import QuartzCore

@MainActor
enum StageLayerStyle {
    /// Fixed on purpose: these are the colours drawn *over* a wallpaper thumbnail, and the
    /// thumbnail does not get lighter when the app does.
    static var white: CGColor {
        NSColor.white.cgColor
    }

    static var black: CGColor {
        NSColor.black.cgColor
    }

    static var clear: CGColor {
        NSColor.black.withAlphaComponent(0).cgColor
    }

    static func fadeOpacity(_ layer: CALayer, from: Float) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = layer.opacity
        animation.duration = 0.15
        layer.add(animation, forKey: "opacity")
    }

    /// `previous` is the model value to use off-screen, where there is no presentation layer. On
    /// screen the model layer already holds the running animation's end value, so a reversal read
    /// from it would cut to that end before fading back.
    static func fadeOpacity(_ layer: CALayer, resumingFrom previous: Float) {
        fadeOpacity(layer, from: layer.presentation()?.opacity ?? previous)
    }

    /// Reduce Motion's stand-in for a shake: the dip-and-return `ModalDragGhost` uses, within the
    /// same 0.15s budget as a fade.
    static func pulseOpacity(_ layer: CALayer) {
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [layer.opacity, Float(DesignTokens.Opacity.dimmedContent), layer.opacity]
        animation.keyTimes = [0, 0.5, 1]
        animation.duration = 0.15
        layer.add(animation, forKey: "opacity")
    }

    static func text(_ layer: CATextLayer, size: CGFloat, weight: NSFont.Weight = .regular, mono: Bool = false) {
        layer.font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        layer.fontSize = size
        layer.truncationMode = .end
        layer.contentsScale = 2
    }

    /// `weight` has to match what `text(_:size:weight:mono:)` set on the layer being measured:
    /// measuring semibold as regular is what puts a centred row off centre.
    static func width(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, mono: Bool = false) -> CGFloat {
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The height a `CATextLayer` gives one line, which it draws from the top of its frame.
    static func lineHeight(size: CGFloat, weight: NSFont.Weight = .regular, mono: Bool = false) -> CGFloat {
        let font = (mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)) as CTFont
        return CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
    }

    static func symbol(_ name: String, tint: CGColor, pointSize: CGFloat = 11) -> CGImage? {
        guard let tint = NSColor(cgColor: tint), let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))?
            .withSymbolConfiguration(.init(paletteColors: [tint])) else { return nil }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func roundedPath(_ rect: CGRect, top: CGFloat, bottom: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + top, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - top, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + top), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - bottom, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - bottom), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + top))
        path.addQuadCurve(to: CGPoint(x: rect.minX + top, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
