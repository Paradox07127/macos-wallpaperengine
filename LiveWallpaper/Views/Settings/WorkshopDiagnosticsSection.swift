#if !LITE_BUILD
import AppKit
import LiveWallpaperCore
import SwiftUI

struct WorkshopDiagnosticsSection: View {
    @Binding var showingCopiedToast: Bool

    @Environment(SteamCMDDoctorService.self) private var service
    @Environment(WorkshopSetupController.self) private var controller

    @State private var showingSignIn = false
    @State private var showingSteamCMDSetup = false
    @State private var showsProbes = false

    var body: some View {
        Section {
            HStack(spacing: DesignTokens.Spacing.sm) {
                let passed = DoctorProbeKind.allCases.filter { kind in
                    if case .green = service.probes[kind]?.status { return true }
                    return false
                }.count
                let total = DoctorProbeKind.allCases.count
                let failed = DoctorProbeKind.allCases.contains { kind in
                    switch service.probes[kind]?.status {
                    case .yellow, .red: true
                    default: false
                    }
                }
                SteamStatusGlyph(state: failed ? .attention : passed == total ? .ready : .notStarted)
                Text("\(passed) of \(total) checks passed")
                    .font(DesignTokens.Typography.body)

                Spacer(minLength: DesignTokens.Spacing.sm)

                Button(action: { Task { await service.runAll() } }) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        if service.state == .probing {
                            ProgressView().controlSize(.small)
                        }
                        Text("Run all checks")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(service.state == .probing)

                Button {
                    Task { await exportDiagnostics() }
                } label: {
                    Text("Copy reports")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(Text("Copies redacted diagnostic reports as JSON."))
            }
            // Attach the sheet to a row so Form retains section styling.
            .sheet(isPresented: $showingSignIn) {
                AppLanguageScope(defaults: .appScoped()) {
                    SteamSignInSheet { accountName in
                        controller.adoptSignedInAccount(accountName)
                    }
                }
            }
            .sheet(isPresented: $showingSteamCMDSetup) {
                AppLanguageScope(defaults: .appScoped()) {
                    SteamCMDSetupSheet(onConfirmManagedInstall: { controller.runManagedInstall() }, isRecovery: true)
                }
            }

            DisclosureDivider(Text(showsProbes ? "Hide details" : "Show details"), isExpanded: $showsProbes)

            if showsProbes {
                ForEach(DoctorProbeKind.allCases) { kind in
                    WorkshopProbeRow(
                        report: service.probes[kind]
                            ?? DoctorProbeReport(id: kind, status: .notRun, lastRun: .distantPast),
                        service: service,
                        onCopied: { showingCopiedToast = true },
                        onConnectAccount: { showingSignIn = true },
                        onLocateSteamCMD: { controller.autoDetectBinary(onNeedsSetup: { showingSteamCMDSetup = true }) }
                    )
                }
            }
        } header: {
            SettingsSearchSectionHeader("Diagnostics", anchor: .workshopDiagnostics)
        }
    }

    // MARK: - Export

    private func exportDiagnostics() async {
        guard let json = await service.diagnosticsJSON() else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        showingCopiedToast = pasteboard.setString(json, forType: .string)
    }

}
#endif
