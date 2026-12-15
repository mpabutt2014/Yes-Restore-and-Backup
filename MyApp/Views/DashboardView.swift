//
//  DashboardView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct DashboardView: View {
    @Bindable var controller: AppController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection
                kpiGrid
                driveAndDeployCard
                preflightSection
                LiveConsoleView(controller: controller)
            }
            .padding(20)
        }
        .navigationTitle("Dashboard")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    controller.dryRunMode.toggle()
                } label: {
                    Label(
                        controller.dryRunMode ? "Dry-Run: ON" : "Dry-Run: OFF",
                        systemImage: controller.dryRunMode ? "shield.checkered" : "shield.lefthalf.filled"
                    )
                }
                .tint(controller.dryRunMode ? .orange : .secondary)
                .help("Simulates restore, backup, and download commands without modifying disks.")

                Button {
                    Task { await controller.refreshAll() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 14) {
            Image("AppLogo")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 4, y: 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(AppMetadata.appName)
                    .font(.largeTitle.bold())
                Text("Intel Mac Series (\(AppMetadata.targetArchitecture)) • Developed by \(AppMetadata.author)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await controller.runQuickHardwareInfoCLI() }
            } label: {
                Label("Run CLI Self-Test", systemImage: "terminal")
            }
            .disabled(controller.hasRunningJob)
        }
    }

    private var kpiGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
            statCard(
                title: "TDM Target Disks",
                value: "\(controller.tdmCandidateDisks.count)",
                subtitle: controller.isRefreshingDisks
                    ? "Scanning connected disks…"
                    : "\(controller.thunderboltTDMDisks.count) Thunderbolt detected",
                icon: "bolt.horizontal.circle.fill",
                tint: controller.tdmCandidateDisks.isEmpty ? .secondary : .blue
            )
            statCard(
                title: "macOS DMG Images",
                value: "\(controller.images.count)",
                subtitle: "\(controller.images.filter { !$0.isUnusedByCatalog }.count) active • \(controller.images.filter { $0.isUnusedByCatalog }.count) unused",
                icon: "opticaldiscdrive.fill",
                tint: .purple
            )
            statCard(
                title: "Intel Models Mapped",
                value: "\(controller.intelModels.count)",
                subtitle: "2013–2020 (Big Sur → Tahoe)",
                icon: "laptopcomputer",
                tint: .green
            )
            statCard(
                title: "Missing OS Versions",
                value: "\(controller.missingRequiredOSVersions.count)",
                subtitle: controller.missingRequiredOSVersions.isEmpty
                    ? "All Intel OS tiers present"
                    : controller.missingRequiredOSVersions.map(\.osName).joined(separator: ", "),
                icon: "arrow.down.circle.fill",
                tint: controller.missingRequiredOSVersions.isEmpty ? .green : .orange
            )
        }
    }

    private var driveAndDeployCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Active Imaging Drive")
                            .font(.headline)
                        Text(controller.activeDrivePath)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Choose Drive…") {
                        controller.pickDriveFolder()
                    }
                    Button {
                        Task { await controller.deployEngineToDrive() }
                    } label: {
                        Label("Deploy App & Recovery CLI to Drive", systemImage: "square.and.arrow.down.on.square")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.hasRunningJob)
                }

                if let breakdown = controller.storageBreakdown, breakdown.isMounted, breakdown.totalBytes > 0 {
                    Divider()
                    storageBreakdownBar(breakdown)
                }

                if let banner = controller.statusBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.blue)
                        Text(banner)
                            .font(.callout)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Dismiss") { controller.statusBanner = nil }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                    .padding(10)
                    .background(Color.blue.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(6)
        }
    }

    private func storageBreakdownBar(_ breakdown: DriveStorageBreakdown) -> some View {
        let total = max(Double(breakdown.totalBytes), 1)
        let activeFrac = min(max(Double(breakdown.activeImagesBytes) / total, 0), 1)
        let unusedFrac = min(max(Double(breakdown.unusedImagesBytes) / total, 0), 1)
        let staleFrac = min(max(Double(breakdown.staleStagingBytes) / total, 0), 1)
        let otherFrac = min(max(Double(breakdown.otherUsedBytes) / total, 0), 1)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Imaging Drive Storage Breakdown")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(breakdown.formattedAvailable) free of \(breakdown.formattedTotal)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                HStack(spacing: 1) {
                    if activeFrac > 0 {
                        Rectangle()
                            .fill(Color.blue)
                            .frame(width: max(4, geo.size.width * activeFrac))
                    }
                    if unusedFrac > 0 {
                        Rectangle()
                            .fill(Color.orange)
                            .frame(width: max(4, geo.size.width * unusedFrac))
                    }
                    if staleFrac > 0 {
                        Rectangle()
                            .fill(Color.red)
                            .frame(width: max(4, geo.size.width * staleFrac))
                    }
                    if otherFrac > 0 {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.45))
                            .frame(width: max(2, geo.size.width * otherFrac))
                    }
                    Rectangle()
                        .fill(Color.green.opacity(0.22))
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)

            HStack(spacing: 14) {
                storageLegendDot(color: .blue, label: "Active DMGs: \(breakdown.formattedActiveImages)")
                storageLegendDot(color: .orange, label: "Unused DMGs: \(breakdown.formattedUnusedImages)")
                if breakdown.hasStaleStagingFiles {
                    storageLegendDot(color: .red, label: "Stale Temp: \(breakdown.formattedStaleStaging)")
                }
                storageLegendDot(color: .green.opacity(0.6), label: "Free: \(breakdown.formattedAvailable)")

                Spacer()

                if breakdown.hasStaleStagingFiles {
                    Button {
                        Task { await controller.cleanStaleStagingFiles() }
                    } label: {
                        Label("Clean Stale Temp (\(breakdown.formattedStaleStaging))", systemImage: "trash.slash")
                    }
                    .controlSize(.small)
                    .tint(.orange)
                }
            }
        }
    }

    private func storageLegendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var preflightSection: some View {
        GroupBox("Environment & Self-Diagnostics (Zero External Dependencies)") {
            VStack(alignment: .leading, spacing: 8) {
                if controller.preflightChecks.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Running environment diagnostics…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                } else {
                    ForEach(controller.preflightChecks) { check in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: iconForSeverity(check.severity))
                                .foregroundStyle(colorForSeverity(check.severity))
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(check.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(check.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if check.title.contains("Full Disk Access") && check.severity != .ok {
                                Button("Open Settings") {
                                    controller.openFullDiskAccessSettings()
                                }
                                .controlSize(.small)
                            }
                        }
                        if check.id != controller.preflightChecks.last?.id {
                            Divider()
                        }
                    }
                }
            }
            .padding(6)
        }
    }

    private func statCard(title: String, value: String, subtitle: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(tint)
                Spacer()
                Text(value)
                    .font(.title.bold().monospacedDigit())
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .background(.quaternary.opacity(0.4))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func iconForSeverity(_ severity: CheckSeverity) -> String {
        switch severity {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private func colorForSeverity(_ severity: CheckSeverity) -> Color {
        switch severity {
        case .ok: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}
