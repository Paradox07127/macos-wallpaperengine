import LiveWallpaperCore
import SwiftUI

struct WallpaperControlState: Equatable {
    var displayName: String
    var wallpaperName: String?
    var isPlaying: Bool
    var intendsToPlay: Bool
    var canTogglePlayback: Bool
    var hasPrevious: Bool
    var hasNext: Bool
    var order: PlaybackOrder?
    var muted: Bool?
    var mouseInteraction: Bool?
    var rotation: DateInterval?

    static var sample: WallpaperControlState {
        WallpaperControlState(
            displayName: String(localized: "Display", bundle: .appLanguage),
            wallpaperName: String(localized: "Wallpaper", bundle: .appLanguage),
            isPlaying: true, intendsToPlay: true, canTogglePlayback: true, hasPrevious: true, hasNext: true,
            order: .shuffled, muted: false, mouseInteraction: true, rotation: nil
        )
    }
}

enum WallpaperControlAction {
    case togglePlayback, previous, next, cyclePlaybackOrder, toggleMute, toggleMouseInteraction
    case openSettings(anchor: CGRect)
}

@MainActor
protocol WallpaperControlling: AnyObject {
    func controlState(for displayID: CGDirectDisplayID) -> WallpaperControlState?
    func perform(_ action: WallpaperControlAction, on displayID: CGDirectDisplayID)
}

struct WallpaperControlLink {
    weak var controller: WallpaperControlling?
    let displayID: CGDirectDisplayID
}

enum WallpaperControlOptions {
    enum Face: String, CaseIterable {
        case name, dot
    }

    static let faceKey = "face"

    static func face(_ placement: MonitorWidgetPlacement) -> Face {
        placement.options[faceKey]?.stringValue.flatMap(Face.init(rawValue:)) ?? .name
    }
}

struct WallpaperControlWidgetView: View {
    let context: MonitorWidgetContext

    @Environment(\.monitorWallpaperControl) private var link
    @Environment(\.monitorSuspended) private var suspended
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false
    @State private var hideTask: Task<Void, Never>?

    private var state: WallpaperControlState? {
        guard let link else { return .sample }
        return link.controller?.controlState(for: link.displayID)
    }

    var body: some View {
        GeometryReader { geo in
            let anchor = geo.frame(in: .global)
            Group {
                if let state {
                    switch WallpaperControlOptions.face(context.placement) {
                    case .name: nameFace(state, scale: Design.TypeScale(cellHeight: geo.size.height / 2), anchor: anchor)
                    case .dot: dotFace(state, anchor: anchor)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture { perform(.openSettings(anchor: anchor)) }
        }
        .onChange(of: context.isPointerOver, initial: true) { _, inside in hoverChanged(inside) }
        .allowsHitTesting(!context.isEditing)
        .animation(context.reduceMotion ? nil : .easeOut(duration: 0.2), value: hovering)
    }

    private var plateOpacity: Double {
        if colorSchemeContrast == .increased {
            return reduceTransparency ? 1 : 0.55
        }
        guard hovering else { return 0 }
        return reduceTransparency ? 1 : 0.32
    }

    private func nameFace(_ state: WallpaperControlState, scale: Design.TypeScale, anchor: CGRect) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                controlBar(state, anchor: anchor)
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(hovering)
                VStack(alignment: .leading, spacing: 6) {
                    Text(caption(state))
                        .font(Design.labelFont(size: scale.label))
                        .foregroundStyle(.white.opacity(0.74))
                        .lineLimit(1)
                    Text(state.wallpaperName ?? state.displayName)
                        .font(Design.subFont(size: scale.sub))
                        .foregroundStyle(.white.opacity(0.97))
                        .lineLimit(2)
                    progressLine(state)
                }
                .opacity(state.isPlaying ? 1 : 0.55)
                .shadow(color: .black.opacity(0.55), radius: 9, y: 2)
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                .accessibilityElement(children: .combine)
            }
            .padding(Self.plateInset)
            .background {
                RoundedRectangle(cornerRadius: DesignTokens.Corner.md, style: .continuous)
                    .fill(.black.opacity(plateOpacity))
            }
            .padding(-Self.plateInset)
        }
        .padding(.horizontal, Design.contentInsetH)
        .padding(.vertical, Design.contentInsetV)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    private func dotFace(_ state: WallpaperControlState, anchor: CGRect) -> some View {
        ZStack {
            Circle()
                .fill(.white.opacity(0.35))
                .frame(width: 8, height: 8)
                .opacity(hovering ? 0 : 1)
                .accessibilityLabel(Text("Wallpaper Control"))
            controlBar(state, anchor: anchor)
                .padding(Self.plateInset)
                .background {
                    RoundedRectangle(cornerRadius: DesignTokens.Corner.md, style: .continuous)
                        .fill(.black.opacity(plateOpacity))
                }
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .padding(.horizontal, Design.contentInsetH)
        .padding(.vertical, Design.contentInsetV)
    }

    private func caption(_ state: WallpaperControlState) -> String {
        [state.displayName, state.order.map(Self.orderName)].compactMap(\.self).joined(separator: " · ")
    }

    private func progressLine(_ state: WallpaperControlState) -> some View {
        let fraction: Double = if let rotation = state.rotation, rotation.duration > 0, !suspended {
            min(max(context.now.timeIntervalSince(rotation.start) / rotation.duration, 0), 1)
        } else {
            1
        }
        return GeometryReader { geo in
            Capsule()
                .fill(.white.opacity(0.2))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(state.rotation == nil ? 0.35 : 0.9))
                        .frame(width: geo.size.width * fraction)
                }
        }
        .frame(height: 2)
        .animation(context.reduceMotion || !state.isPlaying ? nil : .linear(duration: 1), value: fraction)
        .accessibilityHidden(true)
    }

