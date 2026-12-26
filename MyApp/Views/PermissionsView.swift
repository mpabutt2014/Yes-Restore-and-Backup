//
//  PermissionsView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct PermissionsView: View {
    @Bindable var controller: AppController
    @AppStorage("yesrb.usbAccessoriesConfirmed") private var usbAccessoriesConfirmed: Bool = false
    @State private var showRevokeConfirm: Bool = false
    @State private var isRefreshingPermissions: Bool = false
    @State private var showBenchChecklist: Bool = false

    // Zero-Prompt Runner V3 & Bundle Compatibility diagnostics (loaded off main thread)
    @State private var installedRunnerVersionToken: String? = nil
    @State private var isRunnerUpgradeAvailable: Bool = false
    @State private var zeroPromptStatus: ZeroPromptStatus = .notInstalled
    @State private var bundleCompatibilityIssue: String? = nil
    @State private var hasLoadedRunnerDiagnostics: Bool = false

    private var summary: (granted: Int, total: Int) {
        PermissionManagerService.computeReadinessSummary(items: controller.managedPermissions)
    }

    private var fdaGranted: Bool {
        controller.managedPermissions.first(where: { $0.id == .fullDiskAccess })?.state == .granted
    }

    private var isFDAUpdateProof: Bool {
        controller.benchSigningStatus?.isFDAUpdateProof ?? false
    }

    private var shortInstalledRunnerVersion: String? {
        guard let token = installedRunnerVersionToken, !token.isEmpty else { return nil }
        if token.hasPrefix("YES_ROOT_RUNNER_OK_") {
            return String(token.dropFirst("YES_ROOT_RUNNER_OK_".count))
        }
        return token
    }

    private var zeroPromptMisconfiguredReason: String? {
        if case .misconfigured(let reason) = zeroPromptStatus {
            return reason
        }
        return nil
    }

    private var isBundleOnReadOnlyVolume: Bool {
        controller.benchSigningStatus?.isBundleOnReadOnlyVolume ?? false
    }

    private var canModifyBundleSigning: Bool {
        let status = controller.benchSigningStatus
        return (status?.isRunningFromAppBundle ?? true) && !(status?.isBundleOnReadOnlyVolume ?? false)
    }

    private var canConfigurePermanentFDA: Bool {
        controller.auth.canManagePermissionsAndUpdates
            && !controller.isConfiguringPermanentFDA
            && !controller.isConfiguringZeroPrompt
            && !controller.hasAnyActiveOperation
            && canModifyBundleSigning
    }

    private var canConfigureZeroPrompt: Bool {
        controller.auth.canManagePermissionsAndUpdates
            && !controller.isConfiguringZeroPrompt
            && !controller.isConfiguringPermanentFDA
            && !controller.hasAnyActiveOperation
            && !isBundleOnReadOnlyVolume
    }

    private var fdaDisabledHelpText: String {
        if !canModifyBundleSigning {
            return "Copy Yes Restore & Backup.app to /Applications first (cannot sign a read-only DMG)."
        }
        if controller.hasAnyActiveOperation {
            return "Wait for active bench operations to finish before modifying Bench Signer or Full Disk Access."
        }
        if controller.isConfiguringPermanentFDA || controller.isConfiguringZeroPrompt {
            return "Permission setup is currently in progress."
        }
        return "Uses your Mac admin password once to install a free Local Bench Signer, clear old broken FDA entries, and preserve FDA across all future updates."
    }

    private var zeroPromptDisabledHelpText: String {
        if isBundleOnReadOnlyVolume {
            return "Copy Yes Restore & Backup.app to /Applications first (cannot configure Zero-Prompt from a read-only DMG)."
        }
        if controller.hasAnyActiveOperation {
            return "Wait for active bench operations to finish before installing or upgrading Zero-Prompt access."
        }
        if controller.isConfiguringZeroPrompt || controller.isConfiguringPermanentFDA {
            return "Permission setup is currently in progress."
        }
        return "Installs or upgrades the root-owned visudo-validated V3 Zero-Prompt runner."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                readinessHeaderCard

                if let compatIssue = bundleCompatibilityIssue, !compatIssue.isEmpty {
                    InlineNoticeBar(
                        icon: "exclamationmark.triangle.fill",
                        message: "Bundle Compatibility Warning: \(compatIssue) Move Yes Restore & Backup.app to /Applications and sign with Local Bench Signer so the V3 Zero-Prompt runner allows privileged execution.",
                        tone: .warning
                    )
                }

                permanentFDACard
                oneTimeZeroPromptCard

                if let msg = controller.permissionStatusMessage {
                    InlineNoticeBar(
                        icon: "info.circle.fill",
                        message: msg,
                        tone: .info,
                        onDismiss: { controller.permissionStatusMessage = nil }
                    )
                }

                VStack(spacing: 10) {
                    ForEach(controller.managedPermissions) { item in
                        permissionCard(for: item)
                    }
                }

                usbAndFdaGuidanceCard
            }
            .padding(20)
        }
        .navigationTitle("Permissions & One-Time Setup")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    controller.revealAppInFinder()
                } label: {
                    Label("Reveal App in Finder", systemImage: "folder")
                }

                Button {
                    Task {
                        isRefreshingPermissions = true
                        await controller.refreshPermissions()
                        await refreshRunnerDiagnostics()
                        isRefreshingPermissions = false
                    }
                } label: {
                    if isRefreshingPermissions {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text("Checking…")
                        }
                    } else {
                        Label("Re-Check All", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isRefreshingPermissions)
            }
        }
        .confirmationDialog(
            "Revoke One-Time Zero-Prompt Access?",
            isPresented: $showRevokeConfirm,
            titleVisibility: .visible
        ) {
            Button("Revoke Root Runner", role: .destructive) {
                Task {
                    await controller.revokeZeroPromptAccess()
                    await refreshRunnerDiagnostics()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the root-owned helper rule. Future backups, restores, and boot repairs will prompt for your macOS administrator password each time.")
        }
        .task {
            await controller.refreshPermissions()
            await refreshRunnerDiagnostics()
        }
        .onChange(of: controller.isZeroPromptAccessActive) { _, _ in
            Task { await refreshRunnerDiagnostics() }
        }
        .onChange(of: controller.benchSigningStatus?.isFDAUpdateProof) { _, _ in
            Task { await refreshRunnerDiagnostics() }
        }
        .task(id: controller.isWaitingForFDAGrant) {
            guard controller.isWaitingForFDAGrant else { return }
            while !Task.isCancelled && controller.isWaitingForFDAGrant {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { break }
                await controller.refreshPermissions()
            }
        }
    }

    private func refreshRunnerDiagnostics() async {
        let (token, upgradeAvail, status, compatIssue) = await Task.detached(priority: .utility) {
            (
                ZeroPromptAuthService.installedRunnerVersionToken(),
                ZeroPromptAuthService.isRunnerUpgradeAvailable(),
                ZeroPromptAuthService.evaluateStatus(),
                ZeroPromptAuthService.currentBundleCompatibilityIssue()
            )
        }.value
        installedRunnerVersionToken = token
        isRunnerUpgradeAvailable = upgradeAvail
        zeroPromptStatus = status
        bundleCompatibilityIssue = compatIssue
        hasLoadedRunnerDiagnostics = true
    }

    private func upgradeZeroPromptRunner() async {
        guard canConfigureZeroPrompt else { return }
        controller.isConfiguringZeroPrompt = true
        defer { controller.isConfiguringZeroPrompt = false }

        let result = await PermissionManagerService().upgradeZeroPromptAccess()
        controller.permissionStatusMessage = result.message
        controller.statusBanner = result.message
        await controller.refreshPermissions()
        await refreshRunnerDiagnostics()
    }

    private var permanentFDACard: some View {
        let status = controller.benchSigningStatus
        let fullyLocked = fdaGranted && isFDAUpdateProof

        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: fullyLocked ? "checkmark.shield.fill" : "lock.shield.fill")
                        .font(.title)
                        .foregroundStyle(fullyLocked ? .green : (isFDAUpdateProof ? .blue : .orange))

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("Permanent Full Disk Access (Update-Proof)")
                                .font(.headline)
                            StatusPill(
                                text: isFDAUpdateProof ? "BENCH SIGNER ACTIVE" : "AD-HOC (RESETS ON UPDATE)",
                                color: isFDAUpdateProof ? .green : .orange
                            )
                        }
                        Text(permanentFDASubtitle(status: status))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        if controller.fdaNeedsRelaunchAfterSigning {
                            Button {
                                controller.relaunchApplication()
                            } label: {
                                Label("Relaunch App Now", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .controlSize(.regular)
                            .disabled(controller.hasAnyActiveOperation)
                        }

                        if !fullyLocked {
                            Button {
                                guard canConfigurePermanentFDA else { return }
                                Task {
                                    await controller.configurePermanentFullDiskAccess()
                                    await refreshRunnerDiagnostics()
                                }
                            } label: {
                                if controller.isConfiguringPermanentFDA {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Configuring…")
                                    }
                                } else {
                                    Label(
                                        isFDAUpdateProof ? "Reset Stale Entry & Open Settings" : "Auto-Fix & Lock Across Updates",
                                        systemImage: "wand.and.stars"
                                    )
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                            .disabled(!canConfigurePermanentFDA)
                            .help(fdaDisabledHelpText)
                        } else {
                            Button {
                                guard canConfigurePermanentFDA else { return }
                                Task {
                                    await controller.configurePermanentFullDiskAccess()
                                    await refreshRunnerDiagnostics()
                                }
                            } label: {
                                Label(controller.isConfiguringPermanentFDA ? "Re-Signing…" : "Repair / Re-Sign", systemImage: "arrow.clockwise")
                            }
                            .controlSize(.small)
                            .disabled(!canConfigurePermanentFDA)
                            .help(fdaDisabledHelpText)
                        }
                    }
                }

                if controller.isWaitingForFDAGrant {
                    HStack(alignment: .center, spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Waiting for macOS Full Disk Access (checking live every 2s)…")
                                .font(.caption.bold())
                            Text("Step 1 done: Local Bench Signer active & old stale entry removed. Now drag 'Yes Restore & Backup.app' (revealed in Finder) into Full Disk Access, toggle ON, and click Quit & Reopen.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open Settings") {
                            controller.openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
                        }
                        .controlSize(.small)
                        Button("Reveal App") {
                            controller.revealAppInFinder()
                        }
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.blue.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                }

                Divider()

                HStack(spacing: 12) {
                    if let sha1 = status?.benchCertificateSHA1 {
                        Label("Local Bench Cert Installed • SHA-1: \(sha1.prefix(12))… (Auto-Re-Signs Future Updates)", systemImage: "signature")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Label("Free Local Bench Signer (No Apple Developer ID required — stored in System.keychain)", systemImage: "signature")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        controller.exportFDAMobileConfig()
                    } label: {
                        Label("Export MDM (.mobileconfig)", systemImage: "square.and.arrow.up")
                    }
                    .controlSize(.small)
                    .help("Export a Privacy Preferences Policy Control (.mobileconfig) profile for Jamf, Kandji, Mosyle, or Apple Business Manager.")
                }
            }
            .padding(8)
        }
    }

    private func permanentFDASubtitle(status: BenchSigningStatus?) -> String {
        if let status, status.isBundleOnReadOnlyVolume {
            return "App is running from a read-only DMG. Drag Yes Restore & Backup.app into /Applications first, then reopen it to lock Full Disk Access."
        }
        if fdaGranted && isFDAUpdateProof {
            return "Full Disk Access is active and locked to your Local Bench Signer. Every future in-app update will auto-resign and preserve FDA with zero manual steps."
        }
        if fdaGranted && !isFDAUpdateProof {
            return "Full Disk Access is currently granted to a temporary ad-hoc build and will break on the next update. Click 'Auto-Fix & Lock Across Updates' once to make it permanent."
        }
        if isFDAUpdateProof {
            return "Local Bench Signer is active on this app. Enable Full Disk Access in System Settings one last time and every future update will keep it automatically."
        }
        return "Enter your Mac admin password once to create a free Local Bench Signer, wipe broken stale FDA entries automatically, and prevent future updates from breaking Full Disk Access."
    }

    private var readinessHeaderCard: some View {
        let ratio = summary.total > 0 ? Double(summary.granted) / Double(summary.total) : 0
        let allReady = summary.total > 0 && summary.granted == summary.total
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("System Permission Readiness")
                            .font(.headline)
                        Text("Configure Full Disk Access & One-Time Zero-Prompt Access once — then run unlimited backups and restores with zero popups.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if summary.total == 0 {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Checking…")
                                .font(.title3.bold())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("\(summary.granted) / \(summary.total) Ready")
                            .font(.title3.bold().monospacedDigit())
                            .foregroundStyle(allReady ? .green : .orange)
                    }
                }

                ProgressView(value: ratio)
                    .tint(summary.total == 0 ? .secondary : (allReady ? .green : .orange))
                    .accessibilityLabel("Permission readiness: \(summary.granted) of \(summary.total) ready")
            }
            .padding(6)
        }
    }

    private var oneTimeZeroPromptCard: some View {
        let active = controller.isZeroPromptAccessActive
        let needsUpgrade = isRunnerUpgradeAvailable || (zeroPromptMisconfiguredReason != nil && !active)

        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: active ? "checkmark.seal.fill" : (needsUpgrade ? "arrow.up.circle.fill" : "key.radiowaves.forward.fill"))
                        .font(.title)
                        .foregroundStyle(active ? .green : (needsUpgrade ? .orange : .blue))
                    VStack(alignment: .leading, spacing: 3) {
                        FlowLayout(spacing: 6, lineSpacing: 4) {
                            Text("One-Time Zero-Prompt Access")
                                .font(.headline)
                            StatusPill(
                                text: active ? "ACTIVE — ZERO PROMPTS" : (isRunnerUpgradeAvailable ? "OUTDATED RUNNER" : "NOT ENABLED"),
                                color: active ? .green : .orange
                            )
                            if let ver = shortInstalledRunnerVersion {
                                let isCurrentV3 = installedRunnerVersionToken == ZeroPromptAuthService.pingToken
                                StatusPill(
                                    text: isCurrentV3 ? "RUNNER \(ver)" : "INSTALLED: \(ver) → V3 AVAILABLE",
                                    icon: isCurrentV3 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                    tint: isCurrentV3 ? .green : .orange
                                )
                            } else if hasLoadedRunnerDiagnostics && zeroPromptMisconfiguredReason != nil {
                                StatusPill(
                                    text: "RUNNER MISCONFIGURED",
                                    icon: "exclamationmark.triangle.fill",
                                    tint: .orange
                                )
                            }
                        }
                        Text(
                            active
                            ? "All TDM restores, backups, EFI Boot repairs, VDM DFU restarts, and Content Cache actions run silently with zero password prompts (V3 runner verified)."
                            : (zeroPromptMisconfiguredReason
                               ?? "Enter your macOS admin password ONCE to install our root-owned, visudo-validated whitelisted V3 runner.")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        if isRunnerUpgradeAvailable || (zeroPromptMisconfiguredReason != nil && !active) {
                            Button {
                                Task { await upgradeZeroPromptRunner() }
                            } label: {
                                Label(
                                    controller.isConfiguringZeroPrompt ? "Upgrading…" : "Upgrade Runner to V3",
                                    systemImage: "arrow.up.circle.fill"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.regular)
                            .disabled(controller.isConfiguringZeroPrompt || controller.hasAnyActiveOperation)
                            .help("Reinstalls the latest root-owned V3 Zero-Prompt runner for v3.1.0 compatibility.")
                        }

                        if active {
                            Button(role: .destructive) {
                                showRevokeConfirm = true
                            } label: {
                                Label(controller.isConfiguringZeroPrompt ? "Revoking…" : "Revoke Access", systemImage: "xmark.shield")
                            }
                            .controlSize(.regular)
                            .disabled(controller.isConfiguringZeroPrompt || controller.hasAnyActiveOperation)
                            .help(controller.hasAnyActiveOperation ? "Wait for active jobs to complete before revoking Zero-Prompt access." : "Revoke Zero-Prompt root runner")
                        } else if !isRunnerUpgradeAvailable && zeroPromptMisconfiguredReason == nil {
                            Button {
                                Task {
                                    await controller.enableZeroPromptAccess()
                                    await refreshRunnerDiagnostics()
                                }
                            } label: {
                                Label(controller.isConfiguringZeroPrompt ? "Enabling…" : "Enable One-Time Access", systemImage: "bolt.shield.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                            .disabled(controller.isConfiguringZeroPrompt)
                        }
                    }
                }

                if isRunnerUpgradeAvailable {
                    let installedLabel = shortInstalledRunnerVersion ?? "outdated"
                    InlineNoticeBar(
                        icon: "arrow.up.circle.fill",
                        message: "Outdated Zero-Prompt runner detected (\(installedLabel)). Click 'Upgrade Runner to V3' to install the v3.1.0 hardened runner.",
                        tone: .warning
                    )
                }

                Divider()

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 10) {
                    setupStepBadge(
                        step: "1",
                        title: "Full Disk Access",
                        done: fdaGranted && isFDAUpdateProof,
                        actionTitle: (fdaGranted && isFDAUpdateProof) ? nil : (fdaGranted ? "Lock Updates" : "Auto-Fix & Lock"),
                        doneLabel: "Granted (Permanent)"
                    ) {
                        Task {
                            await controller.configurePermanentFullDiskAccess()
                            await refreshRunnerDiagnostics()
                        }
                    }

                    setupStepBadge(
                        step: "2",
                        title: "Zero-Prompt Root",
                        done: active && !isRunnerUpgradeAvailable,
                        actionTitle: (active && !isRunnerUpgradeAvailable)
                            ? nil
                            : (isRunnerUpgradeAvailable ? "Upgrade to V3" : "Enable Now"),
                        doneLabel: "Verified Active (V3)"
                    ) {
                        Task {
                            if isRunnerUpgradeAvailable || zeroPromptMisconfiguredReason != nil {
                                await upgradeZeroPromptRunner()
                            } else {
                                await controller.enableZeroPromptAccess()
                                await refreshRunnerDiagnostics()
                            }
                        }
                    }

                    setupStepBadge(
                        step: "3",
                        title: "USB Accessories: Always",
                        done: usbAccessoriesConfirmed,
                        actionTitle: usbAccessoriesConfirmed ? "Open Settings" : "Open & Mark Set",
                        doneLabel: nil,
                        isAdvisory: !usbAccessoriesConfirmed
                    ) {
                        usbAccessoriesConfirmed = true
                        controller.openPrivacyAndSecuritySettings()
                    }
                }
            }
            .padding(8)
        }
    }

    private func setupStepBadge(
        step: String,
        title: String,
        done: Bool,
        actionTitle: String?,
        doneLabel: String?,
        isAdvisory: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let accent: Color = done ? .green : (isAdvisory ? .blue : .orange)
        return HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.18))
                    .frame(width: 24, height: 24)
                if done {
                    Image(systemName: "checkmark")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                } else {
                    Text(step)
                        .font(.caption.bold())
                        .foregroundStyle(accent)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.bold())
                    .lineLimit(1)
                if let actionTitle {
                    Button(actionTitle, action: action)
                        .buttonStyle(.link)
                        .font(.caption2)
                        .accessibilityLabel("\(title): \(actionTitle)")
                } else if let doneLabel {
                    Text(doneLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
    }

    private func permissionCard(for item: ManagedPermissionItem) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon(for: item.state))
                .font(.title2)
                .foregroundStyle(color(for: item.state))
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.title)
                        .font(.subheadline.bold())
                    StatusPill(text: item.state.rawValue, color: color(for: item.state))
                }
                Text(item.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.85))
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 6) {
                if item.id == .fullDiskAccess && item.canAutoFix {
                    Button(controller.isConfiguringPermanentFDA ? "Configuring…" : (fdaGranted ? "Lock Updates" : "Auto-Fix & Lock")) {
                        guard canConfigurePermanentFDA else { return }
                        Task {
                            await controller.configurePermanentFullDiskAccess()
                            await refreshRunnerDiagnostics()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!canConfigurePermanentFDA)
                    .help(fdaDisabledHelpText)
                }

                if item.id == .notifications && item.canRequestDirectly {
                    Button(controller.isRequestingNotifications ? "Requesting…" : "Request") {
                        Task { await controller.requestNotificationPermission() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(controller.isRequestingNotifications)
                }

                if item.id == .adminAutomation {
                    if isRunnerUpgradeAvailable {
                        Button(controller.isConfiguringZeroPrompt ? "Upgrading…" : "Upgrade Runner to V3") {
                            guard canConfigureZeroPrompt else { return }
                            Task { await upgradeZeroPromptRunner() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                        .disabled(!canConfigureZeroPrompt || item.state == .unavailable)
                        .help(zeroPromptDisabledHelpText)
                    } else if !controller.isZeroPromptAccessActive {
                        Button(controller.isConfiguringZeroPrompt ? "Enabling…" : "Enable One-Time") {
                            guard canConfigureZeroPrompt else { return }
                            Task {
                                await controller.enableZeroPromptAccess()
                                await refreshRunnerDiagnostics()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!canConfigureZeroPrompt || item.state == .unavailable)
                        .help(zeroPromptDisabledHelpText)
                    }
                    Button {
                        Task {
                            await controller.testAdministratorElevation()
                            await refreshRunnerDiagnostics()
                        }
                    } label: {
                        Text(controller.isTestingAdminAuth ? "Testing…" : "Verify Root")
                    }
                    .controlSize(.small)
                    .disabled(controller.isTestingAdminAuth || controller.isConfiguringZeroPrompt || item.state == .unavailable)
                }

                if item.id == .cliExecutables && item.canAutoFix {
                    Button(controller.isRepairingCLI ? "Repairing…" : "Repair (+x)") {
                        guard !controller.hasAnyActiveOperation && !isBundleOnReadOnlyVolume else { return }
                        Task { await controller.repairCLIExecutablePermissions() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(controller.isRepairingCLI || controller.hasAnyActiveOperation || isBundleOnReadOnlyVolume)
                }

                if item.id == .imagingDriveWritable && item.state != .granted {
                    Button("Choose Drive…") {
                        controller.pickDriveFolder()
                    }
                    .controlSize(.small)
                    .disabled(controller.hasAnyActiveOperation)
                }

                if let settingsURL = item.systemSettingsURL {
                    Button("Open Settings") {
                        controller.openSystemSettings(settingsURL)
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Open System Settings for \(item.title)")
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
    }

    private var usbAndFdaGuidanceCard: some View {
        GroupBox {
            DisclosureGroup(isExpanded: $showBenchChecklist) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• Permanent Full Disk Access (Local Bench Signer): Clicking 'Auto-Fix & Lock Across Updates' uses your Mac admin password once to create a free code-signing certificate in System.keychain, sign this app with a stable identity, and automatically wipe stale FDA entries. Every future in-app update auto-resigns with the same certificate so Full Disk Access never breaks again.")
                    Text("• Zero-Prompt Root Runner (V3): Installed at /Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner with a visudo-validated rule — runs restores, backups, and update re-signing silently with zero password prompts (revoke anytime in 1 click).")
                    Text("• Fleet MDM Profile (.mobileconfig): Workshops using Jamf, Kandji, Mosyle, or Apple Business Manager can click 'Export MDM (.mobileconfig)' to deploy zero-touch Full Disk Access across supervised Macs.")
                    Text("• Apple Silicon Host USB Accessories: In Privacy & Security → 'Allow accessories to connect', choose 'Always' so plugging in target Macs never pauses on an approval prompt.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            } label: {
                Label("How One-Time Bench Permissions Work", systemImage: "questionmark.circle")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(4)
        }
    }

    private func icon(for state: PermissionGrantState) -> String {
        switch state {
        case .granted: return "checkmark.shield.fill"
        case .notDetermined: return "questionmark.circle.fill"
        case .actionRequired: return "exclamationmark.triangle.fill"
        case .unavailable: return "slash.circle.fill"
        }
    }

    private func color(for state: PermissionGrantState) -> Color {
        switch state {
        case .granted: return .green
        case .notDetermined: return .secondary
        case .actionRequired: return .orange
        case .unavailable: return .secondary
        }
    }
}
