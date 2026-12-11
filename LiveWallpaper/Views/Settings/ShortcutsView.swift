import AppKit
import Carbon.HIToolbox
import LiveWallpaperCore
import SwiftUI

struct ShortcutsView: View {
    @State private var bindings: [GlobalShortcutAction.RawAction: GlobalShortcutBinding?] = [:]
    @State private var rejectionMessage: String?
    @State private var globalShortcutsEnabled: Bool
    @State private var layoutRevision = 0
    @Binding private var pendingSearchAnchor: SettingsSearchAnchor?
    private let registrationStatus = GlobalShortcutRegistrationStatus.shared

    init(pendingSearchAnchor: Binding<SettingsSearchAnchor?> = .constant(nil)) {
        let settings = SettingsManager.shared.loadGlobalSettings()
        _bindings = State(initialValue: settings.globalShortcuts)
        _globalShortcutsEnabled = State(initialValue: settings.globalShortcutsEnabled)
        _pendingSearchAnchor = pendingSearchAnchor
    }

    var body: some View {
        Form {
            masterEnableSection

            Section {
                ForEach(GlobalShortcutAction.allCases) { action in
                    ShortcutRow(
                        action: action,
                        binding: bindingFor(action),
                        layoutRevision: layoutRevision,
                        isEnabled: globalShortcutsEnabled,
                        registrationFailed: globalShortcutsEnabled && registrationFailed(action),
                        onCapture: { newBinding in updateBinding(newBinding, for: action) },
                        onClear: { updateBinding(nil, for: action) },
                        onReset: { resetToDefault(action) }
                    )
                }
                if let rejectionMessage {
                    Text(verbatim: rejectionMessage)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Colors.Status.danger)
                        .accessibilityLabel(Text("Shortcut rejected: \(rejectionMessage)"))
                }
            } header: {
                SettingsSearchSectionHeader("Global Shortcuts", anchor: .shortcutsGlobal)
            }
            .disabled(!globalShortcutsEnabled)
        }
        .settingsFormChrome(minWidth: 500, minHeight: 400)
        .settingsSearchAnchorScroller(page: .shortcuts, pendingSearchAnchor: $pendingSearchAnchor)
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        )) { _ in
            layoutRevision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .globalShortcutsDidChange)) { _ in
            let latest = SettingsManager.shared.loadGlobalSettings()
            var didResync = false
            if globalShortcutsEnabled != latest.globalShortcutsEnabled {
                globalShortcutsEnabled = latest.globalShortcutsEnabled
                didResync = true
            }
            if bindings != latest.globalShortcuts {
                bindings = latest.globalShortcuts
                didResync = true
            }
            if didResync {
                rejectionMessage = nil
            }
        }
    }

    private var masterEnableSection: some View {
        Section {
            SettingRow(
                icon: "command",
                iconColor: .blue,
                title: "Enable Global Shortcuts",
                info: "Bindings are kept while off. Shortcuts require a modifier key and must not conflict with other shortcuts."
            ) {
                Toggle("", isOn: masterEnableBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel(Text("Enable Global Shortcuts"))
                    .accessibilityHint(Text("Master switch for every global shortcut. Bindings are preserved while off."))
            }
        } header: {
            SettingsSearchSectionHeader("Shortcuts", anchor: .shortcutsMaster)
        }
    }

    /// Persist only when the master switch changes.
    private var masterEnableBinding: Binding<Bool> {
        Binding(
            get: { globalShortcutsEnabled },
            set: { newValue in
                guard globalShortcutsEnabled != newValue else { return }
                globalShortcutsEnabled = newValue
                rejectionMessage = nil
                persistSettings()
            }
        )
    }

    private func bindingFor(_ action: GlobalShortcutAction) -> GlobalShortcutBinding? {
        ShortcutBindingTable(overrides: bindings).binding(for: action)
    }

    private func registrationFailed(_ action: GlobalShortcutAction) -> Bool {
        guard case .failed = registrationStatus.states[action] else {
            return false
        }
        return true
    }

    private func updateBinding(_ newBinding: GlobalShortcutBinding?, for action: GlobalShortcutAction) {
        guard globalShortcutsEnabled else { return }
        var table = ShortcutBindingTable(overrides: bindings)
        let outcome = table.assign(newBinding, to: action)
        commit(outcome, table)
    }

    private func resetToDefault(_ action: GlobalShortcutAction) {
        var table = ShortcutBindingTable(overrides: bindings)
        let outcome = table.resetToDefault(action)
        commit(outcome, table)
    }

    private func commit(_ outcome: ShortcutBindingTable.Outcome, _ table: ShortcutBindingTable) {
        switch outcome {
        case .applied:
            rejectionMessage = nil
            bindings = table.overrides
            persistSettings()
        case .missingModifier:
            rejectionMessage = String(
                localized: "Include a modifier key (⌃ ⌥ ⇧ ⌘).",
                bundle: .appLanguage
            )
            NSSound.beep()
        case let .duplicate(binding, other):
            let shown = binding.displayString(layoutCharacter: KeyboardLayoutCharacter.character)
            rejectionMessage = String(
                localized: "\(shown) is already used by \(other.displayName).",
                bundle: .appLanguage
            )
            NSSound.beep()
        }
    }

    private func persistSettings() {
        GlobalSettingsCommit.apply(
            GlobalSettingsCommit.ShortcutsPageFields(
                globalShortcutsEnabled: globalShortcutsEnabled,
                globalShortcuts: bindings
            )
        )
    }

}

