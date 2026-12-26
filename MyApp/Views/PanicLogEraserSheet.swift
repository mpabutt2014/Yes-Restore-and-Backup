//
//  PanicLogEraserSheet.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//
//  Non-disruptive macOS sheet for scanning and erasing kernel panic logs on
//  connected external / Target Disk Mode drives while other bench operations
//  continue uninterrupted in the background.
//

import SwiftUI

struct PanicLogEraserSheet: View {
    @Bindable var controller: AppController
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDiskIDs: Set<String> = []
    @State private var autoEjectAfterErase: Bool = false
    @State private var clearUnifiedLogs: Bool = false
    @State private var expandedScanDiskIDs: Set<String> = []
    @State private var showEraseConfirmation: Bool = false
    @State private var didStartEraseInSession: Bool = false

    // MARK: - Derived Drive & Background State

    /// All connected external physical drives (Host Mac boot/internal disks and virtual DMGs are excluded).
    private var externalDrives: [ConnectedDiskInfo] {
        controller.connectedDisks.filter { !$0.isBootDisk && !$0.isInternal && !$0.isDiskImage }
    }

    private func isDiskBusy(_ disk: ConnectedDiskInfo) -> Bool {
        controller.runningTargetDiskIDs.contains(disk.id)
    }

    private func isDiskSelectable(_ disk: ConnectedDiskInfo) -> Bool {
        disk.isTDMTargetAllowed && !disk.isFileVaultLocked && !isDiskBusy(disk)
    }

    private var idleSelectableDisks: [ConnectedDiskInfo] {
        externalDrives.filter { isDiskSelectable($0) }
    }

    private var selectedIdleDisks: [ConnectedDiskInfo] {
        idleSelectableDisks.filter { selectedDiskIDs.contains($0.id) }
    }

    /// True when any bench operation other than Panic Scan/Erase is currently running in the background.
    private var hasOtherBackgroundOperations: Bool {
        let hasOtherEngineJob = controller.runningJobs.contains { job in
            job.resourceKey?.hasPrefix("panic:") != true
        }
        return hasOtherEngineJob
            || controller.appleSilicon.hasRunningJob
            || controller.appleSilicon.isDownloadingIPSW
            || controller.appleSilicon.isRunningOOBE
            || controller.appleSilicon.isUpdatingContentCache
            || controller.intelT2DFU.hasRunningJob
            || controller.intelT2DFU.isDownloadingFirmware
            || controller.internetRecoveryRescue.isActive
            || controller.isSyncingImages
            || controller.isDeploying
            || controller.isSettingUpHost
            || controller.isCleaningStaging
            || controller.isVerifyingAllImages
    }

    private var hasRunningPanicEraseJob: Bool {
        controller.isErasingTDMPanics
            || controller.runningJobs.contains { $0.resourceKey?.hasPrefix("panic:") == true }
    }