    private func controlBar(_ state: WallpaperControlState, anchor: CGRect) -> some View {
        let transport = HStack(spacing: 6) {
            if state.hasPrevious {
                button("backward.end.fill", label: "Previous Wallpaper") { perform(.previous) }
            }
            if state.canTogglePlayback {
                button(state.intendsToPlay ? "pause.fill" : "play.fill", label: state.intendsToPlay ? "Pause" : "Play") {
                    perform(.togglePlayback)
                }
            }
            if state.hasNext {
                button("forward.end.fill", label: "Next Wallpaper") { perform(.next) }
            }
        }
        let toggles = HStack(spacing: 6) {
            if let order = state.order {
                button(Self.orderSymbol(order), label: "Change Playback Order", value: Self.orderName(order)) {
                    perform(.cyclePlaybackOrder)
                }
            }
            if let muted = state.muted {
                button(muted ? "speaker.slash.fill" : "speaker.wave.2.fill", label: "Toggle Mute", isOn: !muted) {
                    perform(.toggleMute)
                }
            }
            if let interaction = state.mouseInteraction {
                button("cursorarrow.rays", label: "Mouse Interaction", isOn: interaction) {
                    perform(.toggleMouseInteraction)
                }
            }
            button("slider.horizontal.3", label: "Settings") { perform(.openSettings(anchor: anchor)) }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { transport; toggles }
            VStack(alignment: .leading, spacing: 6) { transport; toggles }
        }
    }

    private func button(
        _ symbol: String, label: LocalizedStringKey, value: String? = nil, isOn: Bool? = nil,
        action: @escaping () -> Void
    ) -> some View {
        GlassIconButton(symbol, size: .regular, tint: isOn == true ? .accentColor : nil, action: action)
            .accessibilityLabel(Text(label))
            .accessibilityValue(value.map { Text($0) } ?? isOn.map { Text($0 ? "On" : "Off") } ?? Text(verbatim: ""))
            .help(Text(label))
    }

    private static let plateInset: CGFloat = 8

    static func orderSymbol(_ order: PlaybackOrder) -> String {
        switch order {
        case .sequential: "list.number"
        case .shuffled: "shuffle"
        case .manual: "repeat.1"
        }
    }

    static func orderName(_ order: PlaybackOrder) -> String {
        switch order {
        case .sequential: String(localized: "In Order", bundle: .appLanguage)
        case .shuffled: String(localized: "Shuffle", bundle: .appLanguage)
        case .manual: String(localized: "No Automatic Switching", bundle: .appLanguage)
        }
    }

    private func perform(_ action: WallpaperControlAction) {
        guard let link else { return }
        link.controller?.perform(action, on: link.displayID)
    }

    private func hoverChanged(_ inside: Bool) {
        hideTask?.cancel()
        if inside {
            hovering = true
        } else {
            hideTask = Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                hovering = false
            }
        }
    }
}