/// A stored nil means the user cleared the action; a missing key means its default applies.
struct ShortcutBindingTable: Equatable {
    enum Outcome: Equatable {
        case applied
        case missingModifier
        case duplicate(GlobalShortcutBinding, usedBy: GlobalShortcutAction)
    }

    private(set) var overrides: [GlobalShortcutAction.RawAction: GlobalShortcutBinding?]

    func binding(for action: GlobalShortcutAction) -> GlobalShortcutBinding? {
        if overrides.keys.contains(action.rawAction) {
            return overrides[action.rawAction] ?? nil
        }
        return GlobalShortcutAction.defaultBinding(for: action)
    }

    /// nil clears the action. The table changes only when the outcome is `.applied`.
    mutating func assign(_ binding: GlobalShortcutBinding?, to action: GlobalShortcutAction) -> Outcome {
        if let binding, let rejection = rejection(of: binding, for: action) {
            return rejection
        }
        overrides[action.rawAction] = .some(binding)
        return .applied
    }

    mutating func resetToDefault(_ action: GlobalShortcutAction) -> Outcome {
        if let binding = GlobalShortcutAction.defaultBinding(for: action),
           let rejection = rejection(of: binding, for: action) {
            return rejection
        }
        overrides.removeValue(forKey: action.rawAction)
        return .applied
    }

    private func rejection(of binding: GlobalShortcutBinding, for action: GlobalShortcutAction) -> Outcome? {
        guard !binding.modifiers.isEmpty else { return .missingModifier }
        let owner = GlobalShortcutAction.allCases.first { $0 != action && self.binding(for: $0) == binding }
        return owner.map { .duplicate(binding, usedBy: $0) }
    }
}

private struct ShortcutRow: View {
    let action: GlobalShortcutAction
    let binding: GlobalShortcutBinding?
    /// Unread by the body: a new value makes SwiftUI recompute the key name for the current keyboard layout.
    let layoutRevision: Int
    let isEnabled: Bool
    let registrationFailed: Bool
    let onCapture: (GlobalShortcutBinding) -> Void
    let onClear: () -> Void
    let onReset: () -> Void

    @State private var isCapturing = false

    var body: some View {
        SettingRow(
            icon: action.iconName,
            iconColor: action.iconColor,
            title: action.displayNameKey,
            titleBadge: registrationFailed ? SettingRowTitleBadge(
                systemImage: "exclamationmark.triangle.fill",
                tint: DesignTokens.Colors.Status.warning,
                accessibilityLabel: Text("Shortcut not active")
            ) : nil,
            subtitle: registrationFailed
                ? "This shortcut isn't active. Another app or macOS may already be using it."
                : nil,
            info: scopeInfo
        ) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                ShortcutCaptureField(
                    binding: binding,
                    layoutRevision: layoutRevision,
                    isCapturing: $isCapturing,
                    onCapture: onCapture
                )
                .fixedSize()
                .disabled(!isEnabled)
                .opacity(isEnabled ? 1 : DesignTokens.Opacity.disabledContent)
                .onChange(of: isEnabled) { _, enabled in
                    if !enabled {
                        isCapturing = false
                    }
                }

                Menu {
                    Button("Clear", role: .destructive) { onClear() }
                    Button("Reset to Default", role: .destructive) { onReset() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(!isEnabled)
                .opacity(isEnabled ? 1 : DesignTokens.Opacity.disabledContent)
                .accessibilityLabel(Text("More options for \(action.displayName)", comment: "Shortcut row menu a11y label. The placeholder is the shortcut action name."))
            }
        }
        #if LITE_BUILD
        .accessibilityHint(Text(action.displayDescriptionKey(sceneCapable: false)))
        #else
        .accessibilityHint(Text(action.displayDescriptionKey))
        #endif
    }

