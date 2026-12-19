//
//  DeploySyncAndMasterDriveViews.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI

// MARK: - 1. Smart External Drive / Folder Picker Sheet

struct ExternalDestinationPickerSheet: View {
    @Bindable var controller: AppController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.badge.questionmark")
                    .font(.system(size: 30))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Select External Drive or Destination Folder")
                        .font(.title3.bold())
                    Text("No existing Yes Restore & Backup workspace was found at \(controller.externalDrivePath). Choose a mounted external volume, pick any folder, or build an automated multi-boot Master Drive.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            GroupBox("Mounted External Volumes") {
                if controller.mountedExternalVolumes.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "externaldrive.badge.xmark")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("No mounted external volumes detected.")
                            .font(.subheadline.weight(.medium))
                        Text("Connect an external USB/Thunderbolt SSD or hard drive and click Refresh, or choose a folder manually below.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                } else {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(controller.mountedExternalVolumes) { vol in
                                HStack(spacing: 12) {
                                    Image(systemName: vol.hasExistingWorkspace ? "externaldrive.fill.badge.checkmark" : "externaldrive.fill")
                                        .font(.title2)
                                        .foregroundStyle(vol.hasExistingWorkspace ? .green : .blue)
                                        .frame(width: 28)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(vol.name)
                                                .font(.subheadline.bold())
                                            if vol.hasExistingWorkspace {
                                                pillBadge("Existing Workspace", color: .green)
                                            } else {
                                                pillBadge("New Destination", color: .orange)
                                            }
                                        }
                                        Text("\(vol.path) • \(vol.formattedFree) free of \(vol.formattedTotal)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if vol.existingDMGCount > 0 || vol.existingIPSWCount > 0 {
                                            Text("Found \(vol.existingDMGCount) Intel DMG(s), \(vol.existingIPSWCount) Apple Silicon IPSW(s)")
                                                .font(.caption2)
                                                .foregroundStyle(.blue)
                                        }
                                    }

                                    Spacer()

                                    Button(vol.hasExistingWorkspace ? "Select & Sync" : "Initialize & Sync") {
                                        Task {
                                            await controller.selectExternalDestinationAndOpenSync(path: vol.path)
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                                .padding(10)
                                .background(Color.secondary.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        .padding(4)
                    }
                    .frame(maxHeight: 220)
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await controller.refreshHostAndExternalState() }
                } label: {
                    Label("Refresh Volumes", systemImage: "arrow.clockwise")
                }

                Button {
                    controller.pickExternalDriveFolderForSync()
                } label: {
                    Label("Choose Folder…", systemImage: "folder.badge.plus")
                }

                Button {
                    controller.showExternalPickerSheet = false
                    controller.showMasterDriveBuilderSheet = true
                    Task { await controller.prepareMasterDriveBuilder() }
                } label: {
                    Label("Build Whole Master Multi-Boot Drive…", systemImage: "internaldrive.fill")
                }
                .tint(.purple)

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 680)
        .onAppear {
            Task { await controller.refreshHostAndExternalState() }
        }
    }

    private func pillBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

// MARK: - 2. Deploy & Two-Way Image Sync Preview Sheet (Host <-> Drive)

