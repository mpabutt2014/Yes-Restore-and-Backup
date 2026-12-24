//
//  ActiveOperationsStripView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

/// Persistent compact strip displaying all simultaneously active bench operations across
/// TDM Restore, Backup/Library, Intel T2 DFU, Apple Silicon M-Series DFU, Rescue, and Sync.
struct ActiveOperationsStripView: View {
    @Bindable var controller: AppController

    var body: some View {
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
                            tint: .indigo
                        ) {
                            controller.selectedSection = .appleSilicon
                        }
                    }

                    if controller.isSyncingImages, let prog = controller.syncProgress {
                        opChip(
                            title: "Library Sync",
                            step: prog.currentFileName,
                            progress: prog.fraction,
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
    }

    private func opChip(
        title: String,
        step: String,
        progress: Double?,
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
                    }
                    if !step.isEmpty {
                        Text(step)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: 190, alignment: .leading)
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