    private var scopeInfo: String.LocalizationValue? {
        switch action {
        case .nextWallpaper, .previousWallpaper:
            "Targets the playlist on the display under the pointer."
        #if LITE_BUILD
        case .toggleMute:
            "Applies to video wallpapers."
        case .toggleMouseInteraction:
            "Controls mouse interaction on web pages."
        #else
        case .toggleMute:
            "Applies to video and scene wallpapers."
        case .toggleMouseInteraction:
            "Controls cursor tracking in scenes and mouse interaction on web pages."
        #endif
        default:
            nil
        }
    }
}

private extension GlobalShortcutAction {
    var iconName: String {
        switch self {
        case .togglePlayback: "playpause.fill"
        case .nextWallpaper: "forward.fill"
        case .previousWallpaper: "backward.fill"
        case .toggleMute: "speaker.slash.fill"
        case .toggleMouseInteraction: "cursorarrow.rays"
        case .toggleWallpapers: "macwindow"
        case .reloadWallpapers: "arrow.clockwise"
        case .openSettings: "gearshape"
        }
    }

    var iconColor: Color {
        switch self {
        case .togglePlayback: DesignTokens.Colors.SettingsIcon.playback
        case .nextWallpaper, .previousWallpaper: DesignTokens.Colors.SettingsIcon.wallpaperNavigation
        case .toggleMute: DesignTokens.Colors.SettingsIcon.mute
        case .toggleMouseInteraction: DesignTokens.Colors.SettingsIcon.mouseInteraction
        case .toggleWallpapers: DesignTokens.Colors.SettingsIcon.wallpaperVisibility
        case .reloadWallpapers: DesignTokens.Colors.SettingsIcon.reload
        case .openSettings: DesignTokens.Colors.SettingsIcon.openSettings
        }
    }
}

private struct ShortcutCaptureField: View {
    let binding: GlobalShortcutBinding?
    let layoutRevision: Int
    @Binding var isCapturing: Bool
    let onCapture: (GlobalShortcutBinding) -> Void

    var body: some View {
        Button(action: { isCapturing.toggle() }) {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                if isCapturing {
                    Text("Press keys… Esc to cancel")
                        .foregroundStyle(.secondary)
                        .italic()
                } else if let binding {
                    ShortcutKeyLabel(binding: binding, layoutRevision: layoutRevision)
                } else {
                    Text("None")
                        .foregroundStyle(.tertiary)
                }
            }
            .font(DesignTokens.Typography.body)
            .padding(.horizontal, DesignTokens.Spacing.md)
            .frame(minWidth: 56, minHeight: DesignTokens.LibraryFilterBar.controlHeight)
            .background(
                Capsule()
                    .fill(isCapturing ? Color.accentColor.opacity(DesignTokens.Opacity.activeFill) : DesignTokens.Colors.textPrimary.opacity(DesignTokens.Opacity.hoverFill))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isCapturing ? Color.accentColor : .clear,
                        lineWidth: 1.5
                    )
            )
        }
        .buttonStyle(.plain)
        .background(KeyCaptureMonitor(isActive: $isCapturing) { binding in
            onCapture(binding)
        })
        .accessibilityLabel(isCapturing
            ? Text("Press keys to set shortcut")
            : shortcutAccessibilityLabel)
        .accessibilityHint(isCapturing
            ? Text("Listening for the next key combination")
            : Text("Click to record a new keyboard shortcut"))
    }

    private var shortcutAccessibilityLabel: Text {
        if let binding {
            return Text(verbatim: binding.displayString(layoutCharacter: KeyboardLayoutCharacter.character))
        }
        return Text("No shortcut set")
    }
}

