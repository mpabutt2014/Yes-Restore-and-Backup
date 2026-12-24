//
//  AppUpdaterView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct AppUpdaterView: View {
    @Bindable var controller: AppController

    private var isBusyUpdating: Bool {
        if controller.isUpdating { return true }
        switch controller.updateStatus {
        case .checking, .downloading, .verifying, .installing, .readyToRelaunch:
            return true
        case .idle, .upToDate, .updateAvailable, .failed:
            return false
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                currentVersionCard
                statusCard
                feedConfigurationCard
                offlineUpdateCard
            }
            .padding(20)
        }
        .navigationTitle("Auto App Updater")
    }

    private var currentVersionCard: some View {
        GroupBox {
            HStack(spacing: 14) {
                Image("AppLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(AppMetadata.appName)
                        .font(.title3.bold())
                    Text("Installed Version: v\(AppUpdateService.currentAppVersion) (Build \(AppUpdateService.currentAppBuild)) • Developed by \(AppMetadata.author)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let checked = controller.lastUpdateCheckDate {
                        Text("Last checked: \(checked.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button {
                    Task { await controller.checkForUpdates(userInitiated: true) }
                } label: {
                    if case .checking = controller.updateStatus {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Checking…")
                        }
                    } else {
                        Label("Check for Updates", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusyUpdating)
            }
            .padding(6)
        }
    }

    @ViewBuilder
    private var statusCard: some View {
        switch controller.updateStatus {
        case .idle:
            EmptyView()

        case .checking:
            GroupBox {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Checking update feed and imaging drive (\(controller.activeDrivePath)) for newer versions…")
                        .font(.subheadline)
                    Spacer()
                }
                .padding(8)
            }

        case .upToDate(let checkedAt):
            GroupBox {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title3)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("You're Up to Date!")
                            .font(.headline)
                        Text("\(AppMetadata.appName) v\(AppUpdateService.currentAppVersion) is the latest version (checked \(checkedAt.formatted(date: .omitted, time: .shortened))).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(8)
            }

        case .updateAvailable(let release):
            GroupBox("Update Available — Version \(release.version)") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        StatusPill(
                            text: "Source: \(release.sourceLabel)",
                            color: .blue,
                            icon: release.isLocalBundle ? "externaldrive.fill" : "globe"
                        )
                        if let sha = release.expectedSHA256, !sha.isEmpty {
                            StatusPill(text: "SHA-256 Verified", color: .green, icon: "checkmark.shield.fill")
                        }
                        Spacer()
                    }

                    ScrollView {
                        Text(release.releaseNotes)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(maxHeight: 160)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))

                    if controller.hasAnyActiveOperation {
                        InlineNoticeBar(
                            icon: "exclamationmark.triangle.fill",
                            message: "Wait for all active TDM, Intel T2 DFU, M-Series DFU, Rescue, or Sync jobs to finish before installing an update.",
                            tone: .warning
                        )
                    }

                    HStack {
                        Button("Skip Version \(release.version)") {
                            controller.skipUpdateVersion(release.version)
                        }
                        .disabled(isBusyUpdating)
                        Spacer()
                        Button {
                            Task { await controller.installUpdate(release) }
                        } label: {
                            Label(
                                release.isLocalBundle ? "Install & Relaunch" : "Download, Verify & Relaunch",
                                systemImage: "arrow.down.circle.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isBusyUpdating || controller.hasAnyActiveOperation)
                    }
                }
                .padding(6)
            }

        case .downloading(let progress, let version):
            GroupBox("Downloading Version \(version)…") {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: progress)
                    Text("\(Int(progress * 100))% downloaded")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }

        case .verifying(let version):
            GroupBox("Verifying Version \(version)…") {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Validating CryptoKit SHA-256 checksum…")
                    Spacer()
                }
                .padding(6)
            }

        case .installing(let version):
            GroupBox("Installing Version \(version)…") {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Extracting bundle and preparing atomic swap + relaunch…")
                    Spacer()
                }
                .padding(6)
            }

        case .readyToRelaunch(let version):
            GroupBox("Relaunching into Version \(version)…") {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .foregroundStyle(.green)
                    Text("Update staged! Relaunching \(AppMetadata.appName)…")
                    Spacer()
                }
                .padding(6)
            }

        case .failed(let message):
            GroupBox {
                HStack(spacing: 10) {
                    Image(systemName: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Update Check / Install Failed")
                            .font(.subheadline.bold())
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Retry") {
                        Task { await controller.checkForUpdates(userInitiated: true) }
                    }
                    .controlSize(.small)
                    .disabled(isBusyUpdating)
                }
                .padding(6)
            }
        }
    }

    private var feedConfigurationCard: some View {
        GroupBox("Automatic Update Feed (Zero External Dependencies)") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Auto-Check Schedule:")
                        .frame(width: 145, alignment: .trailing)
                    Picker("Auto-Check", selection: $controller.updateFrequency) {
                        ForEach(UpdateCheckFrequency.allCases) { freq in
                            Text(freq.rawValue).tag(freq)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Auto-Check Schedule")
                    .frame(width: 180)
                    Spacer()
                }

                HStack {
                    Text("Update Feed URL:")
                        .frame(width: 145, alignment: .trailing)
                    TextField("https://.../update.json or GitHub Releases API URL", text: $controller.updateFeedURL)
                        .textFieldStyle(.roundedBorder)
                    if controller.updateFeedURL != AppUpdateService.defaultFeedURL {
                        Button("Reset Default") {
                            controller.updateFeedURL = AppUpdateService.defaultFeedURL
                        }
                        .controlSize(.small)
                    }
                }

                Text("Supports custom update.json manifests (with SHA-256 checksum enforcement), GitHub Releases API URLs, and offline builds on \(controller.activeDrivePath).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Button {
                        controller.exportSampleUpdateManifest()
                    } label: {
                        Label("Export Sample update.json", systemImage: "doc.badge.arrow.up")
                    }
                    Spacer()
                }
            }
            .padding(8)
        }
    }

    private var offlineUpdateCard: some View {
        GroupBox("Offline Package Update (No Internet Required)") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Install from Local .zip, .dmg, or .app")
                            .font(.subheadline.bold())
                        Text("Extracts, validates Contents/Info.plist, atomically replaces the app (with rollback backup), repairs +x CLI permissions, and relaunches automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        controller.installOfflineUpdatePackage()
                    } label: {
                        Label("Choose Package…", systemImage: "folder.badge.plus")
                    }
                    .disabled(isBusyUpdating || controller.hasAnyActiveOperation)
                    .help(controller.hasAnyActiveOperation ? "Wait for active bench operations to finish before installing an offline update." : "Install local .zip, .dmg, or .app update")
                }

                if controller.hasAnyActiveOperation {
                    InlineNoticeBar(
                        icon: "hourglass",
                        message: "Offline update is paused while an active restore, backup, DFU, or sync job is running.",
                        tone: .warning
                    )
                }
            }
            .padding(8)
        }
    }
}
