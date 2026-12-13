#if !LITE_BUILD
import AppKit
import LiveWallpaperCore
import SwiftUI

struct WorkshopSettingsFold: Equatable {
    let anchor: SettingsSearchAnchor
    private let foldedRows: [String]
    private(set) var isExpanded = false
    private var isHeldClosed = false

    init(anchor: SettingsSearchAnchor) {
        self.anchor = anchor
        foldedRows = SettingsNavigation.allItems.first { $0.destination == .workshopSetup }?
            .searchTargets(capabilities: .pro.withWorkshopOnline())
            .first { $0.anchor == anchor }?
            .rows ?? []
    }

    mutating func reveal(_ marks: SettingsSearchMarks?) {
        guard let marks else { return }
        if marks.rows.contains(where: foldedRows.contains) {
            isExpanded = true
        }
    }

    mutating func setByUser(_ expanded: Bool) {
        isExpanded = expanded
        isHeldClosed = !expanded
    }

    mutating func openForFailure(_ failed: Bool) {
        if failed, !isHeldClosed {
            isExpanded = true
        }
    }

    mutating func recheck() {
        isHeldClosed = false
    }
}

struct WorkshopDiagnosticsSection: View {
    @Binding var showingCopiedToast: Bool

    @Environment(SteamCMDDoctorService.self) private var service
    @Environment(WorkshopSetupController.self) private var controller

    @State private var showingSignIn = false
    @State private var showingSteamCMDSetup = false
    @State private var fold = WorkshopSettingsFold(anchor: .workshopDiagnostics)
    /// Per-probe disclosure lives here so collapsing the section, which removes the rows, keeps what the user opened or closed.
    @State private var expandedProbes: Set<DoctorProbeKind> = []
    @State private var autoExpandedProbes: Set<DoctorProbeKind> = []
    @Environment(\.settingsSearchMarks) private var searchMarks
    @Environment(\.settingsSearchRequest) private var searchRequest
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var failed: Bool {
        DoctorProbeKind.allCases.contains { kind in
            switch service.probes[kind]?.status {
            case .yellow, .red: true
            default: false
            }
        }
    }

    var body: some View {
        Section {
            HStack(spacing: DesignTokens.Spacing.sm) {
                let passed = DoctorProbeKind.allCases.filter { kind in
                    if case .green = service.probes[kind]?.status { return true }
                    return false
                }.count
                let total = DoctorProbeKind.allCases.count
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

            DisclosureDivider(
                Text(fold.isExpanded ? "Hide details" : "Show details"),
                isExpanded: Binding(get: { fold.isExpanded }, set: { fold.setByUser($0) })
            )
            .onChange(of: searchMarks, initial: true) { _, marks in fold.reveal(marks) }
            // Picking the same result again leaves the marks equal, so the pick itself has to reopen the fold.
            .onChange(of: searchRequest) { fold.reveal(searchMarks) }
            .onAppear { fold.openForFailure(failed) }
            .onChange(of: failed) { _, failed in
                withAnimation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.disclosure)) { fold.openForFailure(failed) }
            }
            .onChange(of: service.state) { _, state in
                if state == .probing {
                    fold.recheck()
                } else {
                    withAnimation(DesignTokens.motion(reduceMotion, DesignTokens.Motion.disclosure)) { fold.openForFailure(failed) }
                }
            }

            if fold.isExpanded {
                ForEach(DoctorProbeKind.allCases) { kind in
                    WorkshopProbeRow(
                        report: service.probes[kind]
                            ?? DoctorProbeReport(id: kind, status: .notRun, lastRun: .distantPast),
                        service: service,
                        isExpanded: membership(of: kind, in: $expandedProbes),
                        didAutoExpand: membership(of: kind, in: $autoExpandedProbes),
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

    private func membership(of kind: DoctorProbeKind, in set: Binding<Set<DoctorProbeKind>>) -> Binding<Bool> {
        Binding(
            get: { set.wrappedValue.contains(kind) },
            set: { isMember in
                if isMember {
                    set.wrappedValue.insert(kind)
                } else {
                    set.wrappedValue.remove(kind)
                }
            }
        )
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
