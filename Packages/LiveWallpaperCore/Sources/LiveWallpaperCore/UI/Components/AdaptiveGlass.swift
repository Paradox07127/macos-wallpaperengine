import SwiftUI

public enum AdaptiveGlassShape: Equatable, Sendable {
    case circle
    case capsule
    case roundedRectangle(CGFloat)
}

public enum AdaptiveGlassProminence: Sendable {
    case regular
    case prominent
}

/// `circle` is for single-glyph icon buttons, matching the macOS 26 Liquid Glass icon-control look.
public enum AdaptiveGlassButtonShape: Sendable {
    case capsule
    case circle
}

public struct AdaptiveGlassContainer<Content: View>: View {
    private let spacing: CGFloat?
    private let content: Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(macOS 26.0, *), AdaptiveGlass.isAvailable {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

/// A segmented control's selected thumb: interactive glass tinted with `fill` on macOS 26,
/// a plain `fill` capsule on 14/15 or with Reduce Transparency. Place it in the shell's container.
public struct AdaptiveGlassSelectionCapsule: View {
    private let fill: Color

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(fill: Color) {
        self.fill = fill
    }

    public var body: some View {
        if #available(macOS 26.0, *), AdaptiveGlass.isAvailable, !reduceTransparency {
            Color.clear.glassEffect(.regular.tint(fill).interactive(), in: .capsule)
        } else {
            Capsule().fill(fill)
        }
    }
}

public extension View {
    /// `stroked: false` suppresses the fallback path's own outline, for callers that
    /// already draw an edge on the same shape (else two hairlines on macOS 14/15).
    func adaptiveGlassSurface(
        _ shape: AdaptiveGlassShape = .roundedRectangle(DesignTokens.Corner.panel),
        tint: Color? = nil,
        interactive: Bool = false,
        stroked: Bool = true
    ) -> some View {
        modifier(AdaptiveGlassSurfaceModifier(
            shape: shape,
            tint: tint,
            interactive: interactive,
            stroked: stroked
        ))
    }

    /// `size: nil` lets the environment's `controlSize` flow through (e.g. the
    /// `.small` set by `SettingRow`); pass a value only to pin a specific size.
    func adaptiveGlassButton(
        _ prominence: AdaptiveGlassProminence = .regular,
        shape: AdaptiveGlassButtonShape = .capsule,
        size: ControlSize? = nil
    ) -> some View {
        modifier(AdaptiveGlassButtonModifier(prominence: prominence, shape: shape, size: size))
    }

    /// Adds zero padding, so it changes a badge's backing and never its footprint.
    /// `in:` takes a rounded rectangle for multi-line panels; a capsule's caps read as
    /// an oversized pill there.
    func thumbnailBadgeGlass(
        tint: Color = .black,
        opacity: Double = 0.6,
        in shape: AdaptiveGlassShape = .capsule
    ) -> some View {
        modifier(ThumbnailBadgeGlassModifier(tint: tint, opacity: opacity, shape: shape))
            .atlasRole("thumbnailBadgeGlass")
    }

    func adaptiveGlassOverMedia(
        _ shape: AdaptiveGlassShape = .capsule,
        scrim: Double = 0.45
    ) -> some View {
        modifier(AdaptiveGlassOverMediaModifier(shape: shape, scrim: scrim))
    }

    /// Callers gate on `AdaptiveGlass.isAvailable` and supply their own pre-macOS 26
    /// treatment - this modifier renders nothing below 26.
    func adaptiveGlassScrimmed(cornerRadius: CGFloat, scrim: Color) -> some View {
        modifier(AdaptiveGlassScrimmedModifier(cornerRadius: cornerRadius, scrim: scrim))
    }

    /// `opacity: nil` keeps the dark constants tuned for a white glyph over artwork;
    /// pass a `thumbnailBadgeGlass`-strength value together with a `tint` instead.
    func floatingGlyphGlass(
        hovered: Bool,
        tint: Color = .black,
        opacity: Double? = nil
    ) -> some View {
        modifier(FloatingGlyphGlassModifier(hovered: hovered, tint: tint, opacity: opacity))
            .atlasRole("floatingGlyphGlass")
    }
}

public enum AdaptiveGlass {
    @MainActor public static var isAvailable: Bool {
        if #available(macOS 26.0, *) { return LiquidGlassPreference.shared.isEnabled }
        return false
    }
}

@MainActor
@Observable
public final class LiquidGlassPreference {
    public static let shared = LiquidGlassPreference()
    public var isEnabled = true
}

private struct AdaptiveGlassScrimmedModifier: ViewModifier {
    let cornerRadius: CGFloat
    let scrim: Color

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        // Checked here as well as at the call site: the next caller should not have to
        // know to gate it.
        if #available(macOS 26.0, *), AdaptiveGlass.isAvailable, !reduceTransparency {
            content
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(scrim)
                )
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            content
        }
    }
}

public enum FloatingGlyphBacking: Equatable, Sendable {
    /// Liquid Glass — only when transparency is allowed and the OS offers it.
    case glass
    /// Opaque disc; `bordered` when Increase Contrast also asks for an edge.
    case opaque(bordered: Bool)
    /// Pre-glass translucent tint.
    case tinted