    private func latestPanicEraseJob(for diskID: String) -> ParallelJobState? {
        let key = "panic:\(diskID)"
        if let active = controller.jobs.last(where: { $0.resourceKey == key && $0.isRunning }) {
            return active
        }
        return controller.jobs.last(where: { $0.resourceKey == key })
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    liveContextBanners
                    selectionToolbarCard
                    driveListSection
                }
                .padding(18)
            }
            Divider()
            actionBarSection
            Divider()
            footerSection
        }
        .frame(width: 660)
        .frame(minHeight: 540, idealHeight: 640, maxHeight: 760)
        .onAppear {
            pruneUnavailableSelections()
            if selectedDiskIDs.isEmpty && idleSelectableDisks.count == 1, let only = idleSelectableDisks.first {
                selectedDiskIDs.insert(only.id)
            }
        }
        .onChange(of: controller.connectedDisks) { _, _ in
            pruneUnavailableSelections()
        }
        .onChange(of: controller.runningTargetDiskIDs) { _, _ in
            pruneUnavailableSelections()
        }
        .alert(
            "Erase Kernel Panic Logs?",
            isPresented: $showEraseConfirmation
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Erase Panic Logs (\(selectedIdleDisks.count))", role: .destructive) {
                launchEraseInBackground()
            }
        } message: {
            let count = selectedIdleDisks.count
            let ejectNote = autoEjectAfterErase
                ? "Drives will auto-eject after erasure finishes."
                : "Drives will stay mounted and be re-scanned automatically to verify 0 panic logs remain."
            let unifiedNote = clearUnifiedLogs ? " Unified diagnostic logs will also be cleared." : ""
            Text("Permanently remove kernel panic logs from \(count) selected external / TDM drive(s). macOS, apps, and user data stay untouched.\(unifiedNote)\n\n\(ejectNote)")
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                    .fill(Color.orange.opacity(0.16))
                    .frame(width: 40, height: 40)
                Image(systemName: "flame.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("Panic Log Eraser")
                        .font(.headline)
                    StatusPill(text: "Non-Destructive", icon: "checkmark.shield.fill", tint: .green)
                    if controller.dryRunMode {
                        StatusPill(text: "DRY-RUN", icon: "wand.and.stars", tint: .orange)
                    }
                }
                Text("Scan & erase kernel panic logs on external / TDM drives without interrupting other bench operations.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Button {
                    Task { await controller.refreshDisks() }
                } label: {
                    if controller.isRefreshingDisks {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Refresh Drives", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(controller.isRefreshingDisks)
                .help("Re-scan connected external and Target Disk Mode drives")

                Button {
                    closeSheet()
                } label: {
                    Label("Done", systemImage: "xmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .help("Close Panic Log Eraser and return to main page")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: - Non-Disruptive Live Banners

    @ViewBuilder
    private var liveContextBanners: some View {
        if hasOtherBackgroundOperations {
            InlineNoticeBar(
                icon: "bolt.shield.fill",
                message: "Other operations continue uninterrupted in the background — busy drives are automatically locked.",
                tone: .info
            )
        }

        if didStartEraseInSession && hasRunningPanicEraseJob {
            InlineNoticeBar(
                icon: "arrow.triangle.2.circlepath",
                message: "Panic log erasure is running in parallel on your selected drive(s). You can return to the main workbench now while it completes.",
                tone: .success
            ) {
                Button("Return to Main Page (Runs in Background)") {
                    closeSheet()
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .green, compact: true))
            }
        }
    }

    // MARK: - Selection Controls & Options

    private var selectionToolbarCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Connected External / TDM Drives")
                        .font(.subheadline.weight(.semibold))

                    StatusPill(
                        text: "\(idleSelectableDisks.count) idle / \(externalDrives.count) total",
                        icon: "externaldrive.fill",
                        tint: idleSelectableDisks.isEmpty ? .secondary : .blue
                    )

                    Spacer()

                    Button("Select All Idle") {
                        selectedDiskIDs = Set(idleSelectableDisks.map(\.id))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(idleSelectableDisks.isEmpty)

                    Button("Clear Selection") {
                        selectedDiskIDs.removeAll()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(selectedDiskIDs.isEmpty)
                }

                Divider()

                FlowLayout(spacing: 16, lineSpacing: 8) {
                    Toggle("Auto-Eject Drives After Erase", isOn: $autoEjectAfterErase)
                        .toggleStyle(.checkbox)
                        .font(.caption.weight(.medium))

                    Toggle("Also Clear Unified Diagnostic Logs", isOn: $clearUnifiedLogs)
                        .toggleStyle(.checkbox)
                        .font(.caption.weight(.medium))
                }
            }
            .padding(6)
        }
    }

    // MARK: - Drive Picker List

    @ViewBuilder
    private var driveListSection: some View {
        if externalDrives.isEmpty {
            GroupBox {
                VStack(spacing: 10) {
                    Image(systemName: "externaldrive.badge.questionmark")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No External or Target Disk Mode Drives Detected")
                        .font(.subheadline.weight(.semibold))
                    Text("Connect a Target Disk Mode Mac (hold T at boot) or external macOS SSD, then click Refresh Drives. Host Mac internal disks are permanently protected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Button {
                        Task { await controller.refreshDisks() }
                    } label: {
                        Label("Refresh Drives", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))
                    .disabled(controller.isRefreshingDisks)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            }
        } else {
            VStack(spacing: 8) {
                ForEach(externalDrives) { disk in
                    driveRow(for: disk)
                }
            }
        }
    }

    private func driveRow(for disk: ConnectedDiskInfo) -> some View {
        let busy = isDiskBusy(disk)
        let selectable = isDiskSelectable(disk)
        let isSelected = selectable && selectedDiskIDs.contains(disk.id)
        let scan = controller.panicScanResultsByDiskID[disk.id]
        let eraseJob = latestPanicEraseJob(for: disk.id)
        let isExpanded = expandedScanDiskIDs.contains(disk.id)
        let mountedNames = disk.volumes.map(\.volumeName).filter { !$0.isEmpty }
        let mountSummary = mountedNames.isEmpty ? "Unmounted / Raw APFS" : mountedNames.joined(separator: ", ")

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    toggleSelection(for: disk)
                } label: {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .font(.title3)
                        .foregroundStyle(
                            !selectable
                                ? Color.secondary.opacity(0.4)
                                : (isSelected ? Color.accentColor : Color.secondary)
                        )
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .disabled(!selectable)
                .accessibilityLabel(isSelected ? "Deselect \(disk.deviceIdentifier)" : "Select \(disk.deviceIdentifier)")

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(disk.mediaName.isEmpty ? disk.deviceIdentifier : disk.mediaName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selectable ? .primary : .secondary)
                            .lineLimit(1)

                        Text(disk.deviceNode)
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(.secondary)

                        Text("• \(disk.formattedSize)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        if !disk.busProtocol.isEmpty {
                            Text("• \(disk.busProtocol)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        if let model = disk.detectedModelHint, !model.isEmpty {
                            Label(model, systemImage: "laptopcomputer")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let serial = disk.detectedSerialHint, !serial.isEmpty {
                            Label(serial, systemImage: "barcode")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Label(mountSummary, systemImage: mountedNames.isEmpty ? "eject.circle" : "externaldrive.connected.to.line.below")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    FlowLayout(spacing: 6, lineSpacing: 4) {
                        // Lock / protection status badges
                        if busy {
                            StatusPill(text: "Busy — Locked", icon: "lock.fill", tint: .orange)
                        } else if disk.isImagingDrive {
                            StatusPill(text: "Protected Imaging Drive", icon: "shield.fill", tint: .purple)
                        } else if disk.isFileVaultLocked {
                            StatusPill(text: "FileVault Locked", icon: "lock.shield.fill", tint: .orange)
                        } else if !disk.isTDMTargetAllowed {
                            StatusPill(text: disk.safetyBlockReason ?? "Protected", icon: "hand.raised.fill", tint: .purple)
                        }

                        // Panic scan result badge
                        if let scan {
                            panicScanBadge(for: scan)
                        }

                        // Live / recent erase status pill
                        if let eraseJob {
                            eraseJobStatusPill(for: eraseJob)
                        }
                    }
                    .padding(.top, 2)
                }

                Spacer(minLength: 4)
            }

            if let scan {
                if let err = scan.errorMessage, !err.isEmpty {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .padding(.leading, 32)
                } else if !scan.files.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Button {
                            if isExpanded {
                                expandedScanDiskIDs.remove(disk.id)
                            } else {
                                expandedScanDiskIDs.insert(disk.id)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                Text(isExpanded ? "Hide detected panic files" : "Show \(scan.files.count) sample panic file(s)")
                                    .font(.caption2.weight(.medium))
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        if isExpanded {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(scan.files.prefix(8).enumerated()), id: \.offset) { _, file in
                                    Text("• \(file)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                if scan.files.count > 8 {
                                    Text("…and \(scan.files.count - 8) more artifact(s)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                                    .fill(Color.red.opacity(0.06))
                            )
                        }
                    }
                    .padding(.leading, 32)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .stroke(
                    isSelected
                        ? Color.accentColor.opacity(0.55)
                        : (busy ? Color.orange.opacity(0.35) : Color.primary.opacity(0.08)),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        .onTapGesture {
            if selectable {
                toggleSelection(for: disk)
            }
        }
    }

    @ViewBuilder
    private func panicScanBadge(for scan: PanicLogScanResult) -> some View {
        if scan.fileVaultLocked {
            StatusPill(text: "FileVault Locked (Scan Blocked)", icon: "lock.fill", tint: .orange)
        } else if scan.errorMessage != nil {
            StatusPill(text: "Scan Error", icon: "exclamationmark.triangle.fill", tint: .red)
        } else if scan.totalCount == 0 {
            StatusPill(text: "0 panic logs (Clean)", icon: "checkmark.circle.fill", tint: .green)
        } else {
            let detail = scan.bridgeCount > 0
                ? "\(scan.totalCount) panic log(s) found (\(scan.bridgeCount) T2/Bridge)"
                : "\(scan.totalCount) panic log(s) found"
            StatusPill(text: detail, icon: "exclamationmark.octagon.fill", tint: .red)
        }
    }

    @ViewBuilder
    private func eraseJobStatusPill(for job: ParallelJobState) -> some View {
        if job.isRunning {
            let pct = Int(min(max(job.progress, 0), 1) * 100)
            StatusPill(text: "Erasing… \(pct)%", icon: "arrow.triangle.2.circlepath", tint: .blue)
        } else if !job.didFail {
            StatusPill(text: "Erased OK", icon: "checkmark.seal.fill", tint: .green)
        } else {
            StatusPill(text: "Failed", icon: "xmark.octagon.fill", tint: .red)
        }
    }

    // MARK: - Primary Action Bar

    private var actionBarSection: some View {
        HStack(spacing: 10) {
            Button {
                let targets = selectedIdleDisks
                guard !targets.isEmpty else { return }
                Task { @MainActor in
                    await controller.scanTDMPanicLogs(for: targets)
                }
            } label: {
                if controller.isScanningTDMPanics {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Scanning…")
                    }
                } else {
                    Label("Scan Selected (\(selectedIdleDisks.count))", systemImage: "magnifyingglass")
                }
            }
            .buttonStyle(BenchSecondaryButtonStyle(tint: .blue))
            .disabled(selectedIdleDisks.isEmpty || controller.isScanningTDMPanics || controller.isErasingTDMPanics)

            Button {
                showEraseConfirmation = true
            } label: {
                if controller.isErasingTDMPanics {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text("Erasing Panic Logs…")
                    }
                } else {
                    Label(
                        controller.dryRunMode
                            ? "Simulate Erase (\(selectedIdleDisks.count))"
                            : "Erase Panic Logs (\(selectedIdleDisks.count))",
                        systemImage: "flame.fill"
                    )
                }
            }
            .buttonStyle(BenchPrimaryButtonStyle(tint: controller.dryRunMode ? .orange : .red))
            .disabled(selectedIdleDisks.isEmpty || controller.isErasingTDMPanics || controller.isScanningTDMPanics)

            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.02))
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 10) {
            if controller.isScanningTDMPanics || controller.isErasingTDMPanics {
                ProgressView()
                    .controlSize(.small)
            }
            Text(footerStatusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Spacer(minLength: 8)

            Button {
                closeSheet()
            } label: {
                Label("Done & Return to Main Page", systemImage: "arrow.uturn.backward")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }

    private var footerStatusText: String {
        if let banner = controller.statusBanner, !banner.isEmpty {
            return banner
        }
        if controller.isScanningTDMPanics {
            return "Scanning selected drive(s) for kernel panic artifacts…"
        }
        if controller.isErasingTDMPanics {
            return "Erasing panic logs in parallel — safe to close and return to main page."
        }
        if selectedIdleDisks.isEmpty {
            return "Select one or more idle external / TDM drives to scan or erase panic logs."
        }
        return "\(selectedIdleDisks.count) drive(s) selected and ready."
    }

    // MARK: - Actions

    private func toggleSelection(for disk: ConnectedDiskInfo) {
        guard isDiskSelectable(disk) else { return }
        if selectedDiskIDs.contains(disk.id) {
            selectedDiskIDs.remove(disk.id)
        } else {
            selectedDiskIDs.insert(disk.id)
        }
    }

    private func pruneUnavailableSelections() {
        let validIDs = Set(idleSelectableDisks.map(\.id))
        selectedDiskIDs = selectedDiskIDs.intersection(validIDs)
    }

    private func launchEraseInBackground() {
        let targets = selectedIdleDisks
        guard !targets.isEmpty else { return }
        let eject = autoEjectAfterErase
        let unified = clearUnifiedLogs
        didStartEraseInSession = true
        // Unstructured Task outlives sheet dismissal so erasure continues seamlessly in the background.
        Task { @MainActor in
            await controller.eraseTDMPanicLogs(
                for: targets,
                clearUnifiedLogs: unified,
                autoEject: eject
            )
        }
    }

    private func closeSheet() {
        controller.isPanicLogEraserPresented = false
        dismiss()
    }
}
