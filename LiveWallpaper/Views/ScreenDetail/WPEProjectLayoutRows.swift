#if !LITE_BUILD
import AppKit
import LiveWallpaperCore
import SwiftUI

struct WPEProjectLayoutRow: View {
    let property: WallpaperEngineProjectPropertySchema.Property
    let text: String

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .wpeConfirmedLinks()
    }

    @ViewBuilder
    private var content: some View {
        switch property.type {
        case .title:
            Text(WPEPropertyMarkdown.attributedString(text))
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(DesignTokens.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 2)
                .accessibilityAddTraits(.isHeader)
        case .text:
            if let alert = property.alertStyle {
                InlineNoticeBanner(
                    tint: alert.tint,
                    symbol: alert.symbol,
                    title: Text(WPEPropertyMarkdown.attributedString(text))
                )
                .padding(.vertical, DesignTokens.Spacing.xs)
            } else {
                WPEProjectTextBlock(text: text, isHeader: false)
            }
        case .image:
            if let image = property.image {
                WPEProjectLayoutImage(image: image)
            }
        case .divider:
            if let divider = property.divider {
                WPEProjectDividerView(divider: divider)
            } else {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    if !text.isEmpty {
                        Text(WPEPropertyMarkdown.attributedString(text))
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                }
                .padding(.vertical, DesignTokens.Spacing.xs)
            }
        default:
            EmptyView()
        }
    }
}

private extension WallpaperEngineProjectPropertySchema.AlertStyle {
    var tint: Color {
        switch self {
        case .success: DesignTokens.Colors.Status.active
        case .info: DesignTokens.Colors.Status.info
        case .warning: DesignTokens.Colors.Status.warning
        case .danger: DesignTokens.Colors.Status.danger
        }
    }

    var symbol: String {
        switch self {
        case .success: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .danger: "xmark.octagon.fill"
        }
    }
}

private struct WPEProjectLayoutImage: View {
    let image: WallpaperEngineProjectPropertySchema.LayoutImage
    @Environment(\.openURL) private var openURL
    @State private var decoded: NSImage?
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 0) {
            if let decoded {
                if let link = image.link {
                    Button { openURL(link) } label: { picture(decoded) }
                        .buttonStyle(.plain)
                        .opacity(isHovered ? DesignTokens.Opacity.restingSegment : 1)
                        .onHover { isHovered = $0 }
                        .help(Text(verbatim: link.absoluteString))
                        .accessibilityLabel(Text(verbatim: link.absoluteString))
                        .accessibilityAddTraits(.isLink)
                } else {
                    picture(decoded)
                        .accessibilityHidden(true)
                }
            }
        }
        .task(id: image.data) {
            decoded = image.data.flatMap(NSImage.init(data:))
        }
    }

    private func picture(_ nsImage: NSImage) -> some View {
        Image(nsImage: nsImage)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: image.fitsWidth ? .infinity : nsImage.size.width)
            .frame(maxWidth: .infinity)
            .padding(.vertical, DesignTokens.Spacing.xs)
    }
}

