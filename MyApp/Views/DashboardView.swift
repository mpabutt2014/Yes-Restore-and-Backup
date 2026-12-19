//
//  DashboardView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

private enum DashboardActiveSheet: String, Identifiable {
    case externalPicker
    case deploySync
    case masterDriveBuilder
    case batchInstallers

    var id: String { rawValue }
}

struct DashboardView: View {
    @Bindable var controller: AppController

    private var activeSheetBinding: Binding<DashboardActiveSheet?> {
        Binding(
            get: {
                if controller.showExternalPickerSheet { return .externalPicker }
                if controller.showDeploySyncSheet { return .deploySync }
                if controller.showMasterDriveBuilderSheet { return .masterDriveBuilder }
                if controller.showBatchInstallersSheet { return .batchInstallers }
                return nil
            },
            set: { newValue in
                controller.showExternalPickerSheet = (newValue == .externalPicker)
                controller.showDeploySyncSheet = (newValue == .deploySync)
                controller.showMasterDriveBuilderSheet = (newValue == .masterDriveBuilder)
                controller.showBatchInstallersSheet = (newValue == .batchInstallers)
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection
                kpiGrid
                hostWorkspaceCard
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
        .sheet(item: activeSheetBinding) { sheet in
            switch sheet {
            case .externalPicker:
                ExternalDestinationPickerSheet(controller: controller)
            case .deploySync:
                DeployAndTwoWaySyncSheet(controller: controller)
            case .masterDriveBuilder:
                MasterDriveBuilderSheet(controller: controller)
            case .batchInstallers:
                BatchExistingPartitionInstallersSheet(controller: controller)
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
                Text("\(AppMetadata.targetArchitecture) • v\(AppUpdateService.currentAppVersion) • Developed by \(AppMetadata.author)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Button {
                    controller.selectedSection = .permissions
                } label: {
                    Label(
                        controller.isZeroPromptAccessActive ? "Zero-Prompt: ON" : "Setup Zero-Prompt",
                        systemImage: controller.isZeroPromptAccessActive ? "checkmark.shield.fill" : "key.fill"
                    )
                    .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .tint(controller.isZeroPromptAccessActive ? .green : .orange)
                .help("Configure One-Time Zero-Prompt Access so backups and restores never ask for a password again.")

                Label("Host Protected", systemImage: "lock.shield.fill")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.green.opacity(0.14))
                    .foregroundStyle(.green)
                    .clipShape(Capsule())
                    .help("This Host MacBook is permanently protected & hidden from Restore, Backup, and OOBE wiping modes.")
            }
            Button {
                Task { await controller.runQuickHardwareInfoCLI() }
            } label: {
                Label("Run CLI Self-Test", systemImage: "terminal")
            }
            .disabled(controller.hasAnyActiveOperation)
        }
    }

    private var kpiGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 12)], spacing: 12) {
            statCard(
                title: "Intel TDM Targets",
                value: "\(controller.tdmCandidateDisks.count)",
                subtitle: controller.isRefreshingDisks
                    ? "Scanning external disks…"
                    : "\(controller.thunderboltTDMDisks.count) Thunderbolt • Host hidden",
                icon: "bolt.horizontal.circle.fill",
                tint: controller.tdmCandidateDisks.isEmpty ? .secondary : .blue,
                destination: .tdmRestore
            )
            statCard(
                title: "Intel T2 DFU Macs",
                value: "\(controller.intelT2DFU.devices.count)",
                subtitle: controller.intelT2DFU.selectedIPSW.map { "BridgeOS \($0.productVersion ?? $0.displayLabel) ready" }
                    ?? "Auto-Firmware BridgeOS ready",
                icon: "cpu.fill",
                tint: controller.intelT2DFU.devices.isEmpty ? .orange.opacity(0.8) : .orange,
                destination: .intelT2DFU
            )
            statCard(
                title: "Apple Silicon DFU",
                value: "\(controller.appleSilicon.devices.count)",
                subtitle: controller.appleSilicon.localIPSWs.first.map { "macOS \($0.productVersion ?? $0.displayLabel) IPSW ready" }
                    ?? "M1–M4 Auto-Firmware ready",
                icon: "cpu",
                tint: controller.appleSilicon.devices.isEmpty ? .indigo.opacity(0.8) : .indigo,
                destination: .appleSilicon
            )
            statCard(
                title: "macOS DMG Images",
                value: "\(controller.images.count)",
                subtitle: "\(controller.images.filter { !$0.isUnusedByCatalog }.count) active • \(controller.missingRequiredOSVersions.count) missing tiers",
                icon: "opticaldiscdrive.fill",
                tint: .purple,
                destination: .backupAndImages
            )
            statCard(
                title: "Mapped Mac Models",
                value: "\(controller.intelModels.count + controller.intelT2DFU.models.count + controller.appleSilicon.models.count)",
                subtitle: "\(controller.intelModels.count) Intel • \(controller.intelT2DFU.models.count) T2 • \(controller.appleSilicon.models.count) M-Series",
                icon: "laptopcomputer",
                tint: .green,
                destination: .modelRules
            )
            statCard(
                title: "Local DFU IPSWs",
                value: "\(controller.appleSilicon.localIPSWs.count + controller.intelT2DFU.localIPSWs.count)",
                subtitle: "\(controller.appleSilicon.localIPSWs.count) M-Series • \(controller.intelT2DFU.localIPSWs.count) T2 BridgeOS",
                icon: "arrow.down.doc.fill",
                tint: .teal,
                destination: .intelT2DFU
            )
        }
    }

    // MARK: - Host Mac Setup & Dual Workspace Switcher (v2.4.0)

    private var hostWorkspaceCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "macbook")
                        .font(.title2)
                        .foregroundStyle(.indigo)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("Host Mac Setup & Local Workspace")
                                .font(.headline)
                            if let st = controller.hostWorkspaceStatus {
                                Text(st.isInitialized ? "READY" : "NOT INITIALIZED")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background((st.isInitialized ? Color.green : Color.orange).opacity(0.16))
                                    .foregroundStyle(st.isInitialized ? .green : .orange)
                                    .clipShape(Capsule())
                                if st.isAppInApplications {
                                    Text("In /Applications")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.blue.opacity(0.14))
                                        .foregroundStyle(.blue)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        Text(controller.hostWorkspacePath)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if let st = controller.hostWorkspaceStatus {
                            Text("\(st.dmgCount) DMG(s) • \(st.ipswCount) IPSW(s) • \(st.installerCount) Installer(s) • \(st.formattedAvailable) free on Host")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    Picker("Active Workspace", selection: Binding(
                        get: { controller.activeWorkspaceMode },
                        set: { newMode in
                            Task { await controller.switchActiveWorkspace(to: newMode) }
                        }
                    )) {
                        ForEach(WorkspaceMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                    .disabled(controller.hasAnyActiveOperation)
                    .help("Switch the active library between your local Host Mac Workspace and your External Imaging Drive.")

                    Button("Change…") {
                        controller.pickHostWorkspaceFolder()
                    }
                    .disabled(controller.hasAnyActiveOperation)

                    Button {
                        controller.openHostWorkspaceInFinder()
                    } label: {
                        Image(systemName: "folder")
                    }
                    .help("Open Host Mac Workspace in Finder")

                    Button {
                        Task { await controller.setupOnHostMac(installToApplications: true, switchToHost: false) }
                    } label: {
                        Label(
                            controller.isSettingUpHost ? "Setting Up…" : "Setup on Host Mac",
                            systemImage: "macbook.and.arrow.down"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .disabled(controller.hasAnyActiveOperation || controller.isSettingUpHost)
                }
            }
            .padding(6)
        }
    }

    // MARK: - External Drive, Two-Way Sync & Whole-Disk Master Builder Card

    private var driveAndDeployCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "externaldrive.fill")
                        .font(.title2)
                        .foregroundStyle(.blue)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("Active Library & External Imaging Drive")
                                .font(.headline)
                            Text(controller.activeWorkspaceMode == .hostMac ? "USING HOST MAC" : "USING EXTERNAL DRIVE")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background((controller.activeWorkspaceMode == .hostMac ? Color.indigo : Color.blue).opacity(0.15))
                                .foregroundStyle(controller.activeWorkspaceMode == .hostMac ? .indigo : .blue)
                                .clipShape(Capsule())
                        }
                        Text("Active: \(controller.activeDrivePath)  |  External Target: \(controller.externalDrivePath)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("Choose Drive…") {
                        controller.pickDriveFolder()
                    }
                    .disabled(controller.hasAnyActiveOperation)
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await controller.beginDeployAndSyncFlow() }
                    } label: {
                        Label(
                            controller.isSyncingImages ? "Syncing…" : "Deploy & Sync (Host ↔ Drive)",
                            systemImage: "arrow.triangle.2.circlepath.circle.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.hasAnyActiveOperation || controller.isDeploying)

                    Button {
                        controller.showExternalPickerSheet = false
                        controller.showDeploySyncSheet = false
                        controller.showBatchInstallersSheet = false
                        controller.showMasterDriveBuilderSheet = true
                        Task { await controller.prepareMasterDriveBuilder() }
                    } label: {
                        Label("Master Drive Builder", systemImage: "externaldrive.fill.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .disabled(controller.hasAnyActiveOperation)

                    Button {
                        controller.showExternalPickerSheet = false
                        controller.showDeploySyncSheet = false
                        controller.showMasterDriveBuilderSheet = false
                        controller.showBatchInstallersSheet = true
                        Task { await controller.prepareMasterDriveBuilder() }
                    } label: {
                        Label("Batch Installers", systemImage: "square.stack.3d.up")
                    }
                    .disabled(controller.hasAnyActiveOperation)

                    Spacer()

                    Button {
                        Task { await controller.deployEngineToDrive() }
                    } label: {
                        Label(
                            controller.isDeploying ? "Deploying…" : "Deploy App & CLI Only",
                            systemImage: "square.and.arrow.down.on.square"
                        )
                    }
                    .disabled(controller.hasAnyActiveOperation || controller.isDeploying)
                }

                if let breakdown = controller.storageBreakdown, breakdown.isMounted, breakdown.totalBytes > 0 {
                    Divider()
                    storageBreakdownBar(breakdown)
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
                Text("Active Workspace Storage Breakdown")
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
                        Label(
                            controller.isCleaningStaging ? "Cleaning…" : "Clean Stale Temp (\(breakdown.formattedStaleStaging))",
                            systemImage: "trash.slash"
                        )
                    }
                    .controlSize(.small)
                    .tint(.orange)
                    .disabled(controller.hasAnyActiveOperation || controller.isCleaningStaging)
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

    private func statCard(
        title: String,
        value: String,
        subtitle: String,
        icon: String,
        tint: Color,
        destination: AppSection? = nil
    ) -> some View {
        Button {
            if let destination {
                controller.selectedSection = destination
            }
        } label: {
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.quaternary.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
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