struct DeployAndTwoWaySyncSheet: View {
    @Bindable var controller: AppController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Deploy & Two-Way Image Sync (Host ↔ External Drive)")
                        .font(.title3.bold())
                    Text("Syncs missing macOS DMGs, Apple Silicon IPSWs, installers, and audit history safely without deleting anything.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Change Drive…") {
                    controller.showDeploySyncSheet = false
                    controller.showExternalPickerSheet = true
                }
                .controlSize(.small)
                .disabled(controller.isSyncingImages)
            }

            // Endpoints Summary Bar
            HStack(spacing: 12) {
                endpointPill(
                    title: "Host Mac Workspace",
                    path: controller.hostWorkspacePath,
                    icon: "macbook",
                    tint: .indigo
                )
                Image(systemName: "arrow.left.arrow.right")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                endpointPill(
                    title: "External Drive",
                    path: controller.externalDrivePath,
                    icon: "externaldrive.fill",
                    tint: .blue
                )
            }

            // Direction & Categories
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Text("Sync Direction:")
                            .font(.subheadline.weight(.semibold))
                        Picker("Direction", selection: $controller.syncDirection) {
                            ForEach(SyncDirection.allCases) { dir in
                                Text(dir.rawValue).tag(dir)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .disabled(controller.isSyncingImages)
                    }

                    HStack(spacing: 16) {
                        ForEach(SyncCategory.allCases) { cat in
                            Toggle(cat.rawValue, isOn: Binding(
                                get: { controller.syncCategories.contains(cat) },
                                set: { enabled in
                                    if enabled {
                                        controller.syncCategories.insert(cat)
                                    } else {
                                        controller.syncCategories.remove(cat)
                                    }
                                    Task { await controller.refreshSyncPlan() }
                                }
                            ))
                            .font(.caption)
                            .disabled(controller.isSyncingImages)
                        }
                    }

                    HStack {
                        Toggle("Merge Audit History CSV (restore_history.csv — deduplicated append-only)", isOn: $controller.syncMergeAuditCSV)
                            .font(.caption)
                            .disabled(controller.isSyncingImages)
                        Spacer()
                        Button {
                            Task { await controller.refreshSyncPlan() }
                        } label: {
                            Label("Rescan Diff", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .disabled(controller.isPlanningSync || controller.isSyncingImages)
                    }
                }
                .padding(4)
            }

            // Plan Content / Diff List
            if controller.isPlanningSync {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Scanning Host Mac & External Drive libraries and computing 3-point fingerprints…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else if let plan = controller.syncPlan {
                if let blocked = plan.selfSyncBlockedReason {
                    HStack(spacing: 10) {
                        Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        Text(blocked).font(.subheadline).foregroundStyle(.red)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                // Space Guards
                HStack(spacing: 12) {
                    spaceGuardCard(
                        title: "External Drive Free Space",
                        availableBytes: plan.driveAvailableBytes,
                        incomingBytes: plan.totalBytesToDrive,
                        reserveBytes: plan.driveReserveBytes,
                        ok: plan.hasEnoughDriveSpace
                    )
                    spaceGuardCard(
                        title: "Host Mac Free Space",
                        availableBytes: plan.hostAvailableBytes,
                        incomingBytes: plan.totalBytesToHost,
                        reserveBytes: plan.hostReserveBytes,
                        ok: plan.hasEnoughHostSpace
                    )
                }

                // Diff Summary Badges
                HStack(spacing: 10) {
                    summaryBadge("Host → Drive: \(plan.hostToDriveCount) (\(ByteCountFormatter.string(fromByteCount: plan.totalBytesToDrive, countStyle: .file)))", color: .blue)
                    summaryBadge("Drive → Host: \(plan.driveToHostCount) (\(ByteCountFormatter.string(fromByteCount: plan.totalBytesToHost, countStyle: .file)))", color: .purple)
                    summaryBadge("Conflicts: \(plan.conflictCount)", color: plan.conflictCount > 0 ? .orange : .secondary)
                    summaryBadge("In Sync: \(plan.alreadyInSyncCount)", color: .green)
                    Spacer()
                }

                // Scrollable Item Diff Table
                GroupBox("Sync Queue (\(plan.items.count) item(s) scanned • Zero Auto-Delete)") {
                    if plan.items.isEmpty {
                        Text("No matching DMG, IPSW, or Installer files found in the selected categories on either Host Mac or External Drive.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 110)
                    } else {
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(plan.items.indices, id: \.self) { idx in
                                    syncItemRow(index: idx)
                                }
                            }
                            .padding(4)
                        }
                        .frame(minHeight: 150, maxHeight: 230)
                    }
                }
            }

            // Live Progress or Completion Report (Unified Hero Section with live Elapsed & ETA)
            if controller.isSyncingImages, let prog = controller.syncProgress {
                let speedMB = prog.bytesPerSecond / 1_000_000.0
                let copiedStr = ByteCountFormatter.string(fromByteCount: prog.bytesCopied, countStyle: .file)
                let totalStr = ByteCountFormatter.string(fromByteCount: prog.totalBytes, countStyle: .file)
                let subtitle = String(
                    format: "%@ — %@ (%@ / %@ • %.1f MB/s • %d/%d)",
                    prog.directionLabel,
                    prog.currentFileName,
                    copiedStr,
                    totalStr,
                    speedMB,
                    prog.completedFiles,
                    max(1, prog.totalFiles)
                )
                LiveOperationProgressHeroSection(
                    runningTitle: "Live Library Sync Progress",
                    completedTitle: "Latest Sync Result",
                    accentColor: .blue,
                    items: [
                        OperationHeroItem(
                            id: "sync-active",
                            title: "External Drive & Host Library Sync",
                            subtitle: subtitle,
                            progress: prog.fraction,
                            isRunning: true,
                            isDryRun: false,
                            didFail: false,
                            startedAt: controller.syncStartedAt,
                            completedAt: nil,
                            accentColor: .blue,
                            stages: OperationStageMapper.syncStages,
                            activeStageIndex: OperationStageMapper.syncStageIndex(
                                fraction: prog.fraction,
                                isRunning: true,
                                didFail: false
                            ),
                            onCancel: { controller.cancelSync() }
                        )
                    ]
                )
            } else if let report = controller.syncReport {
                let didFail = !report.errors.isEmpty || report.wasCancelled
                let summary: String = {
                    if report.wasCancelled {
                        return "Sync cancelled cleanly (no partial files left behind)."
                    }
                    let base = "Synced \(report.copiedToDriveCount) → Drive, \(report.copiedToHostCount) → Host (\(ByteCountFormatter.string(fromByteCount: report.bytesTransferred, countStyle: .file))) • Merged \(report.mergedAuditRows) audit row(s)."
                    if let firstErr = report.errors.first {
                        return "\(base) — \(firstErr)"
                    }
                    return base
                }()
                LiveOperationProgressHeroSection(
                    runningTitle: "Live Library Sync Progress",
                    completedTitle: "Latest Sync Result",
                    accentColor: .blue,
                    items: [
                        OperationHeroItem(
                            id: "sync-result",
                            title: "External Drive & Host Library Sync",
                            subtitle: summary,
                            progress: didFail ? 0.5 : 1.0,
                            isRunning: false,
                            isDryRun: false,
                            didFail: didFail,
                            isLikelyPostFlashSuccess: report.wasCancelled,
                            startedAt: controller.syncStartedAt,
                            completedAt: controller.syncCompletedAt,
                            accentColor: .blue,
                            stages: OperationStageMapper.syncStages,
                            activeStageIndex: OperationStageMapper.syncStageIndex(
                                fraction: didFail ? 0.5 : 1.0,
                                isRunning: false,
                                didFail: didFail
                            )
                        )
                    ]
                )
            }

            // Action Footer
            HStack(spacing: 10) {
                if controller.isSyncingImages {
                    Button(role: .destructive) {
                        controller.cancelSync()
                    } label: {
                        Label("Cancel Sync", systemImage: "stop.circle.fill")
                    }
                } else {
                    Button("Close") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }

                Spacer()

                let canRunSync = (controller.syncPlan?.canExecute ?? false) && !controller.isSyncingImages && !controller.isPlanningSync

                Button {
                    Task { await controller.runDeployAndSync(deployAppAndCLI: true, runImageSync: false) }
                } label: {
                    Label("Deploy App & CLI Only", systemImage: "square.and.arrow.down")
                }
                .disabled(controller.isSyncingImages || controller.isPlanningSync || (controller.syncPlan?.selfSyncBlockedReason != nil))

                Button {
                    Task { await controller.runDeployAndSync(deployAppAndCLI: false, runImageSync: true) }
                } label: {
                    Label("Sync Images Only", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(!canRunSync)

                Button {
                    Task { await controller.runDeployAndSync(deployAppAndCLI: true, runImageSync: true) }
                } label: {
                    Label("Deploy & Sync Now", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canRunSync)
            }
        }
        .padding(20)
        .frame(width: 780)
        .onChange(of: controller.syncDirection) { _, _ in
            Task { await controller.refreshSyncPlan() }
        }
    }

    @ViewBuilder
    private func syncItemRow(index: Int) -> some View {
        if let item = controller.syncPlan?.items[index] {
            HStack(spacing: 10) {
                if item.action != .alreadyInSync {
                    Toggle("", isOn: Binding(
                        get: { controller.syncPlan?.items[index].isSelected ?? false },
                        set: { controller.syncPlan?.items[index].isSelected = $0 }
                    ))
                    .labelsHidden()
                    .disabled(controller.isSyncingImages)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .frame(width: 18)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.fileName)
                            .font(.caption.bold())
                            .lineLimit(1)
                        Text(item.category.subfolderName + "/")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    let sizeVal = item.hostSizeBytes > 0 ? item.hostSizeBytes : item.driveSizeBytes
                    Text(itemDetailLine(item, displaySize: sizeVal))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                switch item.action {
                case .copyHostToDrive:
                    summaryBadge("Host → Drive", color: .blue)
                case .copyDriveToHost:
                    summaryBadge("Drive → Host", color: .purple)
                case .alreadyInSync:
                    summaryBadge("Identical", color: .green)
                case .conflict:
                    Picker("Resolution", selection: Binding(
                        get: { controller.syncPlan?.items[index].conflictChoice ?? .keepNewer },
                        set: { controller.syncPlan?.items[index].conflictChoice = $0 }
                    )) {
                        ForEach(ConflictResolutionChoice.allCases) { choice in
                            Text(choice.rawValue).tag(choice)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 120)
                    .disabled(controller.isSyncingImages)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(item.action == .conflict ? Color.orange.opacity(0.08) : Color.secondary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func itemDetailLine(_ item: SyncPlanItem, displaySize: Int64) -> String {
        let sizeStr = ByteCountFormatter.string(fromByteCount: displaySize, countStyle: .file)
        if item.action == .conflict {
            let hStr = ByteCountFormatter.string(fromByteCount: item.hostSizeBytes, countStyle: .file)
            let dStr = ByteCountFormatter.string(fromByteCount: item.driveSizeBytes, countStyle: .file)
            return "Differs on both sides • Host: \(hStr) | Drive: \(dStr)"
        }
        return sizeStr + (item.companionJSONRelativePath != nil ? " (+ manifest .json)" : "")
    }

    private func endpointPill(title: String, path: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                Text(path)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(tint.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func spaceGuardCard(title: String, availableBytes: Int64, incomingBytes: Int64, reserveBytes: Int64, ok: Bool) -> some View {
        let availText = ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file)
        let inText = ByteCountFormatter.string(fromByteCount: incomingBytes, countStyle: .file)
        let resText = ByteCountFormatter.string(fromByteCount: reserveBytes, countStyle: .file)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Image(systemName: ok ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(ok ? .green : .red)
                Text(title)
                    .font(.caption.bold())
                Spacer()
            }
            Text("Free: \(availText) • Incoming: \(inText) • Reserve: \(resText)")
                .font(.caption2)
                .foregroundStyle(ok ? Color.secondary : Color.red)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((ok ? Color.green : Color.red).opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func summaryBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

// MARK: - 3. Automated Whole-Disk Master Multi-Boot Bench Drive Builder Sheet

struct MasterDriveBuilderSheet: View {
    @Bindable var controller: AppController
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDiskID: String = ""
    @State private var useAutoDetectDiskSize: Bool = true
    @State private var customBudgetGBText: String = "500"
    @State private var mainVolumeName: String = "os"
    @State private var mainFS: MasterMainFSFormat = .jhfsPlus
    @State private var syncIntelDMGs: Bool = true
    @State private var syncAppleSiliconIPSWs: Bool = true
    @State private var syncLocalInstallers: Bool = false
    @State private var eraseConfirmText: String = ""

    private var eligibleExternalDisks: [ConnectedDiskInfo] {
        controller.connectedDisks.filter { !$0.isBootDisk && !$0.isInternal && !$0.isDiskImage }
    }

    private var selectedDisk: ConnectedDiskInfo? {
        eligibleExternalDisks.first { $0.id == selectedDiskID } ?? eligibleExternalDisks.first
    }

    private var estimatedSyncBytes: Int64 {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: controller.hostWorkspacePath, isDirectory: true)
        func sumDir(_ sub: String, exts: Set<String>) -> Int64 {
            let d = root.appendingPathComponent(sub, isDirectory: true)
            guard let urls = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
            var total: Int64 = 0
            for u in urls where exts.contains(u.pathExtension.lowercased()) {
                let sz = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                total += sz
            }
            return total
        }
        var bytes: Int64 = 0
        if syncIntelDMGs { bytes += sumDir("imgs", exts: ["dmg"]) }
        if syncAppleSiliconIPSWs { bytes += sumDir("ipsw", exts: ["ipsw"]) }
        if syncLocalInstallers { bytes += sumDir("installers", exts: ["app", "pkg", "dmg"]) }
        return bytes
    }

    private var parsedCustomBudgetGB: Int? {
        guard !useAutoDetectDiskSize else { return nil }
        let cleaned = customBudgetGBText.trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(cleaned)
    }

    private var spaceSummary: MasterDriveSpaceSummary {
        LibrarySyncService.computeMasterDriveSpaceSummary(
            physicalDiskBytes: selectedDisk?.sizeBytes ?? 0,
            customBudgetGB: parsedCustomBudgetGB,
            installers: controller.masterInstallers,
            liveOSes: controller.masterLiveOSes,
            syncBytes: estimatedSyncBytes
        )
    }

    /// Hard collision guard: ensure neither Host Workspace nor any selected installer/Live OS source resides on the target disk being erased.
    private var sourceCollisionError: String? {
        guard let disk = selectedDisk else { return nil }
        let mounts = disk.volumes.map { URL(fileURLWithPath: $0.mountPoint).standardizedFileURL.path }.filter { !$0.isEmpty && $0 != "/" }
        func isOnTarget(_ path: String) -> Bool {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            return mounts.contains { mnt in std == mnt || std.hasPrefix(mnt + "/") }
        }
        if isOnTarget(controller.hostWorkspacePath) {
            return "Host Mac Workspace (\(controller.hostWorkspacePath)) resides on target disk \(disk.deviceNode). Move your workspace to internal storage first."
        }
        for inst in controller.masterInstallers where inst.isSelected {
            if isOnTarget(inst.sourcePath) {
                return "Selected installer '\(inst.displayName)' is stored on target disk \(disk.deviceNode). Copy it to Host Mac first."
            }
        }
        for live in controller.masterLiveOSes where live.isSelected {
            if isOnTarget(live.dmgPath) {
                return "Selected Live OS image '\(live.displayName)' is stored on target disk \(disk.deviceNode). Sync it to Host Mac first."
            }
        }
        return nil
    }

    private var needsRosettaWarning: Bool {
        #if arch(arm64)
        let hasX86Only = controller.masterInstallers.contains { $0.isSelected && $0.requiresRosettaOnArm64 }
        return hasX86Only && !LibrarySyncService.isRosettaInstalled()
        #else
        return false
        #endif
    }

    private var canLaunchBuild: Bool {
        guard selectedDisk != nil else { return false }
        guard sourceCollisionError == nil else { return false }
        guard spaceSummary.isValid else { return false }
        guard !controller.hasRunningJob && !controller.isScanningMasterSources else { return false }
        return controller.dryRunMode || eraseConfirmText.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "ERASE"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.fill.badge.plus")
                    .font(.system(size: 30))
                    .foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automated Whole-Disk Master Multi-Boot Bench Drive Builder")
                        .font(.title3.bold())
                    Text("Partitions one external SSD/HDD automatically into Bootable USB Installers (JHFS+), Bootable Live macOS Systems (APFS + apfs.efi), and your Main 'os' Imaging Library in one single-password pipeline.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await controller.prepareMasterDriveBuilder() }
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(controller.isScanningMasterSources)
            }

            if let masterJob = controller.jobs.reversed().first(where: { $0.title.localizedCaseInsensitiveContains("Master") && $0.title.localizedCaseInsensitiveContains("Drive") }) {
                TimelineView(.periodic(from: .now, by: masterJob.isRunning ? 1 : 30)) { context in
                    OperationProgressHeroCard(
                        item: OperationHeroItem(
                            id: masterJob.id.uuidString,
                            title: masterJob.title,
                            subtitle: masterJob.isRunning ? (masterJob.currentStep.isEmpty ? "Building Master Drive..." : masterJob.currentStep) : (masterJob.lastResultMessage ?? "Completed"),
                            progress: masterJob.progress,
                            isRunning: masterJob.isRunning,
                            isDryRun: masterJob.isDryRun,
                            didFail: masterJob.didFail,
                            startedAt: masterJob.startedAt,
                            completedAt: masterJob.completedAt,
                            accentColor: .purple,
                            stages: OperationStageMapper.masterDriveStages,
                            activeStageIndex: OperationStageMapper.masterDriveStageIndex(
                                step: masterJob.currentStep,
                                progress: masterJob.progress,
                                isRunning: masterJob.isRunning,
                                didFail: masterJob.didFail
                            ),
                            isCancelling: controller.cancellingJobIDs.contains(masterJob.id),
                            onCancel: masterJob.isRunning ? { Task { await controller.cancelJob(id: masterJob.id) } } : nil
                        ),
                        now: context.date
                    )
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. Target Disk & Budget
                    GroupBox("1. Target External Physical Disk & Capacity Budget") {
                        VStack(alignment: .leading, spacing: 10) {
                            if eligibleExternalDisks.isEmpty {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                    Text("No external physical drives detected. Connect an external USB/Thunderbolt SSD or HDD and click Rescan.")
                                        .font(.caption)
                                }
                            } else {
                                HStack {
                                    Text("Target Disk:")
                                        .font(.subheadline.weight(.semibold))
                                    Picker("Target Disk", selection: $selectedDiskID) {
                                        ForEach(eligibleExternalDisks) { d in
                                            Text("\(d.deviceNode) — \(d.mediaName) (\(d.formattedSize) • \(d.busProtocol))").tag(d.id)
                                        }
                                    }
                                    .labelsHidden()
                                }
                            }

                            HStack(spacing: 16) {
                                Toggle("Auto-Detect Full Physical Disk Size (\(spaceSummary.physicalDiskGB) GB usable)", isOn: $useAutoDetectDiskSize)
                                    .font(.caption)
                                if !useAutoDetectDiskSize {
                                    HStack(spacing: 6) {
                                        Text("Custom Total Budget (GB):")
                                            .font(.caption)
                                        TextField("500", text: $customBudgetGBText)
                                            .textFieldStyle(.roundedBorder)
                                            .frame(width: 80)
                                    }
                                }
                            }

                            if let disk = selectedDisk, disk.sizeBytes > 0 {
                                visualPartitionBar
                            }
                        }
                        .padding(6)
                    }

                    // 2. Bootable USB Installers
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("2. Bootable macOS USB Installers (JHFS+ via createinstallmedia)")
                                    .font(.headline)
                                Spacer()
                                Button {
                                    controller.addCustomInstallerToMasterBuilder()
                                } label: {
                                    Label("Add Installer…", systemImage: "plus")
                                }
                                .controlSize(.small)
                            }

                            if controller.isScanningMasterSources {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Scanning Host Mac /Applications & installers/…").font(.caption).foregroundStyle(.secondary)
                                }
                            } else if controller.masterInstallers.isEmpty {
                                Text("No macOS Installer (.app) bundles found in /Applications or \(controller.hostWorkspacePath)/installers. Click 'Add Installer…' or download via Backup & Images.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(controller.masterInstallers.indices, id: \.self) { idx in
                                    let slot = controller.masterInstallers[idx]
                                    HStack(spacing: 10) {
                                        Toggle("", isOn: $controller.masterInstallers[idx].isSelected)
                                            .labelsHidden()
                                        VStack(alignment: .leading, spacing: 1) {
                                            HStack(spacing: 6) {
                                                Text(slot.displayName).font(.caption.bold())
                                                Text("(\(slot.partitionName))").font(.caption2.monospaced()).foregroundStyle(.secondary)
                                                if slot.requiresRosettaOnArm64 {
                                                    Text("x86_64 createinstallmedia")
                                                        .font(.caption2.bold())
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 1)
                                                        .background(Color.orange.opacity(0.16))
                                                        .foregroundStyle(.orange)
                                                        .clipShape(Capsule())
                                                }
                                            }
                                            Text("Source: \(ByteCountFormatter.string(fromByteCount: slot.sourceSizeBytes, countStyle: .file)) • Recommended: \(slot.recommendedGB) GB")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Stepper("\(slot.allocatedGB) GB", value: $controller.masterInstallers[idx].allocatedGB, in: max(8, slot.recommendedGB - 4)...64)
                                            .controlSize(.small)
                                            .font(.caption.monospacedDigit())
                                            .frame(width: 115)
                                    }
                                    .padding(.vertical, 3)
                                }
                            }

                            if needsRosettaWarning {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                    Text("An older Intel-only macOS Installer (Catalina/Big Sur) requires Rosetta 2 on Apple Silicon. Run 'softwareupdate --install-rosetta' in Terminal first.")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        .padding(6)
                    }

                    // 3. Bootable Live OS Partitions
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("3. Bootable Live OS Partitions (Restored from Your Golden Master DMGs)")
                                    .font(.headline)
                                Spacer()
                                Button("Auto-Fit Recommended Sizes") {
                                    autoFitAllSlots()
                                }
                                .controlSize(.small)
                            }

                            Text("Each Live OS partition is restored via isolated slice ASR + automatic Intel apfs.efi Jumpstart embed + Preboot bless so Intel Macs can Option-boot straight into a live desktop.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            if controller.masterLiveOSes.isEmpty {
                                Text("No Golden Master .dmg images found in \(controller.hostWorkspacePath)/imgs. Sync your images to the Host Mac Workspace first.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(controller.masterLiveOSes.indices, id: \.self) { idx in
                                    let slot = controller.masterLiveOSes[idx]
                                    HStack(spacing: 10) {
                                        Toggle("", isOn: $controller.masterLiveOSes[idx].isSelected)
                                            .labelsHidden()
                                        VStack(alignment: .leading, spacing: 1) {
                                            HStack(spacing: 6) {
                                                Text(slot.bootLabel).font(.caption.bold())
                                                Text("(\(slot.partitionName))").font(.caption2.monospaced()).foregroundStyle(.secondary)
                                            }
                                            Text("\(slot.displayName) • Est. Restored: \(ByteCountFormatter.string(fromByteCount: slot.estimatedRestoredBytes, countStyle: .file)) • Rec: \(slot.recommendedGB) GB")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Stepper("\(slot.allocatedGB) GB", value: $controller.masterLiveOSes[idx].allocatedGB, in: max(25, slot.recommendedGB - 10)...250, step: 5)
                                            .controlSize(.small)
                                            .font(.caption.monospacedDigit())
                                            .frame(width: 115)
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                        .padding(6)
                    }

                    // 4. Main 'os' Imaging Partition & Auto-Sync
                    GroupBox("4. Main Imaging Partition & Automated App/Image Sync") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                Text("Volume Name:").font(.caption.bold())
                                TextField("os", text: $mainVolumeName)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 120)

                                Text("Filesystem:").font(.caption.bold())
                                Picker("Filesystem", selection: $mainFS) {
                                    ForEach(MasterMainFSFormat.allCases) { fs in
                                        Text(fs.displayLabel).tag(fs)
                                    }
                                }
                                .labelsHidden()
                            }

                            HStack(spacing: 16) {
                                Toggle("Sync Host Intel DMGs (imgs/)", isOn: $syncIntelDMGs).font(.caption)
                                Toggle("Sync Host Apple Silicon IPSWs (ipsw/)", isOn: $syncAppleSiliconIPSWs).font(.caption)
                                Toggle("Sync Host Installers (installers/)", isOn: $syncLocalInstallers).font(.caption)
                            }
                        }
                        .padding(6)
                    }

                    // Validation & Collision Guards
                    if let collision = sourceCollisionError {
                        HStack(spacing: 8) {
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                            Text(collision).font(.caption.bold()).foregroundStyle(.red)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: spaceSummary.isValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(spaceSummary.isValid ? .green : .red)
                            Text(spaceSummary.validationMessage)
                                .font(.caption)
                                .foregroundStyle(spaceSummary.isValid ? Color.primary : Color.red)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background((spaceSummary.isValid ? Color.green : Color.red).opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    if !controller.dryRunMode {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .foregroundStyle(.red)
                            Text("Destructive Whole-Disk Format: Type ERASE to confirm wiping \(selectedDisk?.deviceNode ?? "the selected disk"):")
                                .font(.caption.bold())
                            TextField("ERASE", text: $eraseConfirmText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 90)
                        }
                    }
                }
            }
            .frame(maxHeight: 500)

            // Footer
            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    guard let disk = selectedDisk else { return }
                    let useRemainder = useAutoDetectDiskSize
                    let explicitMain = max(10, spaceSummary.remainingMainOSGB)
                    Task {
                        await controller.startMasterDriveBuild(
                            targetDisk: disk,
                            mainVolumeName: mainVolumeName,
                            mainFS: mainFS,
                            useRemainderForMain: useRemainder,
                            mainExplicitGB: explicitMain,
                            installers: controller.masterInstallers,
                            liveOSes: controller.masterLiveOSes,
                            syncIntelDMGs: syncIntelDMGs,
                            syncAppleSiliconIPSWs: syncAppleSiliconIPSWs,
                            syncLocalInstallers: syncLocalInstallers
                        )
                    }
                } label: {
                    Label(
                        controller.dryRunMode ? "Simulate Master Drive Build (Dry-Run)" : "Erase & Build Master Multi-Boot Drive",
                        systemImage: "bolt.shield.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.dryRunMode ? .orange : .purple)
                .disabled(!canLaunchBuild)
            }
        }
        .padding(20)
        .frame(width: 820)
        .onAppear {
            if selectedDiskID.isEmpty, let first = eligibleExternalDisks.first {
                selectedDiskID = first.id
            }
        }
        .onChange(of: controller.connectedDisks) { _, _ in
            if !eligibleExternalDisks.contains(where: { $0.id == selectedDiskID }) {
                selectedDiskID = eligibleExternalDisks.first?.id ?? ""
            }
        }
    }

    private var visualPartitionBar: some View {
        let total = max(1.0, Double(spaceSummary.usableBudgetGB))
        let instFrac = min(1.0, Double(spaceSummary.installersTotalGB) / total)
        let liveFrac = min(max(0, 1.0 - instFrac), Double(spaceSummary.liveOSTotalGB) / total)
        let mainFrac = max(0.0, Double(max(0, spaceSummary.remainingMainOSGB)) / total)

        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    if spaceSummary.installersTotalGB > 0 {
                        Rectangle()
                            .fill(Color.orange)
                            .frame(width: max(8, geo.size.width * instFrac))
                    }
                    if spaceSummary.liveOSTotalGB > 0 {
                        Rectangle()
                            .fill(Color.purple)
                            .frame(width: max(8, geo.size.width * liveFrac))
                    }
                    Rectangle()
                        .fill(spaceSummary.isValid ? Color.blue : Color.red.opacity(0.6))
                        .frame(width: max(8, geo.size.width * mainFrac))
                }
                .clipShape(Capsule())
            }
            .frame(height: 12)

            HStack(spacing: 14) {
                legendDot(.orange, "USB Installers: \(spaceSummary.installersTotalGB) GB")
                legendDot(.purple, "Live OS: \(spaceSummary.liveOSTotalGB) GB")
                legendDot(spaceSummary.isValid ? .blue : .red, "Main '\(mainVolumeName)': \(spaceSummary.remainingMainOSGB) GB")
                Spacer()
                Text("Budget: \(spaceSummary.usableBudgetGB) GB / \(spaceSummary.physicalDiskGB) GB usable")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func autoFitAllSlots() {
        for i in controller.masterInstallers.indices {
            controller.masterInstallers[i].allocatedGB = controller.masterInstallers[i].recommendedGB
        }
        for i in controller.masterLiveOSes.indices {
            controller.masterLiveOSes[i].allocatedGB = controller.masterLiveOSes[i].recommendedGB
        }
    }
}

// MARK: - 4. Non-Destructive Batch Existing-Partition Installers Sheet

struct BatchExistingPartitionInstallersSheet: View {
    @Bindable var controller: AppController
    @Environment(\.dismiss) private var dismiss

    @State private var assignments: [String: String] = [:] // volumeMountPoint -> installerPath

    private var candidateVolumes: [MountedVolumeInfo] {
        controller.externalPartitionVolumes
    }

    private var validPairs: [(installerPath: String, volumePath: String, label: String)] {
        candidateVolumes.compactMap { vol in
            guard let instPath = assignments[vol.mountPoint], !instPath.isEmpty else { return nil }
            let instName = URL(fileURLWithPath: instPath).deletingPathExtension().lastPathComponent
            return (installerPath: instPath, volumePath: vol.mountPoint, label: "\(vol.volumeName) ← \(instName)")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Batch Bootable Installers on Existing Partitions")
                        .font(.title3.bold())
                    Text("Non-destructively flashes macOS installers onto pre-existing external drive partitions without touching your main 'os' imaging volume.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            if candidateVolumes.isEmpty {
                Text("No eligible external partitions found (your active imaging volume is automatically protected). Create partitions first or use the Whole-Disk Master Drive Builder.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 24)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(candidateVolumes) { vol in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(vol.volumeName)
                                        .font(.subheadline.bold())
                                    Text("\(vol.mountPoint) • \(vol.deviceNode)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Picker("Installer", selection: Binding(
                                    get: { assignments[vol.mountPoint] ?? "" },
                                    set: { assignments[vol.mountPoint] = $0 }
                                )) {
                                    Text("— Skip this partition —").tag("")
                                    ForEach(controller.masterInstallers) { inst in
                                        Text("\(inst.displayName) (\(inst.recommendedGB) GB rec.)").tag(inst.sourcePath)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 300)
                            }
                            .padding(8)
                            .background(Color.secondary.opacity(0.07))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .frame(maxHeight: 280)
            }

            HStack {
                Button("Add Installer…") {
                    controller.addCustomInstallerToMasterBuilder()
                }
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    let pairs = validPairs
                    Task { await controller.runBatchExistingPartitionInstallers(pairs: pairs) }
                } label: {
                    Label(
                        controller.dryRunMode ? "Simulate Batch (\(validPairs.count))" : "Flash \(validPairs.count) Partition(s)",
                        systemImage: "bolt.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.dryRunMode ? .orange : .teal)
                .disabled(validPairs.isEmpty || controller.hasRunningJob)
            }
        }
        .padding(20)
        .frame(width: 680)
        .onAppear {
            Task { await controller.prepareMasterDriveBuilder() }
        }
    }
}
