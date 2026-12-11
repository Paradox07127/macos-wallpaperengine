import LiveWallpaperCore
import SwiftUI

struct MonitorOverlaySection: View {
    let screen: Screen
    let screenManager: ScreenManager
    let editBoard: @MainActor ((inout MonitorBoardConfiguration) -> Void) -> Void

    private var overlay: MonitorOverlayConfiguration {
        screenManager.monitorOverlay(for: screen)
    }

    var body: some View {
        VStack(spacing: 12) {
            displayCard
            BoardSettingsView(screen: screen, screenManager: screenManager, editBoard: editBoard)
        }
    }

    private var displayCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                layerRow
                Divider()
                MonitorPreviewModeRow()
            }
        }
        .groupBoxStyle(ContainerGroupBoxStyle())
    }

    private var layerRow: some View {
        OverlayLevelRow(
            selection: Binding(
                get: { overlay.level },
                set: { screenManager.setMonitorOverlayLevel($0, for: screen) }
            ),
            isEnabled: overlay.enabled,
            a11yLabel: Text("Overlay layer")
        )
    }
}

/// Desktop / On Top choice shared by the monitor, clock and music overlays.
struct OverlayLevelRow: View {
    let selection: Binding<MonitorOverlayLevel>
    let isEnabled: Bool
    let a11yLabel: Text

    var body: some View {
        SettingRow(
            icon: "square.stack.3d.up",
            iconColor: .blue,
            title: "Layer",
            info: "Desktop: below windows. On Top: above windows."
        ) {
            GlassSegmentedPicker(
                selection: selection,
                values: [.desktop, .front],
                shell: .flat,
                title: { (level: MonitorOverlayLevel) in
                    level == .desktop ? "Desktop" : "On Top"
                }
            )
            .frame(width: 180)
            .disabled(!isEnabled)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(a11yLabel)
        }
    }
}

/// Controls preview contents without changing the desktop overlay.
struct MonitorPreviewModeRow: View {
    @AppStorage(MonitorBoardPreviewMode.defaultsKey, store: .appScoped()) private var mode: MonitorBoardPreviewMode = .snapshot

    var body: some View {
        SettingRow(
            icon: "rectangle.on.rectangle.angled",
            iconColor: .purple,
            title: "Preview Contents"
        ) {
            Picker("", selection: $mode) {
                ForEach(MonitorBoardPreviewMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(Text("Preview Contents"))
        }
    }
}
