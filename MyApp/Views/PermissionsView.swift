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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                readinessHeaderCard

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

                fdaGuidanceCard
            }
            .padding(20)
        }
        .navigationTitle("Permission Manager")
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
                        Text("Manage macOS privacy, disk access, administrator elevation, and CLI execution permissions in one place.")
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
                    Button {
                        Task { await controller.testAdministratorElevation() }
                    } label: {
                        Text(controller.isTestingAdminAuth ? "Testing…" : "Test Admin Auth")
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
                    .disabled(controller.hasRunningJob)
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

    private var fdaGuidanceCard: some View {
        GroupBox("Quick Full Disk Access Setup") {
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Click 'Open Settings' on Full Disk Access above.")
                Text("2. Click 'Reveal App in Finder' in the toolbar and drag 'Yes Restore & Backup.app' into the Full Disk Access list (or toggle it ON).")
                Text("3. Return here and click 'Re-Check All' to confirm all permissions are green.")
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