    public static func resolve(
        glassAvailable: Bool,
        reduceTransparency: Bool,
        increasedContrast: Bool
    ) -> FloatingGlyphBacking {
        if reduceTransparency {
            return .opaque(bordered: increasedContrast)
        }
        return glassAvailable ? .glass : .tinted
    }
}

private struct FloatingGlyphGlassModifier: ViewModifier {
    let hovered: Bool
    var tint: Color = .black
    /// nil = the dark default backing; a value follows `thumbnailBadgeGlass` strength
    /// (glass = value x 0.6, fallback = value).
    var opacity: Double?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @Environment(\.thumbnailBadgeSurface) private var surface

    private var glassOpacity: Double {
        guard let opacity else { return hovered ? 0.32 : 0.18 }
        return (hovered ? min(opacity * 1.3, 1) : opacity) * 0.6
    }

    private var tintedOpacity: Double {
        guard let opacity else { return hovered ? 0.6 : 0.4 }
        return hovered ? min(opacity + 0.1, 1) : opacity
    }

    func body(content: Content) -> some View {
        switch FloatingGlyphBacking.resolve(
            glassAvailable: AdaptiveGlass.isAvailable && surface == .glass,
            reduceTransparency: reduceTransparency,
            increasedContrast: contrast == .increased
        ) {
        case let .opaque(bordered):
            content.background(
                Circle()
                    .fill(tint)
                    // White at 0.22 over black composites to exactly `Color(white: 0.22)`; over a tint
                    // it reads as the same brightening.
                    .overlay(Circle().fill(Color.white.opacity(hovered ? 0.22 : 0)))
                    .overlay {
                        if bordered {
                            Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1)
                        }
                    }
            )
        case .glass:
            if #available(macOS 26.0, *) {
                content.glassEffect(
                    .regular.tint(tint.opacity(glassOpacity)).interactive(),
                    in: .circle
                )
            }
        case .tinted:
            content.background(Circle().fill(tint.opacity(tintedOpacity)))
        }
    }
}

public enum ThumbnailBadgeSurface: Sendable {
    case glass
    case opaque
}

private struct ThumbnailBadgeSurfaceKey: EnvironmentKey {
    static let defaultValue = ThumbnailBadgeSurface.glass
}

public extension EnvironmentValues {
    var thumbnailBadgeSurface: ThumbnailBadgeSurface {
        get { self[ThumbnailBadgeSurfaceKey.self] }
        set { self[ThumbnailBadgeSurfaceKey.self] = newValue }
    }
}

public extension View {
    func thumbnailBadgeSurface(_ surface: ThumbnailBadgeSurface) -> some View {
        environment(\.thumbnailBadgeSurface, surface)
    }
}

private struct ThumbnailBadgeGlassModifier: ViewModifier {
    let tint: Color
    let opacity: Double
    var shape: AdaptiveGlassShape = .capsule

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.thumbnailBadgeSurface) private var surface

    @ViewBuilder
    func body(content: Content) -> some View {
        switch shape {
        case .capsule:
            backing(content, Capsule())
        case .circle:
            backing(content, Circle())
        case .roundedRectangle(let radius):
            backing(content, RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    @ViewBuilder
    private func backing<S: InsettableShape>(_ content: Content, _ shape: S) -> some View {
        if reduceTransparency {
            content.background(shape.fill(tint.opacity(1)))
        } else if #available(macOS 26.0, *), AdaptiveGlass.isAvailable, surface == .glass {
            // Native glass already blurs + refracts; a lighter tint than the
            // fallback keeps the badge legible without going muddy.
            content.glassEffect(.regular.tint(tint.opacity(opacity * 0.6)), in: shape)
        } else {
            // Also the `.opaque` path on macOS 26: a plain tinted fill with a
            // hairline, which is what every badge already looks like on 14/15.
            content.background {
                shape
                    .fill(tint.opacity(opacity))
                    .overlay(
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.35), .white.opacity(0.05)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.5
                        )
                    )
            }
        }
    }
}

private struct AdaptiveGlassSurfaceModifier: ViewModifier {
    let shape: AdaptiveGlassShape
    let tint: Color?
    let interactive: Bool
    var stroked: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var increaseContrast: Bool { colorSchemeContrast == .increased }

    private var tintOpacity: Double { colorScheme == .dark ? 0.20 : 0.11 }

    /// Interactive surfaces boost the fallback tint so small (40-44pt) circular and
    /// capsule targets read against a busy wallpaper backdrop.
    private var fallbackTintOpacity: Double {
        if interactive {
            return colorScheme == .dark ? 0.30 : 0.20
        }
        return colorScheme == .dark ? 0.22 : 0.14
    }

