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
        controller.runningJobs.filter { controller.isJobVisibleToCurrentUser($0) }
    }

    private var visibleT2Jobs: [IntelT2JobState] {
        guard controller.auth.canAccess(.intelT2DFU) else { return [] }
        if controller.auth.isAdmin { return controller.intelT2DFU.runningJobs }
        let currentUser = controller.auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        return controller.intelT2DFU.runningJobs.filter { job in
            let owner = job.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            return owner.isEmpty || (!currentUser.isEmpty && owner.caseInsensitiveCompare(currentUser) == .orderedSame)
        }
    }

    private var visibleMSeriesJobs: [AppleSiliconJobState] {
        guard controller.auth.canAccess(.appleSilicon) else { return [] }
        if controller.auth.isAdmin { return controller.appleSilicon.runningJobs }
        let currentUser = controller.auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        return controller.appleSilicon.runningJobs.filter { job in
            let owner = job.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            return owner.isEmpty || (!currentUser.isEmpty && owner.caseInsensitiveCompare(currentUser) == .orderedSame)
        }
    }

    private var showRescueInMenuBar: Bool {
        controller.internetRecoveryRescue.isActive && controller.auth.canUseInternetRecoveryRescue
    }

    private var showMSeriesOOBEInMenuBar: Bool {
        controller.appleSilicon.isRunningOOBE && controller.auth.canAccess(.appleSilicon)
    }

    private var showMSeriesIPSWDownloadInMenuBar: Bool {
        controller.appleSilicon.isDownloadingIPSW
            && controller.auth.canAccess(.appleSilicon)
            && (controller.auth.isAdmin || controller.auth.canManageBackupAndLibrary)
    }

    private var showT2FirmwareDownloadInMenuBar: Bool {
        controller.intelT2DFU.isDownloadingFirmware
            && controller.auth.canAccess(.intelT2DFU)
            && (controller.auth.isAdmin || controller.auth.canManageBackupAndLibrary)
    }

    private var showContentCacheUpdateInMenuBar: Bool {
        controller.auth.canControlHostContentCache && controller.appleSilicon.isUpdatingContentCache
    }

    private var showSyncInMenuBar: Bool {
        controller.auth.canDeployAndSync && controller.isSyncingImages && controller.syncProgress != nil
    }

    private var visibleCompletedDevices: [CompletedDeviceBannerItem] {
        if controller.auth.isAdmin {
            return controller.completedReadyToUnplug
        }
        return controller.completedReadyToUnplug.filter { item in
            let modeLower = item.modeLabel.lowercased()
            return !modeLower.contains("backup") && !modeLower.contains("asr")
        }
    }

    private var visibleOperationsCount: Int {
        controller.visibleRunningOperationsCount()
    }

    private var hasVisibleActiveOperation: Bool {
        visibleOperationsCount > 0 && (
            showRescueInMenuBar
                || showMSeriesOOBEInMenuBar
                || showMSeriesIPSWDownloadInMenuBar
                || showT2FirmwareDownloadInMenuBar
                || showContentCacheUpdateInMenuBar
                || !visibleRunningJobs.isEmpty
                || !visibleT2Jobs.isEmpty
                || !visibleMSeriesJobs.isEmpty
                || showSyncInMenuBar
        )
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
                if controller.auth.isAuthenticated && controller.isPreventingSleep {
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
                            Text("Sign in to access Mac Restore & Bench controls.")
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
                    if visibleOperationsCount > 0 {
                        statusLine(
                            "Active Operations",
                            value: "\(visibleOperationsCount)",
                            tint: .orange,
                            monospaced: true
                        )
                    }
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

                if controller.auth.canAccess(.updates), let release = controller.availableUpdateRelease {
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

                            if showMSeriesOOBEInMenuBar {
                                clickableJobCard(
                                    title: "Apple Silicon OOBE (SSH)",
                                    step: controller.appleSilicon.oobeCurrentStep.isEmpty
                                        ? "Cleaning user data over SSH…"
                                        : controller.appleSilicon.oobeCurrentStep,
                                    progress: controller.appleSilicon.oobeProgress,
                                    startedAt: controller.appleSilicon.oobeStartedAt,
                                    tint: .purple
                                ) {
                                    controller.appleSilicon.selectedTab = .oobeDataClear
                                    openMain(section: .appleSilicon)
                                }
                            }

                            if showMSeriesIPSWDownloadInMenuBar {
                                clickableJobCard(
                                    title: controller.appleSilicon.ipswDownloadTitle.isEmpty
                                        ? "M-Series IPSW Download"
                                        : controller.appleSilicon.ipswDownloadTitle,
                                    step: controller.appleSilicon.ipswDownloadStep.isEmpty
                                        ? "Downloading macOS IPSW…"
                                        : controller.appleSilicon.ipswDownloadStep,
                                    progress: controller.appleSilicon.ipswDownloadProgress,
                                    startedAt: controller.appleSilicon.ipswDownloadStartedAt,
                                    tint: .teal
                                ) {
                                    controller.appleSilicon.selectedTab = .dfuRestore
                                    openMain(section: .appleSilicon)
                                }
                            }

                            if showT2FirmwareDownloadInMenuBar {
                                clickableJobCard(
                                    title: controller.intelT2DFU.firmwareDownloadTitle.isEmpty
                                        ? "BridgeOS IPSW Download"
                                        : controller.intelT2DFU.firmwareDownloadTitle,
                                    step: controller.intelT2DFU.firmwareDownloadStep.isEmpty
                                        ? "Downloading BridgeOS firmware…"
                                        : controller.intelT2DFU.firmwareDownloadStep,
                                    progress: controller.intelT2DFU.firmwareDownloadProgress,
                                    startedAt: controller.intelT2DFU.firmwareDownloadStartedAt,
                                    tint: .orange
                                ) {
                                    openMain(section: .intelT2DFU)
                                }
                            }

                            if showContentCacheUpdateInMenuBar {
                                Button {
                                    controller.appleSilicon.selectedTab = .noDFUHostCache
                                    openMain(section: .appleSilicon)
                                } label: {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.mini)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("Content Cache Update")
                                                .font(.caption.bold())
                                            Text(
                                                controller.appleSilicon.cacheCurrentStep.isEmpty
                                                    ? "Updating Apple Content Cache…"
                                                    : controller.appleSilicon.cacheCurrentStep
                                            )
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(7)
                                    .background(Color.blue.opacity(0.10))
                                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }

                            ForEach(visibleRunningJobs) { job in
                                runningJobRow(job: job)
                            }

                            ForEach(visibleT2Jobs) { job in
                                let portPrefix = job.portLabel.flatMap { $0.isEmpty ? nil : "\($0) • " } ?? ""
                                clickableJobCard(
                                    title: "\(portPrefix)T2 DFU: \(job.deviceDisplayName)",
                                    step: job.currentStep,
                                    progress: job.progress,
                                    startedAt: job.startedAt,
                                    tint: .orange
                                ) {
                                    openMain(section: .intelT2DFU)
                                }
                            }

                            ForEach(visibleMSeriesJobs) { job in
                                let portPrefix = job.portLabel.flatMap { $0.isEmpty ? nil : "\($0) • " } ?? ""
                                clickableJobCard(
                                    title: "\(portPrefix)M-Series: \(job.deviceLabel)",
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

                if !visibleCompletedDevices.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Label("Ready to Unplug (\(visibleCompletedDevices.count))", systemImage: "cable.connector.slash")
                                .font(.caption2.bold())
                                .foregroundStyle(.green)
                            Spacer()
                            Button("Clear") {
                                for item in visibleCompletedDevices {
                                    controller.dismissCompletedDevice(id: item.id)
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }

                        ForEach(visibleCompletedDevices.prefix(3)) { item in
                            let parsed = splitPortAndDeviceLabel(item)
                            let tint: Color = item.succeeded ? .green : .red
                            HStack(spacing: 6) {
                                Image(systemName: item.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(tint)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        if let port = parsed.portLabel {
                                            Text(port)
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.indigo.opacity(0.16))
                                                .foregroundStyle(.indigo)
                                                .clipShape(Capsule())
                                        }
                                        Text(parsed.cleanDeviceLabel)
                                            .font(.caption2.bold())
                                            .lineLimit(1)
                                    }
                                    Text("\(item.modeLabel) • \(item.detail)")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    controller.dismissCompletedDevice(id: item.id)
                                } label: {
                                    Image(systemName: "checkmark")
                                        .font(.caption2.bold())
                                }
                                .buttonStyle(.bordered)
                                .tint(.green)
                                .controlSize(.mini)
                                .help("Mark unplugged and dismiss")
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(tint.opacity(0.09))
                            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                        }
                    }
                }

                Divider()

                VStack(spacing: 2) {
                    MenuBarActionRow(title: "Open \(AppMetadata.appName)", systemImage: "macwindow") {
                        openMain(section: nil)
                    }
                    if controller.auth.canUseInternetRecoveryRescue && controller.auth.canRunRestore {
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
                    if !controller.auth.canAccess(.backupAndImages) && controller.auth.canAccess(.restoreImages) {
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
                    if controller.auth.isAdmin || controller.auth.canConfigureSettings {
                        MenuBarActionRow(
                            title: controller.completionVoiceEnabled ? "Voice Alerts: ON" : "Voice Alerts: Off",
                            systemImage: controller.completionVoiceEnabled ? "waveform.circle.fill" : "waveform.circle",
                            tint: controller.completionVoiceEnabled ? .blue : nil
                        ) {
                            controller.completionVoiceEnabled.toggle()
                        }
                    }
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
                    MenuBarActionRow(
                        title: "Sign Out (\(controller.auth.currentUsername))",
                        systemImage: "rectangle.portrait.and.arrow.right"
                    ) {
                        if visibleOperationsCount > 0 {
                            openMain(section: nil)
                        }
                        controller.requestSignOut()
                    }
                }
            }

            Divider()

            MenuBarActionRow(
                title: (controller.auth.isAuthenticated && visibleOperationsCount > 0)
                    ? "Quit (Operations Running)…"
                    : "Quit \(AppMetadata.appName)",
                systemImage: "power",
                tint: (controller.auth.isAuthenticated && visibleOperationsCount > 0) ? .orange : nil
            ) {
                NSApp.terminate(nil)
            }
        }
        .padding(12)
        .frame(width: 318)
    }

    private func splitPortAndDeviceLabel(_ item: CompletedDeviceBannerItem) -> (portLabel: String?, cleanDeviceLabel: String) {
        if let range = item.deviceLabel.range(of: " — ") {
            let prefix = String(item.deviceLabel[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rest = String(item.deviceLabel[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty && !rest.isEmpty {
                return (prefix, rest)
            }
        }
        for segment in item.detail.components(separatedBy: CharacterSet(charactersIn: "|;")) {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("port=") {
                let value = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    return (value, item.deviceLabel)
                }
            }
        }
        return (nil, item.deviceLabel)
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
        let canCancel: Bool = {
            if controller.auth.isAdmin { return true }
            let currentUser = controller.auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            let jobOwner = job.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            return job.ownerRole == .standard
                && !currentUser.isEmpty
                && jobOwner.caseInsensitiveCompare(currentUser) == .orderedSame
        }()
        let portPrefix = job.portLabel.flatMap { $0.isEmpty ? nil : "\($0) • " } ?? ""

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if canJump {
                    Button {
                        controller.selectJob(job.id)
                        openMain(section: targetSection)
                    } label: {
                        Text("\(portPrefix)\(job.title)")
                            .font(.caption.bold())
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("\(portPrefix)\(job.title)")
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
