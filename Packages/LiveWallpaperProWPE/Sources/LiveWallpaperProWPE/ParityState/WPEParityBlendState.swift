/// `D3D11_RENDER_TARGET_BLEND_DESC`.
public struct WPEParityRenderTargetBlendDesc: Sendable, Hashable {
    public var blendEnable: Bool
    public var srcBlend: D3D11Blend
    public var destBlend: D3D11Blend
    public var blendOp: D3D11BlendOp
    public var srcBlendAlpha: D3D11Blend
    public var destBlendAlpha: D3D11Blend
    public var blendOpAlpha: D3D11BlendOp
    public var renderTargetWriteMask: D3D11ColorWriteMask
}

/// `D3D11_BLEND_DESC`; WPE fills only RT0 and binds a single render target.
public struct WPEParityBlendState: Sendable, Hashable {
    public var alphaToCoverageEnable: Bool
    public var independentBlendEnable: Bool
    public var renderTarget0: WPEParityRenderTargetBlendDesc
}

/// Material pass `blending` values.
public enum WPEParityBlendMode: UInt8, Sendable, Hashable, CaseIterable {
    case normal = 0
    case translucent = 1
    case additive = 2
    case alphaToCoverage = 3
    case screen = 4
    case multiply = 5
    case subtractive = 6
    case exclusion = 7
    case lighten = 8
    case darken = 9
    case modulate2x = 10
    case negativeTint = 11
    case inverseMultiply = 12
    case modulatedAdditive = 13
    case translucentRGBA = 14
    case alphaOnly = 15
}

/// WPE blend-key flag bits; raw values are the engine's own bits.
public struct WPEParityBlendModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let writeAlpha = WPEParityBlendModifiers(rawValue: 0x10)
    /// Also writes alpha, and blends alpha with MAX over ONE / ONE.
    public static let alphaMax = WPEParityBlendModifiers(rawValue: 0x20)
    public static let max = WPEParityBlendModifiers(rawValue: 0x40)
    public static let min = WPEParityBlendModifiers(rawValue: 0x80)
    public static let premultiplied = WPEParityBlendModifiers(rawValue: 0x100)
    public static let multiply = WPEParityBlendModifiers(rawValue: 0x200)
    public static let writeNothing = WPEParityBlendModifiers(rawValue: 0x800)
}

public extension WPEParityBlendState {
    static func wpe(_ mode: WPEParityBlendMode, modifiers: WPEParityBlendModifiers = []) -> Self {
        var rt = WPEParityRenderTargetBlendDesc(
            blendEnable: true,
            srcBlend: .srcAlpha, destBlend: .invSrcAlpha, blendOp: .add,
            srcBlendAlpha: .srcAlpha, destBlendAlpha: .invSrcAlpha, blendOpAlpha: .add,
            renderTargetWriteMask: .rgb
        )
        switch mode {
        case .normal, .alphaToCoverage, .alphaOnly:
            rt.blendEnable = false
            (rt.srcBlend, rt.destBlend) = (.one, .zero)
            (rt.srcBlendAlpha, rt.destBlendAlpha) = (.one, .zero)
            if mode == .alphaOnly {
                rt.renderTargetWriteMask = .alpha
            }
        case .translucent:
            break
        case .additive:
            (rt.srcBlend, rt.destBlend) = (.srcAlpha, .one)
            rt.destBlendAlpha = .one
        case .screen:
            (rt.srcBlend, rt.destBlend) = (.one, .invSrcColor)
        case .multiply:
            (rt.srcBlend, rt.destBlend) = (.destColor, .invSrcAlpha)
        case .subtractive:
            (rt.srcBlend, rt.destBlend, rt.blendOp) = (.srcAlpha, .one, .revSubtract)
        case .exclusion:
            (rt.srcBlend, rt.destBlend) = (.invDestColor, .invSrcColor)
        case .lighten:
            (rt.srcBlend, rt.destBlend, rt.blendOp) = (.one, .one, .max)
        case .darken:
            (rt.srcBlend, rt.destBlend, rt.blendOp) = (.one, .one, .min)
        case .modulate2x:
            (rt.srcBlend, rt.destBlend) = (.destColor, .srcColor)
        case .negativeTint:
            (rt.srcBlend, rt.destBlend) = (.invDestColor, .invSrcAlpha)
        case .inverseMultiply:
            (rt.srcBlend, rt.destBlend) = (.zero, .invSrcColor)
        case .modulatedAdditive:
            (rt.srcBlend, rt.destBlend) = (.destColor, .one)
        case .translucentRGBA:
            rt.srcBlendAlpha = .one
        }

        if modifiers.contains(.premultiplied) {
            if mode.rawValue < 4 || mode == .alphaOnly {
                (rt.srcBlend, rt.destBlend) = (.one, .invSrcAlpha)
            }
            (rt.srcBlendAlpha, rt.destBlendAlpha) = (.one, .one)
        }
        if !modifiers.isDisjoint(with: [.writeAlpha, .alphaMax]) {
            rt.renderTargetWriteMask = .all
        }
        if modifiers.contains(.alphaMax) {
            rt.blendOpAlpha = .max
            (rt.srcBlendAlpha, rt.destBlendAlpha) = (.one, .one)
        }
        if modifiers.contains(.max) {
            rt.blendOp = .max
            (rt.srcBlendAlpha, rt.destBlendAlpha) = (.one, .one)
        }
        if modifiers.contains(.min) {
            rt.blendOp = .min
            (rt.srcBlendAlpha, rt.destBlendAlpha) = (.one, .one)
        }
        if modifiers.contains(.multiply) {
            rt.srcBlend = .destColor
            (rt.srcBlendAlpha, rt.destBlendAlpha) = (.one, .one)
        }
        if modifiers.contains(.writeNothing) {
            rt.renderTargetWriteMask = []
        }

        return WPEParityBlendState(
            alphaToCoverageEnable: mode == .alphaToCoverage,
            independentBlendEnable: false,
            renderTarget0: rt
        )
    }
}
