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
    @State private var showPreflightDetails = false
    @State private var consoleExpandTrigger = 0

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

    private var preflightIssueCount: Int {
        controller.preflightChecks.filter { $0.severity != .ok }.count
    }

    private var recentHardwareQCJobs: [ParallelJobState] {
        Array(controller.jobs.reversed().filter { $0.hardwareQCSnapshot != nil }.prefix(3))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if controller.auth.isAdmin {
                    benchStatusStrip
                    kpiGrid
                    if !recentHardwareQCJobs.isEmpty {
                        recentHardwareQCGlanceCard
                    }
                    unifiedWorkspaceAndDriveCard
                    preflightSection
                    LiveConsoleView(
                        controller: controller,
                        collapsibleWhenIdle: true,
                        externalExpandTrigger: consoleExpandTrigger
                    )
                } else {
                    standardUserDashboardContent
                }
            }
            .padding(18)
        }
        .navigationTitle("Dashboard")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    controller.isBarcodeScannerPresented = true
                } label: {
                    Label("Scan Serial (⌘B)", systemImage: "barcode.viewfinder")
                }
                .buttonStyle(.bordered)
                .help("Scan Mac serial barcode (⌘B)")
                .accessibilityLabel("Scan Mac serial barcode")

                Button {
                    controller.internetRecoveryRescue.openWizard(origin: .tdmRestore, app: controller)
                } label: {
                    Label("Rescue Stuck Mac", systemImage: "wand.and.stars.inverse")
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
                .help("Automated Internet Recovery Rescue Wizard (DFU → ECID Lock → TDM Restore)")

                if controller.auth.isAdmin {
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
                }

                Button {
                    Task { await controller.refreshAll() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh disks and devices")
            }
        }
        .sheet(item: activeSheetBinding) { sheet in
            if controller.auth.isAdmin {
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
        .onChange(of: preflightIssueCount) { _, issues in
            if issues > 0 {
                showPreflightDetails = true
            }
        }
        .onAppear {
            if preflightIssueCount > 0 {
                showPreflightDetails = true
            }
        }
    }

    // MARK: - Simplified Standard User Dashboard (No Consoles / No Admin Tools)

    private var standardUserLiveItems: [OperationHeroItem] {
        var items: [OperationHeroItem] = []

        for job in controller.jobs.filter({ $0.category == .tdmRestore && $0.isRunning }) {
            let stages = OperationStageMapper.tdmStages(forTitle: job.title)
            let stageIdx = OperationStageMapper.tdmStageIndex(
                title: job.title,
                step: job.currentStep,
                progress: job.progress,
                isRunning: job.isRunning,
                didFail: job.didFail
            )
            items.append(OperationHeroItem(
                id: "dash-tdm-\(job.id.uuidString)",
                title: job.title,
                subtitle: job.currentStep.isEmpty ? "Restoring macOS…" : job.currentStep,
                progress: job.progress,
                isRunning: job.isRunning,
                isDryRun: false,
                didFail: job.didFail,
                startedAt: job.startedAt,
                completedAt: job.completedAt,
                accentColor: .blue,
                stages: stages,
                activeStageIndex: stageIdx,
                onSelect: {
                    controller.selectJob(job.id)
                    controller.selectedSection = .tdmRestore
                },
                hardwareQCSnapshot: job.hardwareQCSnapshot
            ))
        }

        for job in controller.intelT2DFU.runningJobs {
            let stageIdx = OperationStageMapper.intelT2DFUStageIndex(
                operation: job.operation,
                step: job.currentStep,
                progress: job.progress,
                isRunning: job.isRunning,
                didFail: job.didFail
            )
            items.append(OperationHeroItem(
                id: "dash-t2-\(job.id.uuidString)",
                title: "Intel T2 DFU: \(job.deviceDisplayName)",
                subtitle: job.currentStep.isEmpty ? "Restoring BridgeOS…" : job.currentStep,
                progress: job.progress,
                isRunning: job.isRunning,
                isDryRun: false,
                didFail: job.didFail,
                isLikelyPostFlashSuccess: job.isLikelyPostFlashSuccess,
                startedAt: job.startedAt,
                completedAt: job.completedAt,
                accentColor: .orange,
                stages: OperationStageMapper.intelT2DFUStages(operation: job.operation),
                activeStageIndex: stageIdx,
                onSelect: { controller.selectedSection = .intelT2DFU }
            ))
        }

        for job in controller.appleSilicon.runningJobs {
            let stageIdx = OperationStageMapper.mSeriesDFUStageIndex(
                operation: job.operation,
                step: job.currentStep,
                progress: job.progress,
                isRunning: job.isRunning,
                didFail: job.didFail
            )
            items.append(OperationHeroItem(
                id: "dash-m-\(job.id.uuidString)",
                title: "Apple Silicon DFU: \(job.deviceLabel)",
                subtitle: job.currentStep.isEmpty ? "Restoring macOS…" : job.currentStep,
                progress: job.progress,
                isRunning: job.isRunning,
                isDryRun: false,
                didFail: job.didFail,
                startedAt: job.startedAt,
                completedAt: job.completedAt,
                accentColor: .indigo,
                stages: OperationStageMapper.mSeriesDFUStages(operation: job.operation),
                activeStageIndex: stageIdx,
                enableMSeriesWaitCoach: job.operation == .dfuRestore,
                onSelect: { controller.selectedSection = .appleSilicon }
            ))
        }

        return items
    }

    private var standardUserDashboardContent: some View {
        let totalIPSWCount = controller.intelT2DFU.localIPSWs.count + controller.appleSilicon.localIPSWs.count
        let totalImagesCount = controller.images.count + totalIPSWCount

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome, \(controller.auth.currentUser?.effectiveDisplayName ?? "Technician")")
                        .font(.title2.bold())
                    Text("Connect one or more Macs simultaneously — select a restore, clear-data, or rescue workflow below.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(text: "Host Protected", icon: "lock.shield.fill", tint: .green)
            }

            if !standardUserLiveItems.isEmpty {
                LiveOperationProgressHeroSection(
                    runningTitle: "Active Restores — Live Stage Progress",
                    completedTitle: "Recent Restores",
                    accentColor: .blue,
                    items: standardUserLiveItems,
                    onViewConsole: nil
                )
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                BenchActionTileCard(
                    title: "Intel TDM Restore & Clear Data",
                    value: "\(controller.tdmCandidateDisks.count)",
                    subtitle: controller.isRefreshingDisks
                        ? "Scanning connected Macs…"
                        : "\(controller.thunderboltTDMDisks.count) Thunderbolt Target Disk(s) • Sysprep & DMG Restore",
                    ctaLabel: "Open Intel TDM",
                    icon: "bolt.horizontal.circle.fill",
                    tint: .blue,
                    isHighlighted: !controller.tdmCandidateDisks.isEmpty
                ) {
                    controller.selectedSection = .tdmRestore
                }

                BenchActionTileCard(
                    title: "Intel T2 DFU Restore",
                    value: "\(controller.intelT2DFU.devices.count)",
                    subtitle: controller.intelT2DFU.devices.isEmpty
                        ? "2018–2020 Intel T2 BridgeOS Revive / Erase & Restore"
                        : "\(controller.intelT2DFU.devices.count) T2 Mac(s) detected in DFU",
                    ctaLabel: "Open Intel T2 DFU",
                    icon: "cpu.fill",
                    tint: .orange,
                    isHighlighted: !controller.intelT2DFU.devices.isEmpty
                ) {
                    controller.selectedSection = .intelT2DFU
                }

                BenchActionTileCard(
                    title: "Apple Silicon (M-Series)",
                    value: "\(controller.appleSilicon.devices.count)",
                    subtitle: controller.appleSilicon.devices.isEmpty
                        ? "M1–M4 DFU Restore & Clean User Data (OOBE → Hello)"
                        : "\(controller.appleSilicon.devices.count) M-Series Mac(s) ready",
                    ctaLabel: "Open Apple Silicon",
                    icon: "cpu",
                    tint: .indigo,
                    isHighlighted: !controller.appleSilicon.devices.isEmpty
                ) {
                    controller.selectedSection = .appleSilicon
                }

                BenchActionTileCard(
                    title: "Restore Images",
                    value: "\(totalImagesCount)",
                    subtitle: "\(controller.images.count) macOS DMGs • \(totalIPSWCount) DFU IPSWs (T2 + M-Series)",
                    ctaLabel: "Browse Images",
                    icon: "opticaldiscdrive.fill",
                    tint: .teal,
                    isHighlighted: totalImagesCount > 0
                ) {
                    controller.selectedSection = .restoreImages
                }
            }

            // Prominent Internet Recovery Stuck Devices Rescue Hero Card
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "wand.and.stars.inverse")
                    .font(.title.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(
                        LinearGradient(
                            colors: [Color.pink, Color.orange],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Mac Stuck on Internet Recovery Globe (-2003F / -1008F)?")
                            .font(.headline)
                        if controller.internetRecoveryRescue.isActive {
                            StatusPill(text: "RESCUE ACTIVE", icon: "bolt.fill", tint: .pink)
                        }
                    }
                    Text("Guided automated rescue: flashes BridgeOS in T2 DFU, locks the exact Mac model from ECID, guides Hold-T Target Disk Mode, and restores the matched macOS DMG.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 10)

                Button {
                    controller.internetRecoveryRescue.openWizard(origin: .tdmRestore, app: controller)
                } label: {
                    Label(
                        controller.internetRecoveryRescue.isActive
                            ? "Resume Active Rescue — \(controller.internetRecoveryRescue.stage.title)"
                            : "Rescue Stuck Mac (Internet Recovery)",
                        systemImage: "wand.and.stars.inverse"
                    )
                }
                .buttonStyle(BenchPrimaryButtonStyle(tint: .pink))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.pink.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                    .stroke(Color.pink.opacity(0.38), lineWidth: 1.5)
            )

            // Prominent Clear Data & Quick Bench Actions Card
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Clear User Data & Restore Quick Launch", systemImage: "sparkles")
                            .font(.headline)
                        Spacer()
                        StatusPill(text: "Multi-Mac Simultaneous Ready", icon: "square.stack.3d.up.fill", tint: .purple)
                    }
                    Text("Quickly wipe customer accounts back to the Apple 'Hello' Setup Assistant, or inspect ready macOS DMGs and DFU IPSW firmware images.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        Button {
                            controller.selectedSection = .tdmRestore
                        } label: {
                            Label("Clear Data — Intel Mac (Sysprep → Hello)", systemImage: "sparkles")
                        }
                        .buttonStyle(BenchPrimaryButtonStyle(tint: .purple))

                        Button {
                            controller.appleSilicon.selectedTab = .oobeDataClear
                            controller.selectedSection = .appleSilicon
                        } label: {
                            Label("Clear Data — Apple Silicon (OOBE → Hello)", systemImage: "sparkles.rectangle.stack.fill")
                        }
                        .buttonStyle(BenchPrimaryButtonStyle(tint: .purple))

                        Button {
                            controller.selectedSection = .restoreImages
                        } label: {
                            Label("Browse Restore Images", systemImage: "opticaldiscdrive.fill")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .teal))
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Compact Bench Status Strip

    private var benchStatusStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bench Overview")
                        .font(.title2.bold())
                    Text("\(AppMetadata.targetArchitecture) • v\(AppUpdateService.currentAppVersion) • Click any tile below to jump straight to work")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)
            }

            FlowLayout(spacing: 8, lineSpacing: 6) {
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
                .controlSize(.small)
                .tint(controller.isZeroPromptAccessActive ? .green : .orange)
                .help("Configure One-Time Zero-Prompt Access so backups and restores never ask for a password again.")

                if let signer = controller.benchSigningStatus {
                    Button {
                        controller.selectedSection = .permissions
                    } label: {
                        Label(
                            signer.isFDAUpdateProof ? "Bench Signer: Active" : "Signer: Ad-Hoc",
                            systemImage: signer.isFDAUpdateProof ? "signature" : "exclamationmark.shield"
                        )
                        .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(signer.isFDAUpdateProof ? .green : .orange)
                    .help(signer.isFDAUpdateProof
                          ? "Persistent Bench Signer keeps Full Disk Access intact across app updates."
                          : "Enable Persistent Bench Signer in Permissions so Full Disk Access survives updates.")
                }

                if let cache = controller.appleSilicon.contentCacheStatus {
                    Button {
                        controller.appleSilicon.selectedTab = .noDFUHostCache
                        controller.selectedSection = .appleSilicon
                    } label: {
                        Label(
                            cache.active ? "Content Cache: ON" : "Content Cache: Off",
                            systemImage: "server.rack"
                        )
                        .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(cache.active ? .green : .secondary)
                    .help(cache.active
                          ? "Apple Content Caching is active (\(cache.formattedCacheUsed) cached)."
                          : "Manage Apple Content Caching for faster local macOS IPSW/OTA restores.")
                }

                StatusPill(text: "Host Protected", icon: "lock.shield.fill", tint: .green)
                    .help("This Host MacBook is permanently protected & hidden from Restore, Backup, and OOBE wiping modes.")

                Button {
                    consoleExpandTrigger += 1
                    Task { await controller.runQuickHardwareInfoCLI() }
                } label: {
                    Label("Self-Test", systemImage: "terminal")
                }
                .controlSize(.small)
                .disabled(controller.hasRunningLibraryWriterJob)
                .help("Run quick macdeploy CLI hardware & environment self-test")
            }
        }
    }

    // MARK: - Recent Hardware QC Glance

    private var recentHardwareQCGlanceCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "cpu.fill")
                        .foregroundStyle(.teal)
                    Text("Recent Hardware QC Snapshots")
                        .font(.subheadline.bold())
                    StatusPill(text: "\(recentHardwareQCJobs.count) Captured", tint: .teal)
                    Spacer()
                    Button {
                        controller.selectedSection = .auditHistory
                    } label: {
                        Label("Audit History", systemImage: "list.bullet.clipboard")
                    }
                    .controlSize(.small)
                }

                ForEach(recentHardwareQCJobs) { job in
                    if let qc = job.hardwareQCSnapshot {
                        HStack(spacing: 8) {
                            Image(systemName: job.didFail ? "xmark.circle.fill" : (job.isRunning ? "bolt.circle.fill" : "checkmark.circle.fill"))
                                .font(.caption)
                                .foregroundStyle(job.didFail ? .red : (job.isRunning ? .blue : .green))
                            Text(job.targetModelLabel ?? job.title)
                                .font(.caption.bold())
                                .lineLimit(1)
                            if let sn = job.targetSerial, !sn.isEmpty {
                                Text(sn)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 6)
                            Text(qc.compactSummary)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.07))
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Interactive KPI Grid

    private var kpiGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 10)], spacing: 10) {
            DashboardStatCard(
                title: "Intel TDM Targets",
                value: "\(controller.tdmCandidateDisks.count)",
                subtitle: controller.isRefreshingDisks
                    ? "Scanning external disks…"
                    : "\(controller.thunderboltTDMDisks.count) Thunderbolt • Host hidden",
                icon: "bolt.horizontal.circle.fill",
                tint: controller.tdmCandidateDisks.isEmpty ? .secondary : .blue,
                isHighlighted: !controller.tdmCandidateDisks.isEmpty
            ) {
                controller.selectedSection = .tdmRestore
            }

            DashboardStatCard(
                title: "Intel T2 DFU Macs",
                value: "\(controller.intelT2DFU.devices.count)",
                subtitle: controller.intelT2DFU.selectedIPSW.map { "BridgeOS \($0.productVersion ?? $0.displayLabel) ready" }
                    ?? "Auto-Firmware BridgeOS ready",
                icon: "cpu.fill",
                tint: controller.intelT2DFU.devices.isEmpty ? .orange.opacity(0.8) : .orange,
                isHighlighted: !controller.intelT2DFU.devices.isEmpty
            ) {
                controller.selectedSection = .intelT2DFU
            }

            DashboardStatCard(
                title: "Apple Silicon DFU",
                value: "\(controller.appleSilicon.devices.count)",
                subtitle: controller.appleSilicon.localIPSWs.first.map { "macOS \($0.productVersion ?? $0.displayLabel) IPSW ready" }
                    ?? "M1–M4 Auto-Firmware ready",
                icon: "cpu",
                tint: controller.appleSilicon.devices.isEmpty ? .indigo.opacity(0.8) : .indigo,
                isHighlighted: !controller.appleSilicon.devices.isEmpty
            ) {
                controller.selectedSection = .appleSilicon
            }

            DashboardStatCard(
                title: "macOS DMG Images",
                value: "\(controller.images.count)",
                subtitle: "\(controller.images.filter { !$0.isUnusedByCatalog }.count) active • \(controller.missingRequiredOSVersions.count) missing tiers",
                icon: "opticaldiscdrive.fill",
                tint: .purple,
                isHighlighted: false
            ) {
                controller.selectedSection = .backupAndImages
            }

            DashboardStatCard(
                title: "Mapped Mac Models",
                value: "\(controller.intelModels.count + controller.intelT2DFU.models.count + controller.appleSilicon.models.count)",
                subtitle: "\(controller.intelModels.count) Intel • \(controller.intelT2DFU.models.count) T2 • \(controller.appleSilicon.models.count) M-Series",
                icon: "laptopcomputer",
                tint: .green,
                isHighlighted: false
            ) {
                controller.selectedSection = .modelRules
            }

            DashboardStatCard(
                title: "Local DFU IPSWs",
                value: "\(controller.appleSilicon.localIPSWs.count + controller.intelT2DFU.localIPSWs.count)",
                subtitle: "\(controller.appleSilicon.localIPSWs.count) M-Series • \(controller.intelT2DFU.localIPSWs.count) T2 BridgeOS",
                icon: "arrow.down.doc.fill",
                tint: .teal,
                isHighlighted: false
            ) {
                controller.selectedSection = controller.appleSilicon.localIPSWs.count >= controller.intelT2DFU.localIPSWs.count
                    ? .appleSilicon
                    : .intelT2DFU
            }
        }
    }

    // MARK: - Unified Active Workspace & External Bench Drive Card

    private var unifiedWorkspaceAndDriveCard: some View {
        let hostStatus = controller.hostWorkspaceStatus
        let needsHostSetup = !(hostStatus?.isInitialized ?? false) || !(hostStatus?.isAppInApplications ?? false)

        return GroupBox {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: controller.activeWorkspaceMode == .hostMac ? "macbook" : "externaldrive.fill")
                        .font(.title2)
                        .foregroundStyle(controller.activeWorkspaceMode == .hostMac ? .indigo : .blue)

                    VStack(alignment: .leading, spacing: 2) {
                        FlowLayout(spacing: 6, lineSpacing: 4) {
                            Text("Active Workspace & Bench Drive")
                                .font(.headline)
                            StatusPill(
                                text: controller.activeWorkspaceMode == .hostMac ? "HOST MAC" : "EXTERNAL DRIVE",
                                tint: controller.activeWorkspaceMode == .hostMac ? .indigo : .blue
                            )
                            if let hostStatus {
                                StatusPill(
                                    text: hostStatus.isInitialized ? "Host Ready" : "Host Setup Needed",
                                    tint: hostStatus.isInitialized ? .green : .orange
                                )
                            }
                        }

                        Text("Active: \(controller.activeDrivePath)  •  External: \(controller.externalDrivePath)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 6)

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
                    .frame(width: 205)
                    .disabled(controller.hasRunningJob || controller.isSyncingImages)
                    .help("Switch active library between your local Host Mac Workspace and External Imaging Drive.")
                }

                FlowLayout(spacing: 8, lineSpacing: 8) {
                    Button {
                        Task { await controller.beginDeployAndSyncFlow() }
                    } label: {
                        Label(
                            controller.isSyncingImages ? "Syncing…" : "Deploy & Sync",
                            systemImage: "arrow.triangle.2.circlepath.circle.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.hasRunningLibraryWriterJob || controller.isSyncingImages || controller.isDeploying)
                    .help("Two-way sync images, IPSWs, and bench tools between Host Mac and External Drive")

                    Button {
                        controller.showExternalPickerSheet = false
                        controller.showDeploySyncSheet = false
                        controller.showBatchInstallersSheet = false
                        controller.showMasterDriveBuilderSheet = true
                        Task { await controller.prepareMasterDriveBuilder() }
                    } label: {
                        Label("Master Drive Builder", systemImage: "externaldrive.fill.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .tint(.purple)

                    if needsHostSetup {
                        Button {
                            Task { await controller.setupOnHostMac(installToApplications: true, switchToHost: false) }
                        } label: {
                            Label(
                                controller.isSettingUpHost ? "Setting Up…" : "Setup on Host Mac",
                                systemImage: "macbook.and.arrow.down"
                            )
                        }
                        .buttonStyle(.bordered)
                        .tint(.indigo)
                        .disabled(controller.isSettingUpHost)
                    }

                    Button("Choose Drive…") {
                        controller.pickDriveFolder()
                    }
                    .controlSize(.small)
                    .disabled(controller.hasRunningJob || controller.isSyncingImages)

                    Menu {
                        Button {
                            controller.showExternalPickerSheet = false
                            controller.showDeploySyncSheet = false
                            controller.showMasterDriveBuilderSheet = false
                            controller.showBatchInstallersSheet = true
                            Task { await controller.prepareMasterDriveBuilder() }
                        } label: {
                            Label("Batch Flash Existing Partitions…", systemImage: "square.stack.3d.up")
                        }

                        Button {
                            Task { await controller.deployEngineToDrive() }
                        } label: {
                            Label(
                                controller.isDeploying ? "Deploying…" : "Deploy App & CLI Only",
                                systemImage: "square.and.arrow.down.on.square"
                            )
                        }
                        .disabled(controller.hasRunningLibraryWriterJob || controller.isSyncingImages || controller.isDeploying)

                        Divider()

                        Button {
                            Task { await controller.setupOnHostMac(installToApplications: true, switchToHost: false) }
                        } label: {
                            Label("Re-Run Host Mac Setup (/Applications)", systemImage: "macbook.and.arrow.down")
                        }
                        .disabled(controller.isSettingUpHost)

                        Button {
                            controller.pickHostWorkspaceFolder()
                        } label: {
                            Label("Change Host Workspace Folder…", systemImage: "folder.badge.gearshape")
                        }
                        .disabled(controller.hasRunningJob || controller.isSyncingImages)

                        Button {
                            controller.openHostWorkspaceInFinder()
                        } label: {
                            Label("Open Host Workspace in Finder", systemImage: "folder")
                        }
                    } label: {
                        Label("Drive Tools", systemImage: "ellipsis.circle")
                    }
                    .controlSize(.small)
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

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Storage Breakdown")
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
            .frame(height: 8)

            FlowLayout(spacing: 10, lineSpacing: 6) {
                storageLegendDot(color: .blue, label: "Active DMGs: \(breakdown.formattedActiveImages)")
                storageLegendDot(color: .orange, label: "Unused: \(breakdown.formattedUnusedImages)")
                if breakdown.hasStaleStagingFiles {
                    storageLegendDot(color: .red, label: "Stale Temp: \(breakdown.formattedStaleStaging)")
                }
                storageLegendDot(color: .green.opacity(0.6), label: "Free: \(breakdown.formattedAvailable)")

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
                    .disabled(controller.hasRunningLibraryWriterJob || controller.isCleaningStaging)
                }
            }
        }
    }

    private func storageLegendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Progressive-Disclosure Environment Diagnostics

    private var preflightSection: some View {
        GroupBox {
            DisclosureGroup(isExpanded: $showPreflightDetails) {
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                        .padding(.vertical, 4)
                    if controller.preflightChecks.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Running environment diagnostics…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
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
            } label: {
                HStack(spacing: 8) {
                    if controller.preflightChecks.isEmpty {
                        ProgressView().controlSize(.mini)
                        Text("Checking bench environment…")
                            .font(.subheadline.weight(.semibold))
                    } else if preflightIssueCount == 0 {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Text("Environment & Self-Diagnostics")
                            .font(.subheadline.weight(.semibold))
                        StatusPill(text: "All \(controller.preflightChecks.count) Checks Passed", tint: .green)
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Environment & Self-Diagnostics")
                            .font(.subheadline.weight(.semibold))
                        StatusPill(text: "\(preflightIssueCount) Attention", tint: .orange)
                    }
                    Spacer()
                }
            }
            .padding(6)
        }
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

private struct DashboardStatCard: View {
    let title: String
    let value: String
    let subtitle: String
    let icon: String
    let tint: Color
    let isHighlighted: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(tint)
                    Spacer()
                    Text(value)
                        .font(.title.bold().monospacedDigit())
                        .foregroundStyle(isHighlighted ? tint : .primary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .opacity(isHovering ? 1 : 0.45)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                    .fill(isHighlighted ? tint.opacity(isHovering ? 0.14 : 0.08) : Color.secondary.opacity(isHovering ? 0.14 : 0.09))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                    .stroke(isHighlighted ? tint.opacity(0.35) : (isHovering ? Color.secondary.opacity(0.3) : Color.secondary.opacity(0.12)), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
