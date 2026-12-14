//
//  TargetDiskRestoreView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct TargetDiskRestoreView: View {
    @Bindable var controller: AppController

    @State private var selectedDiskID: String?
    @State private var selectedModelID: String = "MacBookPro16,1"
    @State private var useManualImageOverride: Bool = false
    @State private var manualImageID: String?
    @State private var modelSearchText: String = ""
    @State private var showingEraseConfirmation: Bool = false

    private var selectedDisk: ConnectedDiskInfo? {
        controller.connectedDisks.first { $0.id == selectedDiskID }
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                instructionsBanner
                diskSelectionSection
                modelAndImageSection
                actionRow
                LiveConsoleView(controller: controller)
            }
            .padding(20)
        }
        .navigationTitle("Target Disk Mode Restore (Intel)")
        .toolbar {
            ToolbarItemGroup {
                Toggle("Dry-Run", isOn: $controller.dryRunMode)
                    .toggleStyle(.switch)
                Button {
                    Task { await controller.refreshDisks() }
                } label: {
                    Label("Rescan Disks", systemImage: "arrow.clockwise")
                }
            }
        }
        .alert("Confirm Destructive Erase & Restore", isPresented: $showingEraseConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button(controller.dryRunMode ? "Run Dry-Run Simulation" : "Erase & Restore Now", role: .destructive) {
                guard let disk = selectedDisk else { return }
                let overrideImg = useManualImageOverride ? resolvedImage : nil
                Task {
                    await controller.runTDMRestore(
                        targetDisk: disk,
                        model: selectedModel,
                        overrideImage: overrideImg
                    )
                }
            }
        } message: {
            if let disk = selectedDisk, let img = resolvedImage {
                Text("\(controller.dryRunMode ? "[DRY-RUN SIMULATION] " : "")This will ERASE \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize)) and restore \(img.fileName) for \(selectedModel?.marketingName ?? "Intel Mac").")
            }
        }
    }

    private var instructionsBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "bolt.horizontal.circle.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Intel Mac Target Disk Mode")
                    .font(.headline)
                Text("Power on the target Intel Mac while holding T until the Thunderbolt icon appears, then connect it via Thunderbolt cable. Host internal disks and your imaging drive are permanently locked against accidental erasure.")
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
        GroupBox("1. Select Target Disk (Live DiskArbitration Hot-Plug)") {
            VStack(alignment: .leading, spacing: 8) {
                if controller.connectedDisks.isEmpty {
                    Text("No disks detected. Click Rescan Disks.")
                        .foregroundStyle(.secondary)
                        .padding(8)
                } else {
                    ForEach(controller.connectedDisks) { disk in
                        Button {
                            if disk.isTDMTargetAllowed {
                                selectedDiskID = disk.id
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: disk.isTDMTargetAllowed
                                      ? (selectedDiskID == disk.id ? "checkmark.circle.fill" : "circle")
                                      : "lock.fill")
                                    .foregroundStyle(disk.isTDMTargetAllowed ? .blue : .secondary)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text("\(disk.deviceNode) — \(disk.mediaName)")
                                            .font(.subheadline.weight(.semibold))
                                        if disk.isThunderbolt {
                                            Text("THUNDERBOLT")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.blue.opacity(0.18))
                                                .foregroundStyle(.blue)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text("\(disk.formattedSize) • Bus: \(disk.busProtocol) • SMART: \(disk.smartStatus)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let block = disk.safetyBlockReason {
                                    Text(block)
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                } else {
                                    Text("Eligible Target")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.green)
                                }
                            }
                            .padding(8)
                            .background(selectedDiskID == disk.id ? Color.accentColor.opacity(0.12) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .disabled(!disk.isTDMTargetAllowed)
                    }
                }
            }
            .padding(4)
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
                Label(
                    controller.dryRunMode ? "Simulate TDM Restore (Dry-Run)" : "Erase & Restore Target Mac",
                    systemImage: "bolt.fill"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(controller.dryRunMode ? .orange : .red)
            .disabled(selectedDisk == nil || resolvedImage == nil || controller.activeJob.isRunning)
        }
    }
}
