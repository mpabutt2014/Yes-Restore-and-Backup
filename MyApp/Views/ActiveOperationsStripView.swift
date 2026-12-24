//
//  ActiveOperationsStripView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

/// Persistent compact strip displaying all simultaneously active bench operations AND
/// completed "Ready to Unplug" devices across TDM Restore, Backup/Library, Intel T2 DFU,
/// Apple Silicon M-Series DFU, Rescue, and Sync.
struct ActiveOperationsStripView: View {
    @Bindable var controller: AppController

    var body: some View {
        VStack(spacing: 0) {
            if controller.hasAnyActiveOperation {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("\(max(1, controller.totalRunningOperationsCount)) Active")
                                .font(.caption.bold())
                                .foregroundStyle(.orange)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.14))
                        .clipShape(Capsule())

                        if controller.internetRecoveryRescue.isActive {
                            opChip(
                                title: "Internet Recovery Rescue",
                                step: controller.internetRecoveryRescue.stage.title,
                                progress: nil,
                                speedText: nil,
                                tint: .pink
                            ) {
                                controller.internetRecoveryRescue.isSheetPresented = true
                            }
                        }

                        ForEach(controller.runningJobs) { job in
                            let isBackupOrLib = job.category != .tdmRestore
                            let targetSection: AppSection = isBackupOrLib ? .backupAndImages : .tdmRestore
                            let canJump = controller.auth.canAccess(targetSection)
                            opChip(
                                title: job.title,
                                step: job.currentStep,
                                progress: job.progress,
                                speedText: job.asActiveJobState().formattedThroughput,
                                tint: isBackupOrLib ? .purple : .blue,
                                interactive: canJump
                            ) {
                                if canJump {
                                    controller.selectJob(job.id)
                                    controller.selectedSection = targetSection
                                }
                            }
                        }

                        ForEach(controller.intelT2DFU.runningJobs) { job in
                            opChip(
                                title: "T2 DFU: \(job.deviceDisplayName)",
                                step: job.currentStep,
                                progress: job.progress,
                                speedText: nil,
                                tint: .orange
                            ) {
                                controller.selectedSection = .intelT2DFU
                            }
                        }

                        ForEach(controller.appleSilicon.runningJobs) { job in
                            opChip(
                                title: "M-Series: \(job.deviceLabel)",
                                step: job.currentStep,
                                progress: job.progress,
                                speedText: nil,
                                tint: .indigo
                            ) {
                                controller.selectedSection = .appleSilicon
                            }
                        }

                        if controller.isSyncingImages, let prog = controller.syncProgress {
                            let speedStr = prog.bytesPerSecond > 500_000
                                ? String(format: "%.0f MB/s", prog.bytesPerSecond / 1_000_000.0)
                                : nil
                            opChip(
                                title: "Library Sync",
                                step: prog.currentFileName,
                                progress: prog.fraction,
                                speedText: speedStr,
                                tint: .teal,
                                interactive: controller.auth.isAdmin
                            ) {
                                if controller.auth.isAdmin {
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

            if !controller.completedReadyToUnplug.isEmpty {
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
                Text("Ready to Unplug (\(controller.completedReadyToUnplug.count))")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.green.opacity(0.14))
            .clipShape(Capsule())

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(controller.completedReadyToUnplug) { item in
                        let tint: Color = item.succeeded ? .green : .red
                        HStack(spacing: 6) {
                            Image(systemName: item.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(tint)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(item.deviceLabel) • \(item.modeLabel)")
                                    .font(.caption.bold())
                                    .lineLimit(1)
                                Text(item.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: 210, alignment: .leading)
                            Button {
                                controller.dismissCompletedDevice(id: item.id)
                            } label: {
                                Label("Unplugged ✓", systemImage: "checkmark")
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: .green, compact: true))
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

            Button {
                controller.completionVoiceEnabled.toggle()
            } label: {
                Image(systemName: controller.completionVoiceEnabled ? "waveform.circle.fill" : "waveform.circle")
                    .foregroundStyle(controller.completionVoiceEnabled ? .blue : .secondary)
            }
            .buttonStyle(.borderless)
            .help(controller.completionVoiceEnabled ? "Spoken completion alerts ON (click to mute voice)" : "Enable spoken voice alerts when restores finish")

            Button("Clear All") {
                controller.clearAllCompletedDevices()
            }
            .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.green.opacity(0.06))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func opChip(
        title: String,
        step: String,
        progress: Double?,
        speedText: String?,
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
                .frame(maxWidth: 215, alignment: .leading)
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