struct WPEProjectDividerView: View {
    let divider: WallpaperEngineProjectPropertySchema.LayoutDivider
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let height: CGFloat = 12

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || [.fade, .groove, .notch, .dots, .hatch].contains(divider.style))) { timeline in
            Canvas { context, size in
                draw(in: &context, size: size, time: reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate)
            }
        }
        .hueRotation(.degrees(divider.hueRotation))
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.Spacing.xs)
        .accessibilityHidden(true)
    }

    private var accent: Color {
        guard divider.accent.count == 3 else { return DesignTokens.Colors.textSecondary }
        return Color(red: divider.accent[0], green: divider.accent[1], blue: divider.accent[2])
    }

    private var hueColor: Color {
        Color(hue: divider.style.defaultHue ?? 0, saturation: 0.65, brightness: 0.95)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time t: Double) {
        let width = size.width
        let mid = size.height / 2
        let neutral = DesignTokens.Colors.textSecondary
        func line(_ shading: GraphicsContext.Shading, from x0: CGFloat = 0, to x1: CGFloat? = nil, y: CGFloat? = nil, lineWidth: CGFloat = 1) {
            var path = Path()
            path.move(to: CGPoint(x: x0, y: y ?? mid))
            path.addLine(to: CGPoint(x: x1 ?? width, y: y ?? mid))
            context.stroke(path, with: shading, lineWidth: lineWidth)
        }
        func gradient(_ colors: [Color], startX: CGFloat = 0, endX: CGFloat? = nil) -> GraphicsContext.Shading {
            .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: startX, y: mid), endPoint: CGPoint(x: endX ?? width, y: mid))
        }
        func wave(amplitude: CGFloat, wavelength: CGFloat, phase: Double) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: 0, y: mid + amplitude * sin(phase)))
            for x in stride(from: CGFloat(2), through: width, by: 2) {
                path.addLine(to: CGPoint(x: x, y: mid + amplitude * sin(Double(x / wavelength) * 2 * .pi + phase)))
            }
            return path
        }
        func dashes(length: CGFloat, gap: CGFloat, offset: CGFloat, y: CGFloat, shading: GraphicsContext.Shading) {
            var path = Path()
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: width, y: y))
            context.stroke(path, with: shading, style: StrokeStyle(lineWidth: 1.5, dash: [length, gap], dashPhase: offset))
        }

        switch divider.style {
        case .fade:
            line(gradient([.clear, neutral, .clear]))
        case .groove:
            line(.color(DesignTokens.Colors.separator), y: mid - 0.5)
            line(.color(neutral.opacity(0.35)), y: mid + 0.5)
        case .notch:
            line(gradient([.clear, neutral]), to: width / 2 - 8)
            line(gradient([neutral, .clear], startX: width / 2 + 8), from: width / 2 + 8)
            var diamond = Path()
            diamond.move(to: CGPoint(x: width / 2, y: mid - 3))
            diamond.addLine(to: CGPoint(x: width / 2 + 3, y: mid))
            diamond.addLine(to: CGPoint(x: width / 2, y: mid + 3))
            diamond.addLine(to: CGPoint(x: width / 2 - 3, y: mid))
            diamond.closeSubpath()
            context.fill(diamond, with: .color(neutral))
        case .dots:
            for x in stride(from: CGFloat(3), to: width, by: 6) {
                context.fill(Path(ellipseIn: CGRect(x: x - 1.2, y: mid - 1.2, width: 2.4, height: 2.4)), with: .color(neutral))
            }
        case .hatch:
            var path = Path()
            for x in stride(from: CGFloat(0), to: width, by: 4) {
                path.move(to: CGPoint(x: x, y: mid + 2.5))
                path.addLine(to: CGPoint(x: x + 3, y: mid - 2.5))
            }
            context.stroke(path, with: .color(neutral.opacity(0.7)), lineWidth: 1)
        case .flow:
            let head = CGFloat((t / 3).truncatingRemainder(dividingBy: 1)) * width * 1.5 - width * 0.25
            line(.color(neutral.opacity(0.35)))
            line(gradient([.clear, neutral, .clear], startX: head - width * 0.25, endX: head + width * 0.25), lineWidth: 1.5)
        case .shimmer:
            let head = CGFloat((t / 2.5).truncatingRemainder(dividingBy: 1)) * width * 1.4 - width * 0.2
            line(.color(accent), lineWidth: 1.5)
            line(gradient([.clear, .white.opacity(0.9), .clear], startX: head - 24, endX: head + 24), lineWidth: 1.5)
        case .ants:
            dashes(length: 4, gap: 4, offset: -CGFloat(t * 12), y: mid, shading: .color(neutral))
        case .pulse:
            let level = 0.35 + 0.65 * (0.5 + 0.5 * sin(t * .pi))
            line(gradient([.clear, accent.opacity(level), .clear]), lineWidth: 2)
        case .wave:
            context.stroke(wave(amplitude: 3, wavelength: 24, phase: t * 2), with: .color(hueColor), lineWidth: 1.5)
        case .sonar:
            context.fill(Path(ellipseIn: CGRect(x: width / 2 - 2, y: mid - 2, width: 4, height: 4)), with: .color(neutral))
            for ring in 0 ..< 3 {
                let progress = CGFloat(((t / 2) + Double(ring) / 3).truncatingRemainder(dividingBy: 1))
                let reach = progress * width / 2
                let shading = GraphicsContext.Shading.color(neutral.opacity(Double(1 - progress)))
                line(shading, from: width / 2 + reach - 6, to: width / 2 + reach)
                line(shading, from: width / 2 - reach, to: width / 2 - reach + 6)
            }
        case .stream:
            dashes(length: 14, gap: 6, offset: -CGFloat(t * 30), y: mid, shading: .color(neutral.opacity(0.8)))
            dashes(length: 3, gap: 17, offset: -CGFloat(t * 30) - 16, y: mid, shading: .color(neutral))
        case .warp:
            var band = Path()
            band.move(to: CGPoint(x: 0, y: mid))
            for x in stride(from: CGFloat(0), through: width, by: 2) {
                let swell = 1 + 2.5 * (0.5 + 0.5 * sin(Double(x / width) * 2 * .pi * 2 - t * 2))
                band.addLine(to: CGPoint(x: x, y: mid - swell))
            }
            for x in stride(from: width, through: 0, by: -2) {
                let swell = 1 + 2.5 * (0.5 + 0.5 * sin(Double(x / width) * 2 * .pi * 2 - t * 2))
                band.addLine(to: CGPoint(x: x, y: mid + swell))
            }
            band.closeSubpath()
            context.fill(band, with: gradient([.clear, hueColor, .clear]))
        case .longhue:
            let shift = (t / 12).truncatingRemainder(dividingBy: 1)
            line(gradient(stride(from: 0.0, through: 1.0, by: 1.0 / 6).map {
                Color(hue: ($0 + shift).truncatingRemainder(dividingBy: 1), saturation: 0.65, brightness: 0.95)
            }), lineWidth: 2)
        case .blendshift:
            let swing = 0.5 + 0.5 * sin(t * 1.2)
            line(gradient([hueColor, hueColor.opacity(0.25), hueColor], startX: -width * swing, endX: width * (2 - swing)), lineWidth: 2)
        case .multiply:
            let offset = CGFloat((t / 4).truncatingRemainder(dividingBy: 1)) * width
            line(gradient([hueColor, .clear, hueColor, .clear, hueColor], startX: offset - width, endX: offset + width), lineWidth: 2)
            context.blendMode = .multiply
            line(gradient([hueColor, .clear, hueColor, .clear, hueColor], startX: -offset, endX: 2 * width - offset), lineWidth: 2)
        case .clusterslide:
            line(.color(hueColor.opacity(0.25)))
            for cluster in 0 ..< 3 {
                let base = CGFloat((t / 4 + Double(cluster) / 3).truncatingRemainder(dividingBy: 1)) * (width + 30) - 15
                for dot in 0 ..< 3 {
                    let x = base + CGFloat(dot) * 5
                    context.fill(Path(ellipseIn: CGRect(x: x - 1.5, y: mid - 1.5, width: 3, height: 3)), with: .color(hueColor))
                }
            }
        case .ripple:
            var path = Path()
            path.move(to: CGPoint(x: 0, y: mid))
            for x in stride(from: CGFloat(0), through: width, by: 2) {
                let distance = abs(x - width / 2)
                let decay = max(0, 1 - Double(distance / (width / 2)))
                path.addLine(to: CGPoint(x: x, y: mid + 3.5 * decay * sin(Double(distance) / 6 - t * 4)))
            }
            context.stroke(path, with: .color(hueColor), lineWidth: 1.5)
        case .spread:
            let reach = CGFloat(0.5 - 0.5 * cos((t / 2.5).truncatingRemainder(dividingBy: 1) * 2 * .pi)) * width / 2
            line(gradient([.clear, hueColor, .clear], startX: width / 2 - reach, endX: width / 2 + reach),
                 from: width / 2 - reach, to: width / 2 + reach, lineWidth: 2)
        case .phase:
            context.stroke(wave(amplitude: 3, wavelength: 40, phase: t * 1.5), with: .color(accent), lineWidth: 1.2)
            context.stroke(wave(amplitude: 3, wavelength: 40, phase: t * 1.5 + .pi), with: .color(accent.opacity(0.55)), lineWidth: 1.2)
        case .harmonicdrift:
            var path = Path()
            path.move(to: CGPoint(x: 0, y: mid))
            for x in stride(from: CGFloat(0), through: width, by: 2) {
                let u = Double(x / 30)
                path.addLine(to: CGPoint(x: x, y: mid + 2.2 * sin(u * 2 * .pi + t) + 1.3 * sin(u * 4 * .pi - t * 1.7)))
            }
            context.stroke(path, with: .color(accent), lineWidth: 1.2)
        case .counter:
            dashes(length: 8, gap: 6, offset: -CGFloat(t * 16), y: mid - 1.5, shading: .color(accent))
            dashes(length: 8, gap: 6, offset: CGFloat(t * 16), y: mid + 1.5, shading: .color(accent.opacity(0.6)))
        }
    }
}

private struct WPEConfirmedLinks: ViewModifier {
    @State private var pendingLink: URL?

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                pendingLink = url
                return .handled
            })
            .alert(
                "Open Link?",
                isPresented: Binding(get: { pendingLink != nil }, set: { if !$0 { pendingLink = nil } }),
                presenting: pendingLink
            ) { url in
                Button("Open") { NSWorkspace.shared.open(url) }
                Button("Cancel", role: .cancel) {}
            } message: { url in
                Text(verbatim: url.absoluteString)
            }
    }
}

extension View {
    func wpeConfirmedLinks() -> some View {
        modifier(WPEConfirmedLinks())
    }
}
#endif
