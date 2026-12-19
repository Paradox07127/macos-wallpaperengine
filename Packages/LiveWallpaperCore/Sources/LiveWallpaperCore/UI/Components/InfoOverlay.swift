import SwiftUI

public extension View {
    /// Read-only detail presented as a dismissible overlay instead of a modal sheet:
    /// clicking the scrim or pressing Escape closes it.
    ///
    /// `@Environment(\.dismiss)` does nothing useful in this content — outside a real
    /// presentation it closes the window instead — so the closure hands the content an
    /// explicit dismissal to call.
    func infoOverlay<Item: Identifiable>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item, @escaping () -> Void) -> some View
    ) -> some View {
        let dismiss = { item.wrappedValue = nil }
        return modifier(InfoOverlayModifier(
            isShown: item.wrappedValue != nil,
            dismiss: dismiss,
            requestDismiss: dismiss,
            overlayContent: { dismiss in
                if let value = item.wrappedValue {
                    content(value, dismiss)
                }
            }
        ))
    }

    /// Boolean-gated counterpart of `infoOverlay(item:content:)`. `onDismissRequest`: nil = the scrim and
    /// Escape close the overlay; otherwise they only call it and the content calls its dismissal itself.
    func infoOverlay(
        isPresented: Binding<Bool>,
        onDismissRequest: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (@escaping () -> Void) -> some View
    ) -> some View {
        let dismiss = { isPresented.wrappedValue = false }
        return modifier(InfoOverlayModifier(
            isShown: isPresented.wrappedValue,
            dismiss: dismiss,
            requestDismiss: onDismissRequest ?? dismiss,
            overlayContent: content
        ))
    }

    func infoOverlayChromeScrim() -> some View {
        modifier(InfoOverlayChromeScrim())
    }

    func coveredByInfoOverlay() -> some View {
        modifier(InfoOverlayCoveredChrome())
    }
}

extension EnvironmentValues {
    @Entry var infoOverlayCoversChrome = false
}

private struct InfoOverlayCoveredChrome: ViewModifier {
    @Environment(\.infoOverlayCoversChrome) private var covered

    func body(content: Content) -> some View {
        content
            .disabled(covered)
            .accessibilityHidden(covered)
    }
}

/// True while an in-window presentation covers the workspace, suspending its keyboard and swipe commands.
public struct InfoOverlayPresentedKey: PreferenceKey {
    public static let defaultValue = false

    public static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct InfoOverlayScrimKey: PreferenceKey {
    struct Entry {
        let bounds: Anchor<CGRect>
        let requestDismiss: () -> Void
    }

    static var defaultValue: [Entry] { [] }

    static func reduce(value: inout [Entry], nextValue: () -> [Entry]) {
        value += nextValue()
    }
}

private enum InfoOverlayScrim {
    /// Dark needs the heavier value: over a dark window a light scrim barely dims the
    /// white text behind it, which then competes with the card's own text.
    static func color(_ colorScheme: ColorScheme) -> Color {
        Color.black.opacity(colorScheme == .dark ? 0.45 : 0.28)
    }
}

private struct InfoOverlayModifier<OverlayContent: View>: ViewModifier {
    let isShown: Bool
    let dismiss: () -> Void
    let requestDismiss: () -> Void
    @ViewBuilder let overlayContent: (@escaping () -> Void) -> OverlayContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .disabled(isShown)
            .accessibilityHidden(isShown)
            .overlay {
                if isShown {
                    InfoOverlayHost(dismiss: dismiss, requestDismiss: requestDismiss, content: overlayContent)
                        // Opacity only: the scrim spans the window, so scaling the host
                        // would pull its edges inward and reveal the content behind it.
                        .transition(.opacity)
                        .preference(key: InfoOverlayPresentedKey.self, value: true)
                }
            }
            .transformAnchorPreference(key: InfoOverlayScrimKey.self, value: .bounds) { entries, bounds in
                if isShown {
                    entries.append(.init(bounds: bounds, requestDismiss: requestDismiss))
                }
            }
            // `isShown` is already the new value here, so true picks the entrance curve.
            .animation(
                DesignTokens.motion(reduceMotion, isShown
                    ? .easeOut(duration: DesignTokens.Motion.enterDuration)
                    : .easeIn(duration: DesignTokens.Motion.exitDuration)),
                value: isShown
            )
    }
}

private struct InfoOverlayHost<Content: View>: View {
    let dismiss: () -> Void
    /// What the scrim and Escape call.
    let requestDismiss: () -> Void
    @ViewBuilder let content: (@escaping () -> Void) -> Content

    @Environment(\.colorScheme) private var colorScheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DesignTokens.Corner.sheet, style: .continuous)
    }

    var body: some View {
        ZStack {
            // Deliberately inside the safe area: this window draws its content under a
            // transparent titlebar, so a scrim that ignored it would swallow clicks on the
            // close/minimise/zoom buttons. A real sheet leaves the titlebar alone too.
            InfoOverlayScrim.color(colorScheme)
                .contentShape(Rectangle())
                .onTapGesture(perform: requestDismiss)

            content(dismiss)
                // An overlay is proposed the whole window, where a sheet would have sized
                // itself to the content's ideal; without this the card fills the window.
                .fixedSize()
                // One opaque fill under the whole card, not glass: a real sheet is
                // `windowBackgroundColor`, and any content that paints its own background
                // would otherwise leave the footer strip a different shade.
                .background(DesignTokens.Colors.pageBackground)
                .clipShape(shape)
                // A sheet gets AppKit's window shadow for free; an in-window card draws its
                // own or it reads as a flat sticker over the content. A real sheet has no
                // border, so the shadow alone separates the edge.
                .shadow(color: .black.opacity(0.28), radius: 20, y: 10)
                .atlasRole("InfoOverlay")
                // Zero-sized rather than `.hidden()`: a hidden view stops taking key
                // equivalents, and Escape is the half of the contract the scrim can't cover.
                .background {
                    Button(action: requestDismiss) { EmptyView() }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
        }
    }
}

private struct InfoOverlayChromeScrim: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var covered = false

    func body(content: Content) -> some View {
        content
            .environment(\.infoOverlayCoversChrome, covered)
            .onPreferenceChange(InfoOverlayPresentedKey.self) { covered = $0 }
            .overlayPreferenceValue(InfoOverlayScrimKey.self) { entries in
            GeometryReader { proxy in
                if let entry = entries.last {
                    let window = CGRect(origin: .zero, size: proxy.size)
                    let trafficLightsClickThrough = CGRect(
                        x: 0, y: 0,
                        width: DesignTokens.Spacing.lg + DesignTokens.EditDesk.Spacing.trafficLightReserve,
                        height: DesignTokens.EditDesk.Spacing.topBar
                    )
                    let hole = proxy[entry.bounds]
                    let dimmed = Path { $0.addRect(window); $0.addRect(hole) }
                    let hit = hole.intersects(trafficLightsClickThrough) ? dimmed : Path { $0.addPath(dimmed); $0.addRect(trafficLightsClickThrough) }
                    dimmed
                        .fill(InfoOverlayScrim.color(colorScheme), style: FillStyle(eoFill: true))
                        .contentShape(hit, eoFill: true)
                        .onTapGesture(perform: entry.requestDismiss)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .ignoresSafeArea()
            .animation(
                DesignTokens.motion(reduceMotion, entries.isEmpty
                    ? .easeIn(duration: DesignTokens.Motion.exitDuration)
                    : .easeOut(duration: DesignTokens.Motion.enterDuration)),
                value: entries.isEmpty
            )
        }
    }
}
