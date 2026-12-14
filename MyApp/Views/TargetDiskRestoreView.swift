//
//  TargetDiskRestoreView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct TargetDiskRestoreView: View {
    @Bindable var controller: AppController

    @State private var selectedDiskIDs: Set<String> = []
    @State private var selectedModelID: String = "MacBookPro16,1"
    @State private var useManualImageOverride: Bool = false
    @State private var manualImageID: String?
    @State private var modelSearchText: String = ""
    @State private var serialInput: String = ""
    @State private var notesInput: String = ""
    @State private var showingEraseConfirmation: Bool = false

    private var selectedDisks: [ConnectedDiskInfo] {
        controller.connectedDisks.filter { selectedDiskIDs.contains($0.id) && $0.isTDMTargetAllowed }
    }

    private var eligibleIdleDisks: [ConnectedDiskInfo] {
        controller.tdmCandidateDisks.filter { !controller.runningTargetDiskIDs.contains($0.id) }
    }

    private var selectedModel: IntelMacModel? {
        controller.intelModels.first { $0.modelIdentifier == selectedModelID }
    }

    private var filteredModels: [IntelMacModel] {
        guard !modelSearchText.isEmpty else { return controller.intelModels }
        return controller.intelModels.filter {
            $0.modelIdentifier.localizedCaseInsensitiveContains(modelSearchText)
            || $0.marketingName.localizedCaseInsensitiveContains(modelSearchText)
            || $0.latestOSName.localizedCaseInsensitiveContains(modelSearchText)
        }
    }

    private var resolvedImage: OSImageItem? {
        if useManualImageOverride, let manualImageID {
            return controller.images.first { $0.id == manualImageID }
        }
        guard let selectedModel else { return nil }
        return controller.bestImage(for: selectedModel)
    }

    private var activeOrRecentTDMJobs: [ParallelJobState] {
        controller.jobs.filter { $0.targetDiskID != nil }.reversed()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                instructionsBanner
                diskSelectionSection
                modelAndImageSection
                qcMetadataSection
                actionRow
                if !activeOrRecentTDMJobs.isEmpty {
                    parallelQueueSection
                }
                LiveConsoleView(controller: controller)
            }
            .padding(20)
        }
        .navigationTitle("Target Disk Mode Restore (Intel)")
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
                .help("Simulates restore commands without erasing target disks.")

                Button {
                    Task { await controller.refreshDisks() }
                } label: {
                    Label("Rescan Disks", systemImage: "arrow.clockwise")
                }
            }
        }
        .alert("Confirm Destructive Erase & Restore", isPresented: $showingEraseConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button(
                controller.dryRunMode
                    ? "Run Dry-Run Simulation (\(selectedDisks.count))"
                    : "Erase & Restore \(selectedDisks.count == 1 ? "Now" : "\(selectedDisks.count) Macs")",
                role: .destructive
            ) {
                let targets = selectedDisks
                let overrideImg = useManualImageOverride ? resolvedImage : nil
                let model = selectedModel
                let serial = serialInput
                let notes = notesInput
                selectedDiskIDs.removeAll()
                Task {
                    await controller.runParallelTDMRestores(
                        targets: targets,
                        model: model,
                        overrideImage: overrideImg,
                        serialOverride: serial,
                        notes: notes
                    )
                }
            }
        } message: {
            Text(confirmationAlertMessage)
        }
    }

    private var confirmationAlertMessage: String {
        guard let img = resolvedImage else { return "" }
        let prefix = controller.dryRunMode ? "[DRY-RUN SIMULATION] " : ""
        let diskSummary = selectedDisks.map { "\($0.deviceNode) (\($0.mediaName) — \($0.formattedSize))" }.joined(separator: ", ")
        var warnings: [String] = []
        if selectedDisks.contains(where: \.hasSMARTWarning) {
            warnings.append("WARNING: At least one selected SSD reports a SMART failure.")
        }
        if selectedDisks.contains(where: \.hasMDMProfile) {
            warnings.append("NOTICE: MDM/DEP enrollment markers were detected on a selected disk.")
        }
        let warnSuffix = warnings.isEmpty ? "" : "\n\n" + warnings.joined(separator: "\n")
        return "\(prefix)This will ERASE \(diskSummary) and restore \(img.fileName) for \(selectedModel?.marketingName ?? "Intel Mac").\(warnSuffix)"
    }

    private var instructionsBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "bolt.horizontal.circle.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Intel Mac Target Disk Mode — Single & Multi-Mac Parallel Queue")
                    .font(.headline)
                Text("Power on 1–4 target Intel Macs while holding T until the Thunderbolt icon appears, then connect via Thunderbolt cables. Select multiple targets to restore them in parallel. Host internal disks and your imaging drive are permanently locked.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var diskSelectionSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("1. Select Target Disk(s) — Live DiskArbitration Hot-Plug")
                        .font(.headline)
                    Spacer()
                    if eligibleIdleDisks.count > 1 {
                        Button("Select All (\(eligibleIdleDisks.count))") {
                            selectedDiskIDs = Set(eligibleIdleDisks.map(\.id))
                        }
                        .controlSize(.small)
                    }
                    if !selectedDiskIDs.isEmpty {
                        Button("Clear") {
                            selectedDiskIDs.removeAll()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.bottom, 2)

                if controller.connectedDisks.isEmpty {
                    Text("No disks detected. Click Rescan Disks.")
                        .foregroundStyle(.secondary)
                        .padding(8)
                } else {
                    ForEach(controller.connectedDisks) { disk in
                        let isBusy = controller.runningTargetDiskIDs.contains(disk.id)
                        let isSelected = selectedDiskIDs.contains(disk.id)
                        let canSelect = disk.isTDMTargetAllowed && !isBusy

                        Button {
                            guard canSelect else { return }
                            toggleDiskSelection(disk)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: isBusy
                                      ? "arrow.triangle.2.circlepath.circle.fill"
                                      : (disk.isTDMTargetAllowed
                                         ? (isSelected ? "checkmark.square.fill" : "square")
                                         : "lock.fill"))
                                    .foregroundStyle(isBusy ? .orange : (disk.isTDMTargetAllowed ? .blue : .secondary))

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text("\(disk.deviceNode) — \(disk.mediaName)")
                                            .font(.subheadline.weight(.semibold))
                                        if disk.isThunderbolt {
                                            badge("THUNDERBOLT", color: .blue)
                                        }
                                        if isBusy {
                                            badge("RESTORING", color: .orange)
                                        }
                                        if disk.hasSMARTWarning {
                                            badge("SMART FAILING", color: .red)
                                        }
                                        if disk.hasMDMProfile {
                                            badge("MDM / DEP", color: .orange)
                                        }
                                        if let hint = disk.detectedModelHint {
                                            badge(hint, color: .purple)
                                        }
                                        if let sn = disk.detectedSerialHint {
                                            badge("SN: \(sn)", color: .teal)
                                        }
                                    }
                                    HStack(spacing: 8) {
                                        Text("\(disk.formattedSize) • Bus: \(disk.busProtocol) • SMART: \(disk.smartStatus)")
                                        if let osDesc = disk.detectedOSDescription {
                                            Text("• Installed: \(osDesc)")
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if isBusy {
                                    Text("Active Job")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.orange)
                                } else if let block = disk.safetyBlockReason {
                                    Text(block)
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                } else {
                                    Text(isSelected ? "Queued" : "Eligible Target")
                                        .font(.caption2.bold())
                                        .foregroundStyle(isSelected ? .blue : .green)
                                }
                            }
                            .padding(8)
                            .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSelect)
                    }
                }
            }
            .padding(4)
        }
    }

    private func toggleDiskSelection(_ disk: ConnectedDiskInfo) {
        if selectedDiskIDs.contains(disk.id) {
            selectedDiskIDs.remove(disk.id)
        } else {
            selectedDiskIDs.insert(disk.id)
            // Auto-select Intel model if detected from the mounted disk
            if let hint = disk.detectedModelHint,
               controller.intelModels.contains(where: { $0.modelIdentifier == hint }) {
                selectedModelID = hint
            }
            // Auto-fill serial hint when selecting a single disk
            if selectedDiskIDs.count == 1, let sn = disk.detectedSerialHint, !sn.isEmpty {
                serialInput = sn
            }
        }
    }

    private var modelAndImageSection: some View {
        GroupBox("2. Target Intel Mac Model & Automatic Latest OS Image") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    TextField("Search Intel model (e.g. MacBookPro16,1 or 2019)…", text: $modelSearchText)
                        .textFieldStyle(.roundedBorder)
                    Picker("Model", selection: $selectedModelID) {
                        ForEach(filteredModels) { model in
                            Text("\(model.modelIdentifier) — \(model.marketingName) (\(model.latestOSLabel))")
                                .tag(model.modelIdentifier)
                        }
                    }
                    .labelsHidden()
                }

                if let model = selectedModel {
                    HStack(spacing: 16) {
                        Label("Latest Official OS: \(model.latestOSLabel)", systemImage: "sparkles")
                            .font(.subheadline.weight(.medium))
                        Label(model.hasT2 ? "Apple T2 Security Chip" : "Non-T2 Intel Mac", systemImage: model.hasT2 ? "lock.shield.fill" : "cpu")
                            .font(.subheadline)
                            .foregroundStyle(model.hasT2 ? .orange : .secondary)
                    }
                }

                Divider()

                Toggle("Manually override restore .dmg image", isOn: $useManualImageOverride)

                if useManualImageOverride {
                    Picker("Select .dmg Image", selection: $manualImageID) {
                        Text("Choose an image…").tag(String?.none)
                        ForEach(controller.images) { img in
                            Text("\(img.fileName) (\(img.displayOS) • \(img.formattedSize))")
                                .tag(Optional(img.id))
                        }
                    }
                }

                if let img = resolvedImage {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Selected Image: \(img.fileName)")
                                .font(.subheadline.bold())
                            Text("\(img.displayOS) • \(img.formattedSize) • \(img.manifest != nil ? "Verified Manifest" : "Legacy Image")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("No compatible .dmg found in \(controller.activeDrivePath)/imgs for this Intel model. Download or capture one in Backup & Images.")
                            .font(.caption)
                        Spacer()
                        Button("Open Downloader") {
                            controller.selectedBackupTab = .downloader
                            controller.selectedSection = .backupAndImages
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(6)
        }
    }

    private var qcMetadataSection: some View {
        GroupBox("3. Optional QC Audit Metadata (Logged to CSV & PDF Certificate)") {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(selectedDisks.count > 1 ? "Serial Number (Auto per disk in batch mode)" : "Scanned Serial Number")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    TextField("e.g. C02ZK1ABCD12", text: $serialInput)
                        .textFieldStyle(.roundedBorder)
                        .disabled(selectedDisks.count > 1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Technician QC Notes")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    TextField("e.g. Battery replaced, screen clean, Grade A", text: $notesInput)
                        .textFieldStyle(.roundedBorder)
                }
            }
            .padding(6)
        }
    }

    private var actionRow: some View {
        HStack {
            if let model = selectedModel, model.hasT2 {
                Label("T2 Mac reminder: Re-enable Full Security in Startup Security Utility after restore.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer()
            Button {
                showingEraseConfirmation = true
            } label: {
                let count = selectedDisks.count
                let labelText: String = {
                    if controller.dryRunMode {
                        return count > 1 ? "Simulate Parallel TDM Restore (\(count))" : "Simulate TDM Restore (Dry-Run)"
                    }
                    return count > 1 ? "Erase & Restore Selected (\(count) Parallel)" : "Erase & Restore Target Mac"
                }()
                Label(labelText, systemImage: "bolt.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(controller.dryRunMode ? .orange : .red)
            .disabled(selectedDisks.isEmpty || resolvedImage == nil)
        }
    }

    private var parallelQueueSection: some View {
        GroupBox("Active & Recent TDM Restore Queue (\(activeOrRecentTDMJobs.count))") {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 8) {
                    ForEach(activeOrRecentTDMJobs) { job in
                        let jobState = job.asActiveJobState()
                        let isSelected = controller.selectedJobID == job.id
                        HStack(spacing: 10) {
                            Image(systemName: job.isRunning
                                  ? "gearshape.2.fill"
                                  : (job.didFail ? "xmark.circle.fill" : "checkmark.circle.fill"))
                                .foregroundStyle(job.isRunning ? .blue : (job.didFail ? .red : .green))

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(job.title)
                                        .font(.subheadline.bold())
                                    if job.isDryRun {
                                        badge("DRY-RUN", color: .orange)
                                    }
                                    Spacer()
                                    Text(jobState.formattedElapsed(now: context.date))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    if let eta = jobState.formattedETA(now: context.date) {
                                        Text("• \(eta)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.blue)
                                    }
                                    Text("\(Int(job.progress * 100))%")
                                        .font(.caption.bold().monospacedDigit())
                                }
                                ProgressView(value: job.progress)
                                    .progressViewStyle(.linear)
                                    .tint(job.didFail ? .red : .accentColor)
                                Text(job.isRunning ? job.currentStep : (job.lastResultMessage ?? "Finished"))
                                    .font(.caption)
                                    .foregroundStyle(job.didFail ? .red : .secondary)
                                    .lineLimit(1)
                            }

                            if job.isRunning {
                                Button("Cancel", role: .destructive) {
                                    Task { await controller.cancelJob(id: job.id) }
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(8)
                        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            controller.selectJob(job.id)
                        }
                    }
                }
                .padding(4)
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
