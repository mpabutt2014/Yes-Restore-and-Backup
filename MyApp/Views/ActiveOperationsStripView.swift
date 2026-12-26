//
//  ActiveOperationsStripView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

/// Persistent compact strip displaying all simultaneously active bench operations AND
/// completed "Ready to Unplug" devices across TDM Restore, Backup/Library, Intel T2 DFU,
/// Apple Silicon M-Series DFU, OOBE SSH, IPSW Downloads, Content Cache, Rescue, and Sync.
struct ActiveOperationsStripView: View {
    @Bindable var controller: AppController

    private var visibleRunningJobs: [ParallelJobState] {
        controller.runningJobs.filter { controller.isJobVisibleToCurrentUser($0) }
    }

    private var showRescue: Bool {
        controller.internetRecoveryRescue.isActive && controller.auth.canUseInternetRecoveryRescue
    }

    private var showMSeriesOOBE: Bool {
        controller.appleSilicon.isRunningOOBE && controller.auth.canAccess(.appleSilicon)
    }

    private var showMSeriesIPSWDownload: Bool {
        controller.appleSilicon.isDownloadingIPSW
            && controller.auth.canAccess(.appleSilicon)
            && (controller.auth.isAdmin || controller.auth.canManageBackupAndLibrary)
    }

    private var showT2FirmwareDownload: Bool {
        controller.intelT2DFU.isDownloadingFirmware
            && controller.auth.canAccess(.intelT2DFU)
            && (controller.auth.isAdmin || controller.auth.canManageBackupAndLibrary)
    }

