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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image("AppLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(AppMetadata.appName)
                        .font(.headline)
                    Text("v\(AppUpdateService.currentAppVersion) • by \(AppMetadata.author)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            HStack {
                Text("Imaging Drive:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(URL(fileURLWithPath: controller.activeDrivePath).lastPathComponent)
                    .font(.caption.bold())
            }

            HStack {
                Text("TDM / T2 DFU / M-Series:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(controller.tdmCandidateDisks.count) / \(controller.intelT2DFU.devices.count) / \(controller.appleSilicon.devices.count)")
                    .font(.caption.bold().monospacedDigit())
            }

            HStack {
                Text("Zero-Prompt Access:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(controller.isZeroPromptAccessActive ? "Active" : "Not Enabled")
                    .font(.caption.bold())
                    .foregroundStyle(controller.isZeroPromptAccessActive ? .green : .orange)
            }

            HStack {
                Text("Permissions:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if controller.managedPermissions.isEmpty {
                    Text("Checking…")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                } else {
                    Text(controller.permissionsActionRequiredCount == 0
                         ? "All Ready"
                         : "\(controller.permissionsActionRequiredCount) Attention")
                        .font(.caption.bold())
                        .foregroundStyle(controller.permissionsActionRequiredCount == 0 ? .green : .orange)
                }
            }

            if controller.isPreventingSleep {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.shield.fill")
                        .foregroundStyle(.green)
                    Text("Awake (Sleep Prevented)")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.green.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            if let release = controller.availableUpdateRelease {
                Button("Update Available: v\(release.version)") {
                    controller.selectedSection = .updates
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if !controller.runningJobs.isEmpty {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(controller.runningJobs) { job in
                                runningJobRow(job: job, now: context.date)
                            }
                        }
                    }
                    .frame(maxHeight: 165)
                }
            }

            Divider()

            Button("Open \(AppMetadata.appName)") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            }

            Button("Permission Manager") {
                controller.selectedSection = .permissions
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            }

            Button("Check for Updates…") {
                controller.selectedSection = .updates
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
                Task { await controller.checkForUpdates(userInitiated: true) }
            }
            .disabled(controller.isUpdating)

            Button("Rescan Disks & Images") {
                Task { await controller.refreshAll() }
            }
            .disabled(controller.isRefreshingDisks)

            Divider()

            Button(controller.hasRunningJob ? "Quit (Jobs Running)…" : "Quit") {
                NSApp.terminate(nil)
            }
        }
        .padding(12)
        .frame(width: 275)
    }

    @ViewBuilder
    private func runningJobRow(job: ParallelJobState, now: Date) -> some View {
        let state = job.asActiveJobState()
        let isCancelling = controller.cancellingJobIDs.contains(job.id)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(job.title)
                    .font(.caption.bold())
                    .lineLimit(1)
                Spacer()
                Text("\(Int(job.progress * 100))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button {
                    Task { await controller.cancelJob(id: job.id) }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(isCancelling ? Color.secondary : Color.red)
                }
                .buttonStyle(.plain)
                .disabled(isCancelling)
                .help(isCancelling ? "Cancelling…" : "Cancel this job")
            }
            ProgressView(value: job.progress)
            HStack {
                Text(job.currentStep)
                    .lineLimit(1)
                Spacer()
                Text(state.formattedElapsed(now: now))
                    .monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(6)
        .background(Color.accentColor.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
