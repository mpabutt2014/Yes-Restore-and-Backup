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
            HStack {
                Image(systemName: "externaldrive.connected.to.line.below.fill")
                    .foregroundStyle(.blue)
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
                Text("TDM Eligible Disks:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(controller.tdmCandidateDisks.count)")
                    .font(.caption.bold().monospacedDigit())
            }

            HStack {
                Text("Permissions:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(controller.permissionsActionRequiredCount == 0
                     ? "All Ready"
                     : "\(controller.permissionsActionRequiredCount) Attention")
                    .font(.caption.bold())
                    .foregroundStyle(controller.permissionsActionRequiredCount == 0 ? .green : .orange)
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

            if controller.activeJob.isRunning {
                VStack(alignment: .leading, spacing: 4) {
                    Text(controller.activeJob.title)
                        .font(.caption.bold())
                    ProgressView(value: controller.activeJob.progress)
                    Text(controller.activeJob.currentStep)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(6)
                .background(Color.accentColor.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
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

            Button("Rescan Disks & Images") {
                Task { await controller.refreshAll() }
            }

            Divider()

            Button("Quit") {
                NSApp.terminate(nil)
            }
        }
        .padding(12)
        .frame(width: 265)
    }
}