    private var showContentCacheUpdate: Bool {
        controller.auth.canControlHostContentCache && controller.appleSilicon.isUpdatingContentCache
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

    private var showSync: Bool {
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

    private var visibleActiveCount: Int {
        controller.visibleRunningOperationsCount()
    }

    var body: some View {
        VStack(spacing: 0) {
            if visibleActiveCount > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("\(visibleActiveCount) Active")
                                .font(.caption.bold())
                                .foregroundStyle(.orange)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.14))
                        .clipShape(Capsule())
                        .accessibilityLabel("\(visibleActiveCount) active operations")

                        if showRescue {
                            opChip(
                                title: "Internet Recovery Rescue",
                                step: controller.internetRecoveryRescue.stage.title,
                                progress: nil,
                                speedText: nil,
                                portLabel: nil,
                                tint: .pink
                            ) {
                                controller.internetRecoveryRescue.isSheetPresented = true
                            }
                        }

                        if showMSeriesOOBE {
                            opChip(
                                title: "Apple Silicon OOBE (SSH)",
                                step: controller.appleSilicon.oobeCurrentStep.isEmpty
                                    ? "Cleaning user data over SSH…"
                                    : controller.appleSilicon.oobeCurrentStep,
                                progress: controller.appleSilicon.oobeProgress,
                                speedText: nil,
                                portLabel: nil,
                                tint: .purple
                            ) {
                                controller.appleSilicon.selectedTab = .oobeDataClear
                                controller.selectedSection = .appleSilicon
                            }
                        }

                        if showMSeriesIPSWDownload {
                            opChip(
                                title: controller.appleSilicon.ipswDownloadTitle.isEmpty
                                    ? "M-Series IPSW Download"
                                    : controller.appleSilicon.ipswDownloadTitle,
                                step: controller.appleSilicon.ipswDownloadStep.isEmpty
                                    ? "Downloading macOS IPSW…"
                                    : controller.appleSilicon.ipswDownloadStep,
                                progress: controller.appleSilicon.ipswDownloadProgress,
                                speedText: nil,
                                portLabel: nil,
                                tint: .teal
                            ) {
                                controller.appleSilicon.selectedTab = .dfuRestore
                                controller.selectedSection = .appleSilicon
                            }
                        }

                        if showT2FirmwareDownload {
                            opChip(
                                title: controller.intelT2DFU.firmwareDownloadTitle.isEmpty
                                    ? "BridgeOS IPSW Download"
                                    : controller.intelT2DFU.firmwareDownloadTitle,
                                step: controller.intelT2DFU.firmwareDownloadStep.isEmpty
                                    ? "Downloading BridgeOS firmware…"
                                    : controller.intelT2DFU.firmwareDownloadStep,
                                progress: controller.intelT2DFU.firmwareDownloadProgress,
                                speedText: nil,
                                portLabel: nil,
                                tint: .orange
                            ) {
                                controller.selectedSection = .intelT2DFU
                            }
                        }

                        if showContentCacheUpdate {
                            opChip(
                                title: "Content Cache Update",
                                step: controller.appleSilicon.cacheCurrentStep.isEmpty
                                    ? "Updating Apple Content Cache…"
                                    : controller.appleSilicon.cacheCurrentStep,
                                progress: nil,
                                speedText: nil,
                                portLabel: nil,
                                tint: .blue,
                                interactive: controller.auth.canAccess(.appleSilicon)
                            ) {
                                controller.appleSilicon.selectedTab = .noDFUHostCache
                                controller.selectedSection = .appleSilicon
                            }
                        }

                        ForEach(visibleRunningJobs) { job in
                            let isBackupOrLib = job.category != .tdmRestore
                            let targetSection: AppSection = isBackupOrLib ? .backupAndImages : .tdmRestore
                            let canJump = controller.auth.canAccess(targetSection)
                            opChip(
                                title: job.title,
                                step: job.currentStep,
                                progress: job.progress,
                                speedText: job.asActiveJobState().formattedThroughput,
                                portLabel: job.portLabel,
                                tint: isBackupOrLib ? .purple : .blue,
                                interactive: canJump
                            ) {
                                if canJump {
                                    controller.selectJob(job.id)
                                    controller.selectedSection = targetSection
                                }
                            }
                        }

                        ForEach(visibleT2Jobs) { job in
                            opChip(
                                title: "T2 DFU: \(job.deviceDisplayName)",
                                step: job.currentStep,
                                progress: job.progress,
                                speedText: nil,
                                portLabel: job.portLabel,
                                tint: .orange
                            ) {
                                controller.selectedSection = .intelT2DFU
                            }
                        }

                        ForEach(visibleMSeriesJobs) { job in
                            opChip(
                                title: "M-Series: \(job.deviceLabel)",
                                step: job.currentStep,
                                progress: job.progress,
                                speedText: nil,
                                portLabel: job.portLabel,
                                tint: .indigo
                            ) {
                                controller.selectedSection = .appleSilicon
                            }
                        }

                        if showSync, let prog = controller.syncProgress {
                            let speedStr = prog.bytesPerSecond > 500_000
                                ? String(format: "%.0f MB/s", prog.bytesPerSecond / 1_000_000.0)
                                : nil
                            opChip(
                                title: "Library Sync",
                                step: prog.currentFileName,
                                progress: prog.fraction,
                                speedText: speedStr,
                                portLabel: nil,
                                tint: .teal,
                                interactive: controller.auth.canDeployAndSync
                            ) {
                                if controller.auth.canDeployAndSync {
                                    controller.selectedSection = .dashboard
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                }
                .background(.regularMaterial)
                .overlay(alignment: .bottom) {
                    Divider()
                }
            }

            if !visibleCompletedDevices.isEmpty {
                readyToUnplugStrip
            }
        }
    }

    private var readyToUnplugStrip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "cable.connector.slash")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
                Text("Ready to Unplug (\(visibleCompletedDevices.count))")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.green.opacity(0.14))
            .clipShape(Capsule())

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(visibleCompletedDevices) { item in
                        let parsed = splitPortAndDeviceLabel(item)
                        let tint: Color = item.succeeded ? .green : .red
                        HStack(spacing: 6) {
                            Image(systemName: item.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(tint)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    if let port = parsed.portLabel {
                                        StatusPill(text: port, icon: "cable.connector", tint: .indigo)
                                    }
                                    Text("\(parsed.cleanDeviceLabel) • \(item.modeLabel)")
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                }
                                Text(item.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: 250, alignment: .leading)
                            Button {
                                controller.dismissCompletedDevice(id: item.id)
                            } label: {
                                Label("Unplugged ✓", systemImage: "checkmark")
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: .green, compact: true))
                            .accessibilityLabel("Mark \(parsed.cleanDeviceLabel) unplugged and dismiss")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(tint.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                                .stroke(tint.opacity(0.28), lineWidth: 1)
                        )
                    }
                }
            }

            if controller.auth.isAdmin || controller.auth.canConfigureSettings {
                Button {
                    controller.completionVoiceEnabled.toggle()
                } label: {
                    Image(systemName: controller.completionVoiceEnabled ? "waveform.circle.fill" : "waveform.circle")
                        .foregroundStyle(controller.completionVoiceEnabled ? .blue : .secondary)
                }
                .buttonStyle(.borderless)
                .help(controller.completionVoiceEnabled ? "Spoken completion alerts ON (click to mute voice)" : "Enable spoken voice alerts when restores finish")
                .accessibilityLabel(controller.completionVoiceEnabled ? "Mute spoken completion alerts" : "Enable spoken completion alerts")
            }

            Button("Clear All") {
                if controller.auth.isAdmin {
                    controller.clearAllCompletedDevices()
                } else {
                    for item in visibleCompletedDevices {
                        controller.dismissCompletedDevice(id: item.id)
                    }
                }
            }
            .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
            .accessibilityLabel("Clear all ready to unplug items")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.green.opacity(0.06))
        .overlay(alignment: .bottom) {
            Divider()
        }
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

    private func opChip(
        title: String,
        step: String,
        progress: Double?,
        speedText: String?,
        portLabel: String?,
        tint: Color,
        interactive: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        if let port = portLabel, !port.isEmpty {
                            Text(port)
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(tint.opacity(0.18))
                                .foregroundStyle(tint)
                                .clipShape(Capsule())
                        }
                        Text(title)
                            .font(.caption.bold())
                            .lineLimit(1)
                        if let progress {
                            Text("\(Int((max(0, min(1, progress)) * 100.0).rounded()))%")
                                .font(.caption2.bold().monospacedDigit())
                                .foregroundStyle(tint)
                        }
                        if let speedText {
                            Text(speedText)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !step.isEmpty {
                        Text(step)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: 230, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                    .stroke(tint.opacity(0.28), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!interactive)
    }
}
