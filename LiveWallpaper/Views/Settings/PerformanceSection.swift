import LiveWallpaperCore
import SwiftUI

@MainActor
enum CoveredPauseToggle {
    static func binding(
        fullScreen: Binding<Bool>,
        windowOcclusion: Binding<Bool>,
        commit: @escaping () -> Void
    ) -> Binding<Bool> {
        Binding(
            get: { fullScreen.wrappedValue && windowOcclusion.wrappedValue },
            set: { isOn in
                fullScreen.wrappedValue = isOn
                windowOcclusion.wrappedValue = isOn
                commit()
            }
        )
    }
}

@MainActor
enum VideoPreloadToggle {
    static var lastEnabledBytes = GlobalSettings.defaultVideoCacheBytes

    static func binding(bytesPerScreen: Binding<Int>, commit: @escaping () -> Void) -> Binding<Bool> {
        Binding(
            get: { bytesPerScreen.wrappedValue > 0 },
            set: { isOn in
                if isOn {
                    bytesPerScreen.wrappedValue = lastEnabledBytes
                } else {
                    lastEnabledBytes = bytesPerScreen.wrappedValue
                    bytesPerScreen.wrappedValue = 0
                }
                commit()
            }
        )
    }
}

extension GeneralSettingsView {
    @ViewBuilder
    var performanceSection: some View {
        Section {
            SettingRow(icon: "macwindow", iconColor: .purple, title: "Pause when covered by windows") {
                Toggle("", isOn: CoveredPauseToggle.binding(
                    fullScreen: $pauseOnFullScreen,
                    windowOcclusion: $pauseOnWindowOcclusion,
                    commit: updateGlobalSettings
                ).animation(reduceMotion ? DesignTokens.Motion.reducedMotionFade : DesignTokens.Motion.disclosure))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(Text("Pause when covered by windows"))
            }

            if pauseOnFullScreen, pauseOnWindowOcclusion {
                SettingRow(icon: "rectangle.dashed", iconColor: .purple, title: "Covered area") {
                    CoalescedSlider(
                        value: windowOcclusionPauseFraction,
                        in: 0.5 ... 1.0,
                        step: 0.05,
                        owner: "windowOcclusionPauseFraction",
                        sizing: .fixed(DesignTokens.Settings.sliderWidth),
                        accessibilityLabel: Text("Covered area"),
                        accessibilityValue: { Text("\(Int(($0 * 100).rounded())) percent") },
                        write: { newValue in
                            windowOcclusionPauseFraction = newValue
                            updateGlobalSettings()
                        },
                        readout: { live in
                            Text(verbatim: "\(Int((live * 100).rounded()))%")
                        }
                    )
                }
                .foldTransition()
            }

            SettingRow(
                icon: "battery.25",
                iconColor: .green,
                title: "Pause in Low Power Mode"
            ) {
                Toggle("", isOn: $pauseInLowPowerMode)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: pauseInLowPowerMode) { _, _ in updateGlobalSettings() }
                    .accessibilityLabel(Text("Pause in Low Power Mode"))
            }

            SettingRow(icon: "bolt.circle.fill", iconColor: .yellow, title: "Pause on battery") {
                Toggle("", isOn: $globalPauseOnBattery)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: globalPauseOnBattery) { _, _ in updateGlobalSettings() }
                    .accessibilityLabel(Text("Pause on battery"))
            }

            SettingRow(
                icon: "hand.raised",
                iconColor: .blue,
                title: "Application Pause Rules",
                subtitle: appExceptionsSubtitle,
                info: "Rules apply to all displays."
            ) {
                Button("Edit") { showAppExceptions = true }
                    .fixedSize()
                    .accessibilityLabel(Text("Edit application exceptions"))
            }

            SettingRow(
                icon: "memorychip",
                iconColor: .pink,
                title: "Video preload (RAM)",
                info: "Uses memory per display to reduce disk reads. When off, videos stream from disk."
            ) {
                Toggle("", isOn: VideoPreloadToggle.binding(
                    bytesPerScreen: $videoCacheMaxBytesPerScreen,
                    commit: updateGlobalSettings
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(Text("Video preload (RAM)"))
            }
        } header: {
            SettingsSearchSectionHeader("Performance & Battery", anchor: .performancePause)
        }

        #if !LITE_BUILD
        // Every row here is scene-only, so the whole section compiles out of Lite
        // rather than leaving a header with nothing under it.
        Section {
            SettingRow(
                icon: "gauge.with.dots.needle.33percent",
                iconColor: .teal,
                title: "Adaptive frame rate",
                info: "Uses about half the scene frame rate when windows cover half the display or the Mac is on battery."
            ) {
                Toggle("", isOn: $adaptiveFrameRateEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: adaptiveFrameRateEnabled) { _, _ in updateGlobalSettings() }
                    .accessibilityLabel(Text("Adaptive frame rate"))
                    .accessibilityHint(Text("Scene wallpapers only: reduces frame rate when covered or on battery."))
            }

            if WPEMetalFXSpatialUpscaler.deviceSupportsSpatialScaler {
                SettingRow(
                    icon: "wand.and.stars",
                    iconColor: .cyan,
                    title: "MetalFX upscaling",
                    info: "Renders scenes at a lower resolution; may blur text or increase power use. Changes reload wallpapers."
                ) {
                    Picker("", selection: $metalFXRenderScale) {
                        Text("Off").tag(1.0)
                        Text("Quality (0.75×)").tag(0.75)
                        Text("Performance (0.5×)").tag(0.5)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: metalFXRenderScale) { _, _ in screenManager.reloadAllScreens() }
                    .accessibilityLabel(Text("MetalFX upscaling"))
                    .accessibilityHint(Text("Reduces scene resolution; may use more power in lightweight scenes. Changes reload wallpapers."))
                }
            }

            SettingRow(
                icon: "cube.transparent",
                iconColor: .blue,
                title: "Anti-aliasing",
                info: "Smooths the edges of 3D models in scenes. Higher settings use more GPU. Changes reload wallpapers."
            ) {
                Picker("", selection: $parityMSAASampleCount) {
                    Text("Off").tag(1)
                    Text(verbatim: "2×").tag(2)
                    Text(verbatim: "4×").tag(4)
                    Text(verbatim: "8×").tag(8)
                }
                .labelsHidden()
                .fixedSize()
                .onChange(of: parityMSAASampleCount) { _, _ in screenManager.reloadAllScreens() }
                .accessibilityLabel(Text("Anti-aliasing"))
                .accessibilityHint(Text("Smooths the edges of 3D models in scenes. Higher settings use more GPU. Changes reload wallpapers."))
            }

            if WPEDisplayHDROutput.hasEDRCapableScreen {
                SettingRow(
                    icon: "sun.max",
                    iconColor: .orange,
                    title: "HDR output",
                    info: "Scene wallpapers only. Lets HDR scenes glow brighter than white on HDR displays; changes reload wallpapers."
                ) {
                    Toggle("", isOn: $displayHDROutputEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .onChange(of: displayHDROutputEnabled) { _, _ in screenManager.reloadAllScreens() }
                        .accessibilityLabel(Text("HDR output"))
                        .accessibilityHint(Text("Scene wallpapers only. HDR scenes can render brighter than white on HDR displays. Changes reload wallpapers."))
                }
            }
        } header: {
            SettingsSearchSectionHeader("Rendering", anchor: .performanceRendering)
        }
        #endif
    }

    private var appExceptionsSubtitle: LocalizedStringKey {
        if applicationRules.isEmpty {
            return "No apps added"
        }
        return "Active for \(applicationRules.count) apps"
    }
}
