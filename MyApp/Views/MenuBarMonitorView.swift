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

    private var visibleRunningJobs: [ParallelJobState] {
        if controller.auth.isAdmin {
            return controller.runningJobs
        }
        return controller.runningJobs.filter { job in
            job.category == .tdmRestore || job.ownerRole == .standard
        }
    }

    private var visibleT2Jobs: [IntelT2JobState] {
        controller.auth.canAccess(.intelT2DFU) ? controller.intelT2DFU.runningJobs : []
    }

    private var visibleMSeriesJobs: [AppleSiliconJobState] {
        controller.auth.canAccess(.appleSilicon) ? controller.appleSilicon.runningJobs : []
    }

    private var showRescueInMenuBar: Bool {
        controller.internetRecoveryRescue.isActive && controller.auth.canAccess(.tdmRestore)
    }

    private var showSyncInMenuBar: Bool {
        controller.auth.isAdmin && controller.isSyncingImages && controller.syncProgress != nil
    }

    private var hasVisibleActiveOperation: Bool {
        showRescueInMenuBar
            || !visibleRunningJobs.isEmpty
            || !visibleT2Jobs.isEmpty
            || !visibleMSeriesJobs.isEmpty
            || showSyncInMenuBar
    }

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

                if controller.auth.isAdmin, controller.auth.canAccess(.updates), let release = controller.availableUpdateRelease {
                    Button {
                        openMain(section: .updates)
                    } label: {
                        Label("Update Available: v\(release.version)", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if hasVisibleActiveOperation {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if showRescueInMenuBar {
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

                            ForEach(visibleRunningJobs) { job in
                                runningJobRow(job: job)
                            }

                            ForEach(visibleT2Jobs) { job in
                                clickableJobCard(
                                    title: "T2 DFU: \(job.deviceDisplayName)",
                                    step: job.currentStep,
                                    progress: job.progress,
                                    startedAt: job.startedAt,
                                    tint: .orange
                                ) {
                                    openMain(section: .intelT2DFU)
                                }
                            }

                            ForEach(visibleMSeriesJobs) { job in
                                clickableJobCard(
                                    title: "M-Series: \(job.deviceLabel)",
                                    step: job.currentStep,
                                    progress: job.progress,
                                    startedAt: job.startedAt,
                                    tint: .indigo
                                ) {
                                    openMain(section: .appleSilicon)
                                }
                            }

                            if showSyncInMenuBar, let prog = controller.syncProgress {
                                clickableJobCard(
                                    title: "Library Sync (\(prog.completedFiles)/\(max(1, prog.totalFiles)))",
                                    step: prog.currentFileName,
                                    progress: prog.fraction,
                                    startedAt: nil,
                                    tint: .teal
                                ) {
                                    openMain(section: .dashboard)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 205)
                }

                Divider()

                VStack(spacing: 2) {
                    MenuBarActionRow(title: "Open \(AppMetadata.appName)", systemImage: "macwindow") {
                        openMain(section: nil)
                    }
                    if controller.auth.canAccess(.tdmRestore) {
                        MenuBarActionRow(
                            title: "Internet Recovery Rescue…",
                            systemImage: "wand.and.stars.inverse",
                            tint: .pink
                        ) {
                            openMain(section: nil)
                            controller.internetRecoveryRescue.openWizard(
                                origin: controller.selectedSection == .intelT2DFU ? .intelT2DFU : .tdmRestore,
                                app: controller
                            )
                        }
                    }
                    if !controller.auth.isAdmin && controller.auth.canAccess(.restoreImages) {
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
                        if controller.auth.canAccess(.permissions) {
                            MenuBarActionRow(
                                title: "Permission Manager",
                                systemImage: "lock.shield",
                                tint: controller.permissionsActionRequiredCount > 0 ? .orange : nil,
                                badge: controller.permissionsActionRequiredCount > 0 ? "\(controller.permissionsActionRequiredCount)" : nil
                            ) {
                                openMain(section: .permissions)
                            }
                        }
                        if controller.auth.canAccess(.updates) {
                            MenuBarActionRow(
                                title: "Check for Updates…",
                                systemImage: "arrow.down.app",
                                disabled: controller.isUpdating
                            ) {
                                openMain(section: .updates)
                                Task { await controller.checkForUpdates(userInitiated: true) }
                            }
                        }
                    }
                    MenuBarActionRow(
                        title: "Sign Out (\(controller.auth.currentUsername))",
                        systemImage: "rectangle.portrait.and.arrow.right"
                    ) {
                        if controller.hasAnyActiveOperation {
                            openMain(section: nil)
                        }
                        controller.requestSignOut()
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
        if let section, controller.auth.isAuthenticated, controller.auth.canAccess(section) {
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
        startedAt: Date?,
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
                    MenuBarElapsedText(startedAt: startedAt)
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
    private func runningJobRow(job: ParallelJobState) -> some View {
        let isCancelling = controller.cancellingJobIDs.contains(job.id)
        let targetSection: AppSection = job.category == .tdmRestore ? .tdmRestore : .backupAndImages
        let canJump = controller.auth.canAccess(targetSection)
        let canCancel = controller.auth.isAdmin || job.ownerRole == .standard

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if canJump {
                    Button {
                        controller.selectJob(job.id)
                        openMain(section: targetSection)
                    } label: {
                        Text(job.title)
                            .font(.caption.bold())
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(job.title)
                        .font(.caption.bold())
                        .lineLimit(1)
                }

                Spacer()

                Text("\(Int((max(0, min(1, job.progress)) * 100.0).rounded()))%")
                    .font(.caption2.monospacedDigit().bold())
                    .foregroundStyle(Color.accentColor)

                if canCancel {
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
                        .accessibilityLabel("Confirm cancel \(job.title)")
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
                        .accessibilityLabel(isCancelling ? "Cancelling \(job.title)" : "Cancel \(job.title)")
                    }
                }
            }
            ProgressView(value: max(0, min(1, job.progress)))
            HStack {
                Text(job.currentStep)
                    .lineLimit(1)
                Spacer()
                MenuBarElapsedText(startedAt: job.startedAt)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(7)
        .background(Color.accentColor.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
    }
}

/// Isolated 1-second timer leaf so only the elapsed-time text ticks in the Menu Bar popover.
private struct MenuBarElapsedText: View {
    let startedAt: Date?

    var body: some View {
        if let startedAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let elapsed = OperationStageMapper.formatElapsed(
                    startedAt: startedAt,
                    completedAt: nil,
                    now: context.date
                ) {
                    Text(elapsed).monospacedDigit()
                }
            }
        }
    }
}
