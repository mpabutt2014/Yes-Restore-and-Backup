//
//  PermissionsView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct PermissionsView: View {
    @Bindable var controller: AppController

    private var summary: (granted: Int, total: Int) {
        PermissionManagerService.computeReadinessSummary(items: controller.managedPermissions)
    }

    private var fdaGranted: Bool {
        controller.managedPermissions.first(where: { $0.id == .fullDiskAccess })?.state == .granted
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                readinessHeaderCard
                oneTimeZeroPromptCard

                if let msg = controller.permissionStatusMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.blue)
                        Text(msg)
                            .font(.callout)
                        Spacer()
                        Button("Dismiss") { controller.permissionStatusMessage = nil }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                    .padding(10)
                    .background(Color.blue.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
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
                    Task { await controller.refreshPermissions() }
                } label: {
                    Label("Re-Check All", systemImage: "arrow.clockwise")
                }
            }
        }
        .task {
            await controller.refreshPermissions()
        }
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
            }
            .padding(6)
        }
    }

    private var oneTimeZeroPromptCard: some View {
        let active = controller.isZeroPromptAccessActive
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: active ? "checkmark.seal.fill" : "key.radiowaves.forward.fill")
                        .font(.title)
                        .foregroundStyle(active ? .green : .blue)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("One-Time Zero-Prompt Access")
                                .font(.headline)
                            Text(active ? "ACTIVE — ZERO PROMPTS" : "NOT ENABLED")
                                .font(.caption2.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background((active ? Color.green : Color.orange).opacity(0.16))
                                .foregroundStyle(active ? .green : .orange)
                                .clipShape(Capsule())
                        }
                        Text(
                            active
                            ? "All TDM restores, backups, EFI Boot repairs, VDM DFU restarts, and Content Cache actions run silently with zero password prompts while keeping Full Disk Access."
                            : "Enter your macOS admin password ONCE to install our root-owned, visudo-validated whitelisted runner. You will never be prompted for a password during backup or restore again."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if active {
                        Button(role: .destructive) {
                            Task { await controller.revokeZeroPromptAccess() }
                        } label: {
                            Label(controller.isConfiguringZeroPrompt ? "Revoking…" : "Revoke Access", systemImage: "xmark.shield")
                        }
                        .controlSize(.regular)
                        .disabled(controller.isConfiguringZeroPrompt || controller.hasAnyActiveOperation)
                        .help(controller.hasAnyActiveOperation ? "Wait for active jobs to complete before revoking Zero-Prompt access." : "Revoke Zero-Prompt root runner")
                    } else {
                        Button {
                            Task { await controller.enableZeroPromptAccess() }
                        } label: {
                            Label(controller.isConfiguringZeroPrompt ? "Enabling…" : "Enable One-Time Access", systemImage: "bolt.shield.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(controller.isConfiguringZeroPrompt)
                    }
                }

                Divider()

                HStack(spacing: 16) {
                    setupStepBadge(
                        step: "1",
                        title: "Full Disk Access",
                        done: fdaGranted,
                        actionTitle: "Open Settings"
                    ) {
                        controller.openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
                    }
                    setupStepBadge(
                        step: "2",
                        title: "Zero-Prompt Root",
                        done: active,
                        actionTitle: active ? "Verified" : "Enable Now"
                    ) {
                        if !active {
                            Task { await controller.enableZeroPromptAccess() }
                        }
                    }
                    setupStepBadge(
                        step: "3",
                        title: "USB Accessories: Always",
                        done: false,
                        actionTitle: "Verify in Privacy Settings"
                    ) {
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
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(done ? Color.green.opacity(0.2) : Color.orange.opacity(0.18))
                    .frame(width: 24, height: 24)
                if done {
                    Image(systemName: "checkmark")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                } else {
                    Text(step)
                        .font(.caption.bold())
                        .foregroundStyle(.orange)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.bold())
                Button(actionTitle, action: action)
                    .buttonStyle(.link)
                    .font(.caption2)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 8))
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
                    Text(item.state.rawValue)
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(color(for: item.state).opacity(0.16))
                        .foregroundStyle(color(for: item.state))
                        .clipShape(Capsule())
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
                if item.id == .notifications && item.canRequestDirectly {
                    Button(controller.isRequestingNotifications ? "Requesting…" : "Request") {
                        Task { await controller.requestNotificationPermission() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(controller.isRequestingNotifications)
                }

                if item.id == .adminAutomation {
                    if !controller.isZeroPromptAccessActive {
                        Button(controller.isConfiguringZeroPrompt ? "Enabling…" : "Enable One-Time") {
                            Task { await controller.enableZeroPromptAccess() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(controller.isConfiguringZeroPrompt || item.state == .unavailable)
                    }
                    Button {
                        Task { await controller.testAdministratorElevation() }
                    } label: {
                        Text(controller.isTestingAdminAuth ? "Testing…" : "Verify Root")
                    }
                    .controlSize(.small)
                    .disabled(controller.isTestingAdminAuth || item.state == .unavailable)
                }

                if item.id == .cliExecutables && item.canAutoFix {
                    Button(controller.isRepairingCLI ? "Repairing…" : "Repair (+x)") {
                        Task { await controller.repairCLIExecutablePermissions() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(controller.isRepairingCLI)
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
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var usbAndFdaGuidanceCard: some View {
        GroupBox("One-Time Bench Setup Checklist") {
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Full Disk Access: Click 'Open Settings' above, drag 'Yes Restore & Backup.app' into Full Disk Access, and toggle ON (one time only).")
                Text("2. Zero-Prompt Root Access: Click 'Enable One-Time Access' above once. We install a root-owned whitelisted runner at /Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner with a visudo-validated rule — revoke anytime in 1 click.")
                Text("3. Zero USB Popups (Apple Silicon Host): In System Settings → Privacy & Security → 'Allow accessories to connect', choose 'Always' so plugging in target Macs never shows a macOS 'Allow accessory?' popup.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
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
        case .notDetermined: return .blue
        case .actionRequired: return .orange
        case .unavailable: return .secondary
        }
    }
}