struct ShortcutKeyLabel: View {
    let binding: GlobalShortcutBinding
    let layoutRevision: Int

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.xxs) {
            ForEach(modifierSymbols, id: \.self) { symbol in
                Image(systemName: symbol)
            }
            if let keySymbol = Self.keySymbol(for: binding.keyCode) {
                Image(systemName: keySymbol)
            } else {
                Text(verbatim: Self.keyText(for: binding.keyCode))
            }
        }
        .font(DesignTokens.Typography.body)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: binding.displayString(layoutCharacter: KeyboardLayoutCharacter.character)))
    }

    private var modifierSymbols: [String] {
        [
            (GlobalShortcutBinding.ModifierSet.control, "control"),
            (.option, "option"),
            (.shift, "shift"),
            (.command, "command"),
        ].compactMap { binding.modifiers.contains($0.0) ? $0.1 : nil }
    }

    /// Keypad Enter (76) registers apart from Return (36), so it needs a face of its own; SF Symbols has no Enter glyph.
    static func keyText(for keyCode: UInt32) -> String {
        keyText(for: keyCode, layoutCharacter: KeyboardLayoutCharacter.character)
    }

    static func keyText(for keyCode: UInt32, layoutCharacter: (UInt32) -> String?) -> String {
        keyCode == 76 ? "\u{2324}" : GlobalShortcutBinding.keyName(for: keyCode, layoutCharacter: layoutCharacter)
    }

    /// SF Symbol name; nil falls back to `keyText(for:)`.
    static func keySymbol(for keyCode: UInt32) -> String? {
        switch keyCode {
        case 36: "return"
        case 48: "arrow.right.to.line"
        case 49: "space"
        case 51: "delete.left"
        case 53: "escape"
        case 115: "arrow.up.to.line"
        case 116: "arrow.up.doc"
        case 117: "delete.right"
        case 119: "arrow.down.to.line"
        case 121: "arrow.down.doc"
        case 123: "arrow.left"
        case 124: "arrow.right"
        case 125: "arrow.down"
        case 126: "arrow.up"
        default: nil
        }
    }
}

#Preview("macOS shortcut capsules") {
    HStack(spacing: DesignTokens.Spacing.md) {
        ForEach([UInt32(45), 49, 36], id: \.self) { key in
            ShortcutCaptureField(
                binding: GlobalShortcutBinding(keyCode: key, modifiers: [.option, .command]),
                layoutRevision: 0, isCapturing: .constant(false), onCapture: { _ in }
            )
        }
    }
    .padding(DesignTokens.Spacing.xl)
    .background(DesignTokens.Colors.surfaceRaised)
}

private struct KeyCaptureMonitor: NSViewRepresentable {
    @Binding var isActive: Bool
    let onCapture: (GlobalShortcutBinding) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture)
    }

    func makeNSView(context _: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_: NSView, context: Context) {
        if isActive {
            context.coordinator.startMonitoring(deactivate: { isActive = false })
        } else {
            context.coordinator.stopMonitoring()
        }
    }

    static func dismantleNSView(_: NSView, coordinator: Coordinator) {
        coordinator.stopMonitoring()
    }

    @MainActor
    final class Coordinator {
        let onCapture: (GlobalShortcutBinding) -> Void
        /// deinit runs nonisolated even on a @MainActor class, and must remove the monitor synchronously there.
        /// Written only on the main actor; `deinit` reads it after the last reference is gone.
        private nonisolated(unsafe) var localMonitor: Any?

        init(onCapture: @escaping (GlobalShortcutBinding) -> Void) {
            self.onCapture = onCapture
        }

        deinit {
            if let monitor = localMonitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        func startMonitoring(deactivate: @escaping () -> Void) {
            stopMonitoring()
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 53 {
                    stopMonitoring()
                    deactivate()
                    return nil
                }
                let keyCode = UInt32(event.keyCode)
                let modifiers = modifierSet(from: event.modifierFlags)
                let binding = GlobalShortcutBinding(keyCode: keyCode, modifiers: modifiers)
                stopMonitoring()
                onCapture(binding)
                deactivate()
                return nil
            }
        }

        func stopMonitoring() {
            if let monitor = localMonitor {
                NSEvent.removeMonitor(monitor)
                localMonitor = nil
            }
        }

        private func modifierSet(from flags: NSEvent.ModifierFlags) -> GlobalShortcutBinding.ModifierSet {
            var set: GlobalShortcutBinding.ModifierSet = []
            if flags.contains(.command) {
                set.insert(.command)
            }
            if flags.contains(.option) {
                set.insert(.option)
            }
            if flags.contains(.control) {
                set.insert(.control)
            }
            if flags.contains(.shift) {
                set.insert(.shift)
            }
            return set
        }
    }
}
