//
//  MenuBarMonitorView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI

struct MenuBarMonitorView: View {
    @Bindable var controller: AppController
    @Environment(\.openWindow) private var openWindow
    @State private var confirmCancelJobID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image("AppLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(AppMetadata.appName)
                        .font(.headline)
                    Text("v\(AppUpdateService.currentAppVersion) • by \(AppMetadata.author)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if controller.isPreventingSleep {
                    StatusPill(text: "Awake", icon: "bolt.shield.fill", tint: .green)
                        .help("Host Mac sleep prevented while operations run")
                }
            }

            Divider()

            if !controller.auth.isAuthenticated {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sign In Required")
                                .font(.callout.bold())
                            Text(
                                controller.hasAnyActiveOperation
                                    ? "\(max(1, controller.totalRunningOperationsCount)) background operation(s) running safely."
                                    : "Sign in to access Mac Restore & Bench controls."
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))

                    MenuBarActionRow(title: "Open Sign-In Window…", systemImage: "person.badge.key.fill", tint: .accentColor) {
                        openMain(section: nil)
                    }
                }
            } else {
                VStack(spacing: 5) {
                    if let user = controller.auth.currentUser {
                        statusLine(
                            "Signed In",
                            value: "\(user.effectiveDisplayName) (\(user.role.shortBadge))",
                            tint: user.role == .admin ? .indigo : .teal
                        )
                    }
                    if controller.auth.isAdmin {
                        statusLine("Workspace", value: URL(fileURLWithPath: controller.activeDrivePath).lastPathComponent)
                    }
                    statusLine(
                        "Connected (TDM / T2 / M)",
                        value: "\(controller.tdmCandidateDisks.count) / \(controller.intelT2DFU.devices.count) / \(controller.appleSilicon.devices.count)",
                        monospaced: true
                    )
                    if !controller.auth.isAdmin {
                        let ipswTotal = controller.intelT2DFU.localIPSWs.count + controller.appleSilicon.localIPSWs.count
                        statusLine(
                            "Restore Images",
                            value: "\(controller.images.count) DMGs • \(ipswTotal) IPSWs",
                            tint: .teal,
                            monospaced: true
                        )
                    }
                    if controller.auth.isAdmin {
                        statusLine(
                            "Zero-Prompt Access",
                            value: controller.isZeroPromptAccessActive ? "Active" : "Setup Needed",
                            tint: controller.isZeroPromptAccessActive ? .green : .orange
                        )
                        statusLine(
                            "Permissions",
                            value: controller.managedPermissions.isEmpty
                                ? "Checking…"
                                : (controller.permissionsActionRequiredCount == 0 ? "All Ready" : "\(controller.permissionsActionRequiredCount) Attention"),
                            tint: controller.managedPermissions.isEmpty
                                ? .secondary
                                : (controller.permissionsActionRequiredCount == 0 ? .green : .orange)
                        )
                    }
                }

                if controller.auth.isAdmin, let release = controller.availableUpdateRelease {
                    Button {
                        openMain(section: .updates)
                    } label: {
                        Label("Update Available: v\(release.version)", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if controller.hasAnyActiveOperation {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                if controller.internetRecoveryRescue.isActive {
                                    Button {
                                        openMain(section: controller.selectedSection)
                                        controller.internetRecoveryRescue.isSheetPresented = true
                                    } label: {
                                        HStack(spacing: 8) {
                                            ProgressView().controlSize(.mini)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text("Internet Recovery Rescue")
                                                    .font(.caption.bold())
                                                Text(controller.internetRecoveryRescue.stage.title)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(7)
                                        .background(Color.pink.opacity(0.11))
                                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }

                                ForEach(controller.runningJobs) { job in
                                    runningJobRow(job: job, now: context.date)
                                }

                                ForEach(controller.intelT2DFU.runningJobs) { job in
                                    clickableJobCard(
                                        title: "T2 DFU: \(job.deviceDisplayName)",
                                        step: job.currentStep,
                                        progress: job.progress,
                                        elapsed: OperationStageMapper.formatElapsed(startedAt: job.startedAt, completedAt: nil, now: context.date),
                                        tint: .orange
                                    ) {
                                        openMain(section: .intelT2DFU)
                                    }
                                }

                                ForEach(controller.appleSilicon.runningJobs) { job in
                                    clickableJobCard(
                                        title: "M-Series: \(job.deviceLabel)",
                                        step: job.currentStep,
                                        progress: job.progress,
                                        elapsed: OperationStageMapper.formatElapsed(startedAt: job.startedAt, completedAt: nil, now: context.date),
                                        tint: .indigo
                                    ) {
                                        openMain(section: .appleSilicon)
                                    }
                                }

                                if controller.auth.isAdmin, controller.isSyncingImages, let prog = controller.syncProgress {
                                    clickableJobCard(
                                        title: "Library Sync (\(prog.completedFiles)/\(max(1, prog.totalFiles)))",
                                        step: prog.currentFileName,
                                        progress: prog.fraction,
                                        elapsed: nil,
                                        tint: .teal
                                    ) {
                                        openMain(section: .dashboard)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 205)
                    }
                }

                Divider()

                VStack(spacing: 2) {
                    MenuBarActionRow(title: "Open \(AppMetadata.appName)", systemImage: "macwindow") {
                        openMain(section: nil)
                    }
                    MenuBarActionRow(
                        title: "Internet Recovery Rescue…",
                        systemImage: "wand.and.stars.inverse",
                        tint: .pink
                    ) {
                        openMain(section: nil)
                        controller.internetRecoveryRescue.openWizard(origin: controller.selectedSection == .intelT2DFU ? .intelT2DFU : .tdmRestore, app: controller)
                    }
                    if !controller.auth.isAdmin {
                        MenuBarActionRow(
                            title: "Restore Images…",
                            systemImage: "opticaldiscdrive.fill",
                            tint: .teal
                        ) {
                            openMain(section: .restoreImages)
                        }
                    }
                    MenuBarActionRow(
                        title: controller.isRefreshingDisks ? "Rescanning Disks & Devices…" : "Rescan Disks & Devices",
                        systemImage: "arrow.clockwise",
                        disabled: controller.isRefreshingDisks
                    ) {
                        Task { await controller.refreshAll() }
                    }
                    if controller.auth.isAdmin {
                        MenuBarActionRow(
                            title: "Permission Manager",
                            systemImage: "lock.shield",
                            tint: controller.permissionsActionRequiredCount > 0 ? .orange : nil,
                            badge: controller.permissionsActionRequiredCount > 0 ? "\(controller.permissionsActionRequiredCount)" : nil
                        ) {
                            openMain(section: .permissions)
                        }
                        MenuBarActionRow(
                            title: "Check for Updates…",
                            systemImage: "arrow.down.app",
                            disabled: controller.isUpdating
                        ) {
                            openMain(section: .updates)
                            Task { await controller.checkForUpdates(userInitiated: true) }
                        }
                    }
                    MenuBarActionRow(
                        title: "Log Out (\(controller.auth.currentUsername))",
                        systemImage: "rectangle.portrait.and.arrow.right"
                    ) {
                        controller.logoutCurrentUser()
                    }
                }
            }

            Divider()

            MenuBarActionRow(
                title: controller.hasAnyActiveOperation ? "Quit (Operations Running)…" : "Quit \(AppMetadata.appName)",
                systemImage: "power",
                tint: controller.hasAnyActiveOperation ? .orange : nil
            ) {
                NSApp.terminate(nil)
            }
        }
        .padding(12)
        .frame(width: 318)
    }

    private func openMain(section: AppSection?) {
        if let section, controller.auth.canAccess(section) {
            controller.selectedSection = section
        }
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }

    private func statusLine(_ label: String, value: String, tint: Color = .primary, monospaced: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(monospaced ? .caption.bold().monospacedDigit() : .caption.bold())
                .foregroundStyle(tint)
                .lineLimit(1)
        }
    }

    private func clickableJobCard(
        title: String,
        step: String,
        progress: Double,
        elapsed: String?,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.caption.bold())
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int((max(0, min(1, progress)) * 100.0).rounded()))%")
                        .font(.caption2.monospacedDigit().bold())
                        .foregroundStyle(tint)
                }
                ProgressView(value: max(0, min(1, progress))).tint(tint)
                HStack {
                    Text(step)
                        .lineLimit(1)
                    Spacer()
                    if let elapsed {
                        Text(elapsed).monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(7)
            .background(tint.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func runningJobRow(job: ParallelJobState, now: Date) -> some View {
        let isCancelling = controller.cancellingJobIDs.contains(job.id)
        let targetSection: AppSection = job.category == .tdmRestore ? .tdmRestore : .backupAndImages
        let elapsed = OperationStageMapper.formatElapsed(startedAt: job.startedAt, completedAt: nil, now: now)

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Button {
                    controller.selectJob(job.id)
                    openMain(section: targetSection)
                } label: {
                    Text(job.title)
                        .font(.caption.bold())
                        .lineLimit(1)
                }
                .buttonStyle(.plain)

                Spacer()

                Text("\(Int((max(0, min(1, job.progress)) * 100.0).rounded()))%")
                    .font(.caption2.monospacedDigit().bold())
                    .foregroundStyle(Color.accentColor)

                if confirmCancelJobID == job.id {
                    Button("Stop?") {
                        confirmCancelJobID = nil
                        Task { await controller.cancelJob(id: job.id) }
                    }
                    .font(.caption2.bold())
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.mini)
                    .disabled(isCancelling)
                } else {
                    Button {
                        confirmCancelJobID = job.id
                        Task {
                            try? await Task.sleep(for: .seconds(3.5))
                            if confirmCancelJobID == job.id {
                                confirmCancelJobID = nil
                            }
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(isCancelling ? Color.secondary : Color.red.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .disabled(isCancelling)
                    .help(isCancelling ? "Cancelling…" : "Click to confirm cancelling this job")
                }
            }
            ProgressView(value: max(0, min(1, job.progress)))
            HStack {
                Text(job.currentStep)
                    .lineLimit(1)
                Spacer()
                if let elapsed {
                    Text(elapsed).monospacedDigit()
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(7)
        .background(Color.accentColor.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
    }
}
