//
//  TargetDiskRestoreView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct TargetDiskRestoreView: View {
    @Bindable var controller: AppController

    // TDM Disk multi-selection
    @State private var selectedDiskIDs: Set<String> = []
    @State private var selectedModelID: String = "MacBookPro16,1"
    @State private var useManualImageOverride: Bool = false
    @State private var manualImageID: String?
    @State private var modelSearchText: String = ""
    @State private var serialInput: String = ""
    @State private var notesInput: String = ""
    @State private var forceCompleteSecurityErase: Bool = false
    @State private var showingEraseConfirmation: Bool = false

    // USB-C DFU & TDM Signal state
    @State private var selectedDFUIDs: Set<String> = []
    @State private var sshBridgeTarget: String = ""
    @State private var showingDFURestoreConfirmation: Bool = false

    private var selectedDisks: [ConnectedDiskInfo] {
        controller.connectedDisks.filter { selectedDiskIDs.contains($0.id) && $0.isTDMTargetAllowed }
    }

    private var eligibleIdleDisks: [ConnectedDiskInfo] {
        controller.tdmCandidateDisks.filter { !controller.runningTargetDiskIDs.contains($0.id) }
    }

    private var selectedDFUDevices: [USBDFUDeviceInfo] {
        controller.usbDFUDevices.filter { selectedDFUIDs.contains($0.id) }
    }

    private var hasLockedDiskSelected: Bool {
        selectedDisks.contains(where: \.isFileVaultLocked)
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

    private var activeOrRecentTDMAndDFUJobs: [ParallelJobState] {
        controller.jobs
            .filter { $0.category == .tdmRestore || $0.category == .dfuSignal }
            .reversed()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                instructionsBanner
                usbDFUSignalSection
                diskSelectionSection
                modelAndImageSection
                qcMetadataSection
                actionRow
                if !activeOrRecentTDMAndDFUJobs.isEmpty {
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
                .help("Simulates restore and DFU commands without erasing target disks.")

                Button {
                    Task {
                        await controller.refreshDisks()
                        await controller.refreshDFUDevices()
                    }
                } label: {
                    Label("Rescan Ports & Disks", systemImage: "arrow.clockwise")
                }
            }
        }
        .alert(
            (hasLockedDiskSelected || forceCompleteSecurityErase)
                ? "Locked SSD — Confirm Complete Security Erase & Restore"
                : "Confirm Destructive Erase & Restore",
            isPresented: $showingEraseConfirmation
        ) {
            Button("Cancel", role: .cancel) {}
            Button(
                controller.dryRunMode
                    ? "Run Dry-Run Simulation (\(selectedDisks.count))"
                    : ((hasLockedDiskSelected || forceCompleteSecurityErase)
                       ? "Complete Security Erase & Restore (\(selectedDisks.count))"
                       : "Erase & Restore \(selectedDisks.count == 1 ? "Now" : "\(selectedDisks.count) Macs")"),
                role: .destructive
            ) {
                let targets = selectedDisks
                let overrideImg = useManualImageOverride ? resolvedImage : nil
                let model = selectedModel
                let serial = serialInput
                let notes = notesInput
                let forceLocked = forceCompleteSecurityErase || hasLockedDiskSelected
                selectedDiskIDs.removeAll()
                Task {
                    await controller.runParallelTDMRestores(
                        targets: targets,
                        model: model,
                        overrideImage: overrideImg,
                        serialOverride: serial,
                        notes: notes,
                        forceEraseLocked: forceLocked
                    )
                }
            }
        } message: {
            Text(confirmationAlertMessage)
        }
        .alert("Confirm USB-C DFU Complete Erase & Restore", isPresented: $showingDFURestoreConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button(
                controller.dryRunMode
                    ? "Simulate DFU Restore (\(selectedDFUDevices.count))"
                    : "Complete DFU Erase & Restore (\(selectedDFUDevices.count))",
                role: .destructive
            ) {
                let targets = selectedDFUDevices
                selectedDFUIDs.removeAll()
                Task { await controller.runParallelDFUAction("restore", devices: targets) }
            }
        } message: {
            let list = selectedDFUDevices.map(\.displayIdentifier).joined(separator: ", ")
            Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")This will run Apple Configurator DFU Restore on \(list), cryptographically wiping bridgeOS and all internal SSD data to reset a locked T2 Mac cleanly.")
        }
    }

    private var confirmationAlertMessage: String {
        guard let img = resolvedImage else { return "" }
        let prefix = controller.dryRunMode ? "[DRY-RUN SIMULATION] " : ""
        let diskSummary = selectedDisks.map { "\($0.deviceNode) (\($0.mediaName) — \($0.formattedSize))" }.joined(separator: ", ")

        var notices: [String] = []
        if hasLockedDiskSelected || forceCompleteSecurityErase {
            notices.append("SECURITY COMPLETE ERASE: No password or FileVault Recovery Key is required. To maintain data security, Yes Restore & Backup will destroy all locked APFS containers and wipe the partition table before restoring a clean macOS image.")
        }
        if selectedDisks.contains(where: \.hasSMARTWarning) {
            notices.append("WARNING: At least one selected SSD reports a SMART failure.")
        }
        if selectedDisks.contains(where: \.hasMDMProfile) {
            notices.append("NOTICE: MDM/DEP enrollment markers were detected on a selected disk.")
        }
        let extra = notices.isEmpty ? "" : "\n\n" + notices.joined(separator: "\n\n")
        return "\(prefix)This will ERASE \(diskSummary) and restore \(img.fileName) for \(selectedModel?.marketingName ?? "Intel Mac").\(extra)"
    }

    private var instructionsBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "bolt.horizontal.circle.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Intel Mac Target Disk Mode — Multi-Device Parallel Restore & USB-C DFU Control")
                    .font(.headline)
                Text("Connect 1–4 target Intel Macs over Thunderbolt/USB-C. Restore multiple Macs simultaneously, send Target Disk Mode / DFU signals, and securely erase FileVault-locked SSDs without needing passwords or recovery keys.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - USB-C DFU Port & Target Disk Mode Signal Panel

    private var usbDFUSignalSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("USB-C DFU Port Detector & Target Disk Mode Signal", systemImage: "cable.connector.horizontal")
                        .font(.headline)
                    Spacer()
                    if controller.isCfgutilInstalled {
                        badge("Apple Configurator Ready", color: .green)
                    } else {
                        badge("Native IOUSB Only", color: .secondary)
                    }
                    Button {
                        Task { await controller.refreshDFUDevices() }
                    } label: {
                        Label("Scan USB-C DFU", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .controlSize(.small)
                    .disabled(controller.isRefreshingDFU)
                }

                if controller.usbDFUDevices.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text("No Apple Mac detected on USB-C DFU/Recovery ports. Connect a USB-C cable to the target Mac's DFU port, or enter a USB-C/Thunderbolt Bridge SSH target below to send a remote Target Disk Mode reboot signal.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(controller.usbDFUDevices) { dev in
                        let isBusy = controller.runningDFUDeviceIDs.contains(dev.id)
                        let isSelected = selectedDFUIDs.contains(dev.id)
                        Button {
                            guard !isBusy else { return }
                            if isSelected {
                                selectedDFUIDs.remove(dev.id)
                            } else {
                                selectedDFUIDs.insert(dev.id)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isBusy
                                      ? "arrow.triangle.2.circlepath.circle.fill"
                                      : (isSelected ? "checkmark.square.fill" : "square"))
                                    .foregroundStyle(isBusy ? .orange : .blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(dev.productName)
                                            .font(.subheadline.bold())
                                        badge(dev.mode.rawValue, color: dev.mode == .dfu ? .purple : .orange)
                                        if isBusy {
                                            badge("RUNNING", color: .orange)
                                        }
                                    }
                                    Text("\(dev.displayIdentifier) • USB PID: \(dev.productIDHex) • Port: \(dev.locationID)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(8)
                            .background(isSelected ? Color.purple.opacity(0.12) : Color.secondary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)
                    }
                }

                HStack(spacing: 10) {
                    TextField("Optional USB-C/Thunderbolt Bridge SSH target (e.g. admin@target-mac.local)", text: $sshBridgeTarget)
                        .textFieldStyle(.roundedBorder)

                    Button {
                        let firstSelected = selectedDFUDevices.first ?? controller.usbDFUDevices.first
                        Task {
                            await controller.sendTDMSignal(device: firstSelected, sshTarget: sshBridgeTarget)
                        }
                    } label: {
                        Label("Send TDM Signal", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)

                    if !controller.usbDFUDevices.isEmpty {
                        Button {
                            let targets = selectedDFUDevices.isEmpty ? controller.usbDFUDevices : selectedDFUDevices
                            Task { await controller.runParallelDFUAction("revive", devices: targets) }
                        } label: {
                            Label(
                                "DFU Revive (\(selectedDFUDevices.isEmpty ? controller.usbDFUDevices.count : selectedDFUDevices.count))",
                                systemImage: "bolt.heart.fill"
                            )
                        }
                        .disabled(!controller.isCfgutilInstalled)

                        Button {
                            if selectedDFUIDs.isEmpty {
                                selectedDFUIDs = Set(controller.usbDFUDevices.map(\.id))
                            }
                            showingDFURestoreConfirmation = true
                        } label: {
                            Label("DFU Erase & Restore", systemImage: "trash.circle.fill")
                        }
                        .tint(.red)
                        .disabled(!controller.isCfgutilInstalled)
                    }
                }

                Text("Apple Hardware Note: Remote TDM reboot (`nvram target-mode=1 && reboot`) works over USB-C/Thunderbolt Bridge SSH when macOS/Recovery is reachable. In raw T2 BootROM DFU mode, Apple's signed firmware blocks unsigned TDM commands — use **DFU Revive** or **DFU Erase & Restore** here, then hold **T** on power-on to mount Target Disk Mode.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(6)
        }
    }

    // MARK: - 1. Target Disk Selection (Multi-Mac Parallel + FileVault Lock Detection)

    private var diskSelectionSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("1. Select Target Disk(s) — Multi-Mac Parallel Queue")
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
                    Text("No disks detected. Click Rescan Ports & Disks.")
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
                                        if disk.isFileVaultLocked {
                                            badge("LOCKED / NO PASSWORD", color: .red)
                                        } else if disk.encryptedVolumeCount > 0 && disk.isTDMTargetAllowed {
                                            badge("FILEVAULT", color: .orange)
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
                                        } else if disk.isFileVaultLocked {
                                            Text("• Encrypted APFS locked (complete erase available)")
                                                .foregroundStyle(.red)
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

                Divider()

                Toggle(isOn: $forceCompleteSecurityErase) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Complete Security Erase (No Password / No Recovery Key)")
                            .font(.subheadline.weight(.medium))
                        Text("Automatically destroys locked/FileVault APFS containers and wipes partition tables before restoring macOS. Always enforced automatically for locked disks.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
            if let hint = disk.detectedModelHint,
               controller.intelModels.contains(where: { $0.modelIdentifier == hint }) {
                selectedModelID = hint
            }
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
            if hasLockedDiskSelected {
                Label("Locked FileVault SSD detected — will prompt for Complete Security Erase before restore.", systemImage: "lock.trianglebadge.exclamationmark.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if let model = selectedModel, model.hasT2 {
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
                    if hasLockedDiskSelected || forceCompleteSecurityErase {
                        return count > 1 ? "Complete Security Erase & Restore (\(count) Parallel)" : "Complete Security Erase & Restore"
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
        GroupBox("Active & Recent TDM / DFU Queue (\(activeOrRecentTDMAndDFUJobs.count))") {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 8) {
                    ForEach(activeOrRecentTDMAndDFUJobs) { job in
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
