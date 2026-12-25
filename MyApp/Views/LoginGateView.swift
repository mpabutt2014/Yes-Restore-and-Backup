//
//  LoginGateView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct LoginGateView: View {
    @Bindable var controller: AppController

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var showPassword: Bool = false
    @State private var errorMessage: String? = nil

    // Forced password change state
    @State private var newPassword: String = ""
    @State private var confirmPassword: String = ""
    @State private var showNewPassword: Bool = false

    // macOS Admin Recovery sheet state
    @State private var showRecoverySheet: Bool = false
    @State private var recoveryPassword: String = ""
    @State private var recoveryConfirmPassword: String = ""
    @State private var recoveryError: String? = nil
    @State private var isRecovering: Bool = false

    @FocusState private var focusedField: LoginField?

    private enum LoginField: Hashable {
        case username
        case password
        case newPassword
        case confirmPassword
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(nsColor: .windowBackgroundColor),
                    Color.accentColor.opacity(0.06)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            GeometryReader { geo in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 18) {
                        if controller.hasAnyActiveOperation {
                            activeBackgroundBanner
                        }

                        if let notice = controller.loginScreenNotice, !notice.isEmpty {
                            InlineNoticeBar(
                                icon: "checkmark.circle.fill",
                                message: notice,
                                tone: .success,
                                onDismiss: { controller.loginScreenNotice = nil }
                            )
                            .frame(maxWidth: 440)
                        }

                        VStack(spacing: 20) {
                            headerSection

                            if let tamperWarning = controller.auth.storeTamperWarning {
                                tamperRecoveryCard(message: tamperWarning)
                            } else if let pendingUser = controller.auth.pendingPasswordChangeUser {
                                forcedPasswordChangeForm(for: pendingUser)
                            } else {
                                standardLoginForm
                            }
                        }
                        .padding(28)
                        .frame(maxWidth: 440)
                        .background(.regularMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.primary.opacity(0.09), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.12), radius: 20, y: 8)

                        Text("\(AppMetadata.appName) v\(AppUpdateService.currentAppVersion) • \(AppMetadata.author)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(32)
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
            }
        }
        .frame(minWidth: 980, minHeight: 650)
        .onAppear {
            if controller.auth.isDefaultSeedAdminPendingSetup && username.isEmpty {
                username = AppAuthController.defaultSeedAdminUsername
            }
            focusedField = controller.auth.pendingPasswordChangeUser != nil ? .newPassword : .username
        }
        .sheet(isPresented: $showRecoverySheet) {
            adminRecoverySheet
        }
    }

    private var activeBackgroundBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("\(max(1, controller.totalRunningOperationsCount)) restore or imaging operation(s) continue running safely in the background.")
                .font(.callout.weight(.medium))
                .foregroundStyle(.orange)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .stroke(Color.orange.opacity(0.32), lineWidth: 1)
        )
    }

    private var headerSection: some View {
        VStack(spacing: 10) {
            Image("AppLogo")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 6, y: 3)

            VStack(spacing: 3) {
                Text(AppMetadata.appName)
                    .font(.title2.bold())
                Text(
                    controller.auth.pendingPasswordChangeUser != nil
                        ? "Set a new password to activate your account"
                        : "Sign in to access Mac Restore & Bench Tools"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
        }
    }

    private var standardLoginForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            if controller.auth.isDefaultSeedAdminPendingSetup {
                InlineNoticeBar(
                    icon: "key.fill",
                    message: "First-Time Setup: Sign in with default Admin credentials (username: \(AppAuthController.defaultSeedAdminUsername) / password: \(AppAuthController.defaultSeedAdminPassword)). You will be prompted to set a new password right away.",
                    tone: .info
                )
            }

            if let errorMessage {
                InlineNoticeBar(icon: "exclamationmark.triangle.fill", message: errorMessage, tone: .error)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Username")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                TextField("Enter username", text: $username)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .username)
                    .onSubmit { focusedField = .password }
                    .accessibilityLabel("Username")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Password")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Group {
                        if showPassword {
                            TextField("Enter password", text: $password)
                        } else {
                            SecureField("Enter password", text: $password)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .password)
                    .onSubmit { attemptLogin() }
                    .accessibilityLabel("Password")

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .help(showPassword ? "Hide password" : "Show password")
                    .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                }
            }

            Button {
                attemptLogin()
            } label: {
                Text("Sign In")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)

            HStack {
                Spacer()
                Button("Forgot Admin Password? Recover with macOS Admin…") {
                    recoveryPassword = ""
                    recoveryConfirmPassword = ""
                    recoveryError = nil
                    showRecoverySheet = true
                }
                .buttonStyle(.link)
                .font(.caption)
                Spacer()
            }
            .padding(.top, 2)
        }
    }

    private func forcedPasswordChangeForm(for pendingUser: AppUserAccount) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: pendingUser.role.systemImage)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pendingUser.effectiveDisplayName)
                        .font(.subheadline.bold())
                    Text("@\(pendingUser.username) • \(pendingUser.role.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(text: "Setup Required", icon: "lock.rotation", tint: .orange)
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

            if let errorMessage {
                InlineNoticeBar(icon: "exclamationmark.triangle.fill", message: errorMessage, tone: .error)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("New Password (minimum 6 characters)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Group {
                        if showNewPassword {
                            TextField("Enter new password", text: $newPassword)
                        } else {
                            SecureField("Enter new password", text: $newPassword)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .newPassword)
                    .onSubmit { focusedField = .confirmPassword }
                    .accessibilityLabel("New Password")

                    Button {
                        showNewPassword.toggle()
                    } label: {
                        Image(systemName: showNewPassword ? "eye.slash" : "eye")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .help(showNewPassword ? "Hide new password" : "Show new password")
                    .accessibilityLabel(showNewPassword ? "Hide new password" : "Show new password")
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Confirm New Password")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Group {
                    if showNewPassword {
                        TextField("Re-enter new password", text: $confirmPassword)
                    } else {
                        SecureField("Re-enter new password", text: $confirmPassword)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .confirmPassword)
                .onSubmit { attemptForcedPasswordChange() }
                .accessibilityLabel("Confirm New Password")
            }

            HStack(spacing: 10) {
                Button("Back") {
                    controller.auth.cancelForcedPasswordChange()
                    newPassword = ""
                    confirmPassword = ""
                    password = ""
                    errorMessage = nil
                    focusedField = .username
                }
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)

                Button {
                    attemptForcedPasswordChange()
                } label: {
                    Text("Save Password & Sign In")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 2)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(newPassword.isEmpty || confirmPassword.isEmpty)
            }
        }
    }

    private func tamperRecoveryCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            InlineNoticeBar(icon: "exclamationmark.shield.fill", message: message, tone: .error)
            Button {
                recoveryPassword = ""
                recoveryConfirmPassword = ""
                recoveryError = nil
                showRecoverySheet = true
            } label: {
                Label("Recover Access with macOS Administrator…", systemImage: "touchid")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.large)
        }
    }

    private var adminRecoverySheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "person.badge.key.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("macOS Administrator Recovery")
                        .font(.headline)
                    Text("Authenticate with Touch ID or your macOS login password to reset the app Administrator account.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let recoveryError {
                InlineNoticeBar(icon: "exclamationmark.triangle.fill", message: recoveryError, tone: .error)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("New App Admin Password (min 6 characters)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                SecureField("New password", text: $recoveryPassword)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("New App Admin Password")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Confirm New Password")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                SecureField("Confirm password", text: $recoveryConfirmPassword)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Confirm New App Admin Password")
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    showRecoverySheet = false
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isRecovering)

                Button {
                    Task { await runAdminRecovery() }
                } label: {
                    if isRecovering {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Verify macOS Admin & Reset")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isRecovering || recoveryPassword.isEmpty || recoveryConfirmPassword.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 440)
    }

    private func attemptLogin() {
        errorMessage = nil
        do {
            let outcome = try controller.auth.login(username: username, password: password)
            password = ""
            switch outcome {
            case .authenticated:
                controller.enforceRoleNavigation()
                Task { await controller.refreshAll() }
            case .mustChangePassword:
                newPassword = ""
                confirmPassword = ""
                focusedField = .newPassword
            }
        } catch {
            errorMessage = error.localizedDescription
            password = ""
            focusedField = .password
        }
    }

    private func attemptForcedPasswordChange() {
        errorMessage = nil
        do {
            try controller.auth.completeForcedPasswordChange(
                newPassword: newPassword,
                confirmPassword: confirmPassword
            )
            newPassword = ""
            confirmPassword = ""
            controller.enforceRoleNavigation()
            Task { await controller.refreshAll() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runAdminRecovery() async {
        isRecovering = true
        recoveryError = nil
        defer { isRecovering = false }
        do {
            try await controller.auth.recoverAdminWithSystemAuth(
                newPassword: recoveryPassword,
                confirmPassword: recoveryConfirmPassword
            )
            let adminUsername = controller.auth.users.first(where: { $0.role == .admin })?.username
                ?? AppAuthController.defaultSeedAdminUsername
            username = adminUsername
            password = ""
            errorMessage = nil
            showRecoverySheet = false
            let confirmation = "Administrator password reset for '\(adminUsername)'. Sign in with your new password."
            controller.loginScreenNotice = confirmation
            controller.statusBanner = confirmation
        } catch {
            recoveryError = error.localizedDescription
        }
    }
}
