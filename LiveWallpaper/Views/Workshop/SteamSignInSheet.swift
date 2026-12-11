#if !LITE_BUILD
import LiveWallpaperCore
import SwiftUI

struct SteamSignInSheet: View {
    /// Called with the signed-in account name.
    let onSignedIn: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var accountName = ""
    @State private var password = ""
    @State private var guardCode = ""
    @State private var phase: Phase = .form
    @State private var errorText: String?
    @State private var task: Task<Void, Never>?
    /// Which code Steam last asked for; only picks the code field's placeholder.
    @State private var codeFromEmail = true

    private enum Phase: Equatable {
        case form
        /// In flight. Steam Guard's mobile confirmation happens inside this
        /// phase — the call simply stays open until the user approves.
        case submitting
        case guardCode(email: Bool)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                SteamSheetHeader(
                    icon: "person.badge.key",
                    title: "Sign in to Steam",
                    subtitle: "SteamCMD downloads Workshop items using this account."
                )
                Text("Use the account name, not your profile nickname, for the account that owns Wallpaper Engine. This sign-in is separate from the Steam app. Complete Steam Guard when prompted.")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                fields
                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Colors.Status.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if phase == .submitting {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        ProgressView().controlSize(.small)
                        Text("Signing in — approve on your phone if Steam asks.")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Your password goes only to Valve's SteamCMD on this Mac and is never stored.")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DesignTokens.Spacing.xl)

            SheetFooterBar(
                primaryTitle: "Sign In",
                primaryAction: submit,
                primaryDisabled: !canSubmit,
                cancelTitle: "Cancel",
                cancelAction: {
                    task?.cancel()
                    dismiss()
                }
            )
        }
        .frame(width: SteamSheetWidth.form)
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder
    private var fields: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            TextField("Steam account name", text: $accountName)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .disabled(phase != .form)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .disabled(phase != .form)
            if case .guardCode(let email) = phase {
                TextField(
                    email ? "Code from your email" : "Code from your authenticator app",
                    text: $guardCode
                )
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .onSubmit { if canSubmit { submit() } }
            }
        }
    }

    private var canSubmit: Bool {
        guard phase != .submitting else { return false }
        guard SteamCMDScriptWriter.validateUsername(accountName), !password.isEmpty else {
            return false
        }
        if case .guardCode = phase { return !guardCode.isEmpty }
        return true
    }

    private func submit() {
        errorText = nil
        let wantsCode: String? = {
            if case .guardCode = phase { return guardCode }
            return nil
        }()
        phase = .submitting
        task = Task {
            let result = await SteamConnectorClient.signInSteamAccount(
                accountName: accountName,
                password: password,
                guardCode: wantsCode
            )
            guard !Task.isCancelled else { return }
            handle(result)
        }
    }

    private func handle(_ result: Result<SteamCMDLoginResult, SteamConnectorFailure>) {
        let login: SteamCMDLoginResult
        switch result {
        case let .success(reply):
            login = reply
        case let .failure(failure):
            // A missing connector reply is distinct from rejected Steam credentials.
            phase = .form
            errorText = failure.userFacingReason
            return
        }
        switch login.outcome {
        case .success:
            password = ""
            guardCode = ""
            onSignedIn(accountName)
            dismiss()
        case .guardCodeEmailRequired:
            codeFromEmail = true
            phase = .guardCode(email: true)
        case .guardCodeTotpRequired:
            codeFromEmail = false
            phase = .guardCode(email: false)
        case .invalidPassword:
            phase = .form
            errorText = String(localized: "Steam rejected that account name or password.", bundle: .appLanguage, comment: "In-app Steam sign-in failure.")
        case .invalidGuardCode:
            phase = .guardCode(email: codeFromEmail)
            errorText = String(localized: "That Steam Guard code wasn't accepted.", bundle: .appLanguage, comment: "In-app Steam sign-in failure.")
        case .rateLimited:
            phase = .form
            errorText = String(localized: "Steam is rate-limiting sign-ins from this Mac. Wait a few minutes and try again.", bundle: .appLanguage, comment: "In-app Steam sign-in failure.")
        case .noConnection:
            phase = .form
            errorText = SteamCMDDoctorService.steamUnreachableMessage
        case .timedOut:
            phase = .form
            errorText = String(localized: "Steam didn't confirm the sign-in in time. If Steam Guard asked on your phone, approve it and try again.", bundle: .appLanguage, comment: "In-app Steam sign-in failure.")
        case .timedOutInQueue:
            phase = .form
            errorText = String(
                localized: "Another SteamCMD operation was running, so the sign-in expired. Try again.",
                bundle: .appLanguage, comment: "In-app Steam sign-in failure when the request waited too long behind another SteamCMD operation."
            )
        case .cancelled:
            phase = .form
            errorText = String(localized: "The sign-in was cancelled.", bundle: .appLanguage, comment: "In-app Steam sign-in failure when the sign-in was cancelled before SteamCMD started.")
        case .unavailable:
            phase = .form
            errorText = String(
                localized: "SteamCMD could not be launched. Open Settings › Workshop › Steam connection to install it or locate an existing copy.",
                bundle: .appLanguage, comment: "Steam sign-in diagnostic when the bound SteamCMD binary could not run."
            )
        case .refused:
            phase = .form
            errorText = String(
                localized: "The account name, password, or Steam Guard code contains characters SteamCMD can't accept.",
                bundle: .appLanguage, comment: "In-app Steam sign-in failure when the connector rejected the typed credentials before running SteamCMD."
            )
        case .failed:
            phase = .form
            errorText = login.failureReason.map {
                String(
                    localized: "Steam refused the sign-in: \($0)",
                    bundle: .appLanguage, comment: "In-app Steam sign-in failure; the placeholder is Steam's own stated reason."
                )
            } ?? String(localized: "Sign-in didn't complete. Check the connection and try again.", bundle: .appLanguage, comment: "In-app Steam sign-in failure.")
        }
    }
}
#endif