    private var baseStrokeOpacity: Double {
        let base = colorScheme == .dark ? 0.32 : 0.22
        return increaseContrast ? min(base + 0.20, 0.6) : base
    }
    private var neutralStrokeOpacity: Double {
        let base = colorScheme == .dark ? 0.18 : 0.13
        return increaseContrast ? min(base + 0.20, 0.5) : base
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            // Honor Reduce Transparency on every OS — fallbackMaterial renders an
            // opaque window-background fill rather than native Liquid Glass.
            fallbackMaterial(content)
        } else if #available(macOS 26.0, *), AdaptiveGlass.isAvailable {
            nativeGlass(content)
        } else {
            fallbackMaterial(content)
        }
    }

    @available(macOS 26.0, *)
    @ViewBuilder
    private func nativeGlass(_ content: Content) -> some View {
        let baseGlass: Glass = tint.map { .regular.tint($0.opacity(tintOpacity)) } ?? .regular
        let glass: Glass = interactive ? baseGlass.interactive() : baseGlass

        switch shape {
        case .circle:
            content
                .glassEffect(glass, in: .circle)
                .overlay { interactiveOutline(Circle()) }
        case .capsule:
            content
                .glassEffect(glass, in: .capsule)
                .overlay { interactiveOutline(Capsule()) }
        case .roundedRectangle(let radius):
            content
                .glassEffect(glass, in: .rect(cornerRadius: radius))
                .overlay { interactiveOutline(RoundedRectangle(cornerRadius: radius, style: .continuous)) }
        }
    }

    @available(macOS 26.0, *)
    @ViewBuilder
    private func interactiveOutline<S: InsettableShape>(_ shape: S) -> some View {
        if interactive {
            shape
                .strokeBorder(
                    Color.primary.opacity(increaseContrast ? 0.20 : 0.10),
                    lineWidth: increaseContrast ? 0.75 : 0.5
                )
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func fallbackMaterial(_ content: Content) -> some View {
        switch shape {
        case .circle:
            decorate(content, shape: Circle())
        case .capsule:
            decorate(content, shape: Capsule())
        case .roundedRectangle(let radius):
            decorate(content, shape: RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    private func decorate<S: InsettableShape>(_ content: Content, shape: S) -> some View {
        let strokeColor: Color = tint?.opacity(baseStrokeOpacity)
            ?? Color.primary.opacity(neutralStrokeOpacity)
        let strokeWidth: CGFloat = increaseContrast ? 1.0 : 0.6

        return content
            .background {
                ZStack {
                    if reduceTransparency {
                        shape.fill(Color(nsColor: .windowBackgroundColor))
                        if let tint {
                            shape.fill(tint.opacity(fallbackTintOpacity))
                        }
                    } else {
                        if let tint {
                            shape.fill(tint.opacity(fallbackTintOpacity))
                        }
                        shape.fill(.regularMaterial)
                    }
                }
            }
            .overlay {
                if stroked {
                    shape.strokeBorder(strokeColor, lineWidth: strokeWidth)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(shape)
    }
}

private struct AdaptiveGlassButtonModifier: ViewModifier {
    let prominence: AdaptiveGlassProminence
    let shape: AdaptiveGlassButtonShape
    let size: ControlSize?

    private var borderShape: ButtonBorderShape {
        switch shape {
        case .capsule: return .capsule
        case .circle:  return .circle
        }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), AdaptiveGlass.isAvailable {
            switch prominence {
            case .regular:
                sized(content).buttonStyle(.glass).buttonBorderShape(borderShape)
            case .prominent:
                sized(content).buttonStyle(.glassProminent).buttonBorderShape(borderShape)
            }
        } else {
            switch prominence {
            case .regular:
                sized(content)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(borderShape)
            case .prominent:
                sized(content)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(borderShape)
            }
        }
    }

    @ViewBuilder
    private func sized(_ content: Content) -> some View {
        if let size {
            content.controlSize(size)
        } else {
            content
        }
    }
}

private struct AdaptiveGlassOverMediaModifier: ViewModifier {
    let shape: AdaptiveGlassShape
    let scrim: Double

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// Raised on the painted path: without the material's own blur separating the
    /// bar from the wallpaper, the scrim is doing all of the work.
    private var paintedScrim: Double {
        min(scrim + 0.22, 0.92)
    }

    private var increasedContrastScrim: Double {
        min(scrim + 0.2, 0.95)
    }

    func body(content: Content) -> some View {
        switch shape {
        case .capsule:
            backing(content, Capsule())
        case .circle:
            backing(content, Circle())
        case let .roundedRectangle(radius):
            backing(content, RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    @ViewBuilder
    private func backing(_ content: Content, _ shape: some InsettableShape) -> some View {
        let level = contrast == .increased ? increasedContrastScrim : scrim
        if reduceTransparency {
            painted(content, shape, opacity: 1)
        } else if #available(macOS 26.0, *), AdaptiveGlass.isAvailable {
            content
                .background(shape.fill(Color.black.opacity(level)))
                .glassEffect(.regular, in: shape)
        } else {
            painted(content, shape, opacity: contrast == .increased ? 1 : paintedScrim)
        }
    }

    private func painted(_ content: Content, _ shape: some InsettableShape, opacity: Double) -> some View {
        content
            .background(shape.fill(Color.black.opacity(opacity)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
    }
}
