//
//  BackupAndImagesView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BackupAndImagesView: View {
    @Bindable var controller: AppController

    // Multi-volume parallel backup capture state
    @State private var selectedSourceVolumeIDs: Set<String> = []
    @State private var backupFileName: String = "Intel_macOS_Backup.dmg"
    @State private var cleanOOBEInImage: Bool = true
    @State private var isDropTargeted: Bool = false

    // Overwrite protection state for Backup Capture
    @State private var pendingBackupTargets: [MountedVolumeInfo] = []
    @State private var pendingBackupCustomName: String?
    @State private var conflictingBackupNames: [String] = []
    @State private var showingOverwriteAlert: Bool = false

    // Master Downloader state ("Hello"-Screen Golden Master DMGs)
    @State private var selectedMasterFeedIDs: Set<String> = []
    @State private var directMasterURL: String = ""
    @State private var directMasterFileName: String = ""
    @State private var directMasterSHA: String = ""
    @State private var showingExportMasterFeedSheet: Bool = false

    // Local Installers & USB Builder state
    @State private var isInstallerDropTargeted: Bool = false
    @State private var showMasterWorkflowGuide: Bool = false

    // Image management state
    @State private var inspectingImage: OSImageItem?
    @State private var renamingImage: OSImageItem?
    @State private var renameDraft: String = ""
    @State private var deletingImage: OSImageItem?

    // OOBE reset confirmation state
    @State private var oobeResetVolume: MountedVolumeInfo?

    // Bootable USB & Direct Install sheet state
    @State private var usbFlashInstaller: OfficialInstallerItem?
    @State private var installOSInstaller: OfficialInstallerItem?

    private var eligibleIdleIntelVolumes: [MountedVolumeInfo] {
        controller.mountedIntelSourceVolumes.filter {
            $0.isIntelSystemVolume && !controller.runningBackupVolumeIDs.contains($0.id)
        }
    }

    private var selectedSourceVolumes: [MountedVolumeInfo] {
        controller.mountedIntelSourceVolumes.filter {
            selectedSourceVolumeIDs.contains($0.id)
            && $0.isIntelSystemVolume
            && !controller.runningBackupVolumeIDs.contains($0.id)
        }
    }

    private var selectedMasterFeedItems: [MasterImageFeedItem] {
        controller.masterFeedItems.filter {
            selectedMasterFeedIDs.contains($0.id)
            && !controller.runningMasterDownloadIDs.contains($0.id)
        }
    }

    private var backupQueueJobs: [ParallelJobState] {
        controller.jobs.filter { $0.category == .backup }.reversed()
    }

    private var downloadQueueJobs: [ParallelJobState] {
        controller.jobs.filter { $0.category == .download }.reversed()
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Backup & Images Mode", selection: $controller.selectedBackupTab) {
                ForEach(BackupImagesTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch controller.selectedBackupTab {
                    case .library:
                        imageLibrarySection
                    case .capture:
                        backupCaptureSection
                    case .masterDownloader:
                        masterDownloaderSection
                    case .installerBuilder:
                        installerBuilderSection
                    }

                    LiveConsoleView(controller: controller)
                }
                .padding(20)
            }
        }
        .navigationTitle("Backup & Images")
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
                .help("Simulates backup, download, re-compress, OS install, USB flash, and OOBE reset commands without modifying disks.")

                Button {
                    Task {
                        await controller.refreshImages()
                        await controller.refreshDisks()
                        if controller.selectedBackupTab == .masterDownloader && !controller.masterFeedURL.isEmpty {
                            await controller.refreshMasterFeed()
                        } else if controller.selectedBackupTab == .installerBuilder {
                            await controller.refreshOfficialInstallers()
                        }
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
        .task(id: controller.selectedBackupTab) {
            if controller.selectedBackupTab == .installerBuilder {
                await controller.refreshLocalInstallers()
                if controller.officialInstallers.isEmpty {
                    await controller.refreshOfficialInstallers()
                }
            } else if controller.selectedBackupTab == .masterDownloader,
                      !controller.masterFeedURL.isEmpty,
                      controller.masterFeedItems.isEmpty {
                await controller.refreshMasterFeed()
            }
        }
        .sheet(item: $inspectingImage) { img in
            ImageManifestSheet(image: img)
        }
        .sheet(item: $renamingImage) { img in
            RenameImageSheet(image: img, initialName: renameDraft) { newName in
                Task { await controller.renameImage(img, to: newName) }
            }
        }
        .sheet(item: $usbFlashInstaller) { installer in
            BootableUSBSheet(controller: controller, installer: installer)
        }
        .sheet(item: $installOSInstaller) { installer in
            InstallOSToDiskSheet(
                controller: controller,
                installer: installer,
                onSwitchToUSB: {
                    installOSInstaller = nil
                    usbFlashInstaller = installer
                }
            )
        }
        .sheet(isPresented: $showingExportMasterFeedSheet) {
            ExportMasterFeedSheet(imageCount: controller.images.count) { baseURL in
                controller.exportMasterFeedJSON(baseURL: baseURL)
            }
        }
        .alert(
            "Delete Disk Image Permanently?",
            isPresented: Binding(
                get: { deletingImage != nil },
                set: { if !$0 { deletingImage = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { deletingImage = nil }
            Button("Delete Image", role: .destructive) {
                if let img = deletingImage {
                    deletingImage = nil
                    Task { await controller.deleteImage(img) }
                }
            }
        } message: {
            if let img = deletingImage {
                Text("This will permanently remove '\(img.fileName)' (and its .json manifest) from \(controller.activeDrivePath)/imgs, reclaiming \(img.formattedSize).")
            }
        }
        .alert(
            "Reset Volume to Clean 'Hello' Screen (OOBE)?",
            isPresented: Binding(
                get: { oobeResetVolume != nil },
                set: { if !$0 { oobeResetVolume = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { oobeResetVolume = nil }
            Button(controller.dryRunMode ? "Simulate OOBE Reset" : "Reset OOBE Now", role: .destructive) {
                if let vol = oobeResetVolume {
                    oobeResetVolume = nil
                    Task { await controller.resetVolumeOOBE(volume: vol) }
                }
            }
        } message: {
            if let vol = oobeResetVolume {
                Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")Removes .AppleSetupDone from '\(vol.volumeName)' (\(vol.mountPoint)) so restored Intel Macs boot straight to the clean macOS 'Hello' Setup Assistant.")
            }
        }
        .alert("Overwrite Existing Disk Image(s)?", isPresented: $showingOverwriteAlert) {
            Button("Cancel", role: .cancel) {
                pendingBackupTargets.removeAll()
                pendingBackupCustomName = nil
                conflictingBackupNames.removeAll()
            }
            Button("Overwrite & Capture", role: .destructive) {
                let targets = pendingBackupTargets
                let customName = pendingBackupCustomName
                let fmt = controller.defaultFormat
                let cleanOOBE = cleanOOBEInImage
                pendingBackupTargets.removeAll()
                pendingBackupCustomName = nil
                conflictingBackupNames.removeAll()
                selectedSourceVolumeIDs.removeAll()
                Task {
                    await controller.runParallelBackupCaptures(
                        volumes: targets,
                        format: fmt,
                        singleCustomFileName: customName,
                        cleanOOBEInImage: cleanOOBE
                    )
                }
            }
        } message: {
            Text("The following image(s) already exist in \(controller.activeDrivePath)/imgs and will be replaced:\n\n\(conflictingBackupNames.joined(separator: "\n"))")
        }
    }

    // MARK: - Tab 1: Image Library & Verification

    private var imageLibrarySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Images in \(controller.activeDrivePath)/imgs")
                        .font(.headline)
                    Text("Drag & drop any .dmg here to import. Inspect manifests, verify SHA-256, rename, delete, or re-compress between ULFO and UDZO.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await controller.verifyAllImagesSHA256() }
                } label: {
                    Label(
                        controller.isVerifyingAllImages ? "Verifying…" : "Verify All SHA-256",
                        systemImage: "checkmark.shield"
                    )
                }
                .disabled(controller.images.isEmpty || controller.verifyingImageID != nil || controller.isVerifyingAllImages)

                Button {
                    Task { await controller.generateMissingManifests() }
                } label: {
                    Label("Generate Missing Manifests", systemImage: "doc.badge.plus")
                }
                .disabled(controller.images.isEmpty)
            }

            if let breakdown = controller.storageBreakdown, breakdown.hasStaleStagingFiles {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stale Temporary Staging Files Detected (\(breakdown.staleStagingURLs.count) item(s))")
                            .font(.subheadline.bold())
                        Text("Interrupted backup/recompress runs left hidden staging files consuming \(breakdown.formattedStaleStaging) in \(controller.activeDrivePath)/imgs.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await controller.cleanStaleStagingFiles() }
                    } label: {
                        Label("Clean Stale Temp (\(breakdown.formattedStaleStaging))", systemImage: "trash.slash")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if let progressText = controller.verifyAllProgressText {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(progressText)
                        .font(.callout)
                    Spacer()
                    ProgressView(value: controller.verificationProgress)
                        .frame(width: 140)
                }
                .padding(10)
                .background(Color.blue.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if let verifyMsg = controller.verificationResultText {
                HStack {
                    Image(systemName: verifyMsg.contains("MISMATCH") ? "xmark.octagon.fill" : "checkmark.seal.fill")
                        .foregroundStyle(verifyMsg.contains("MISMATCH") ? .red : .green)
                    Text(verifyMsg)
                        .font(.callout)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Clear") { controller.verificationResultText = nil }
                        .buttonStyle(.borderless)
                }
                .padding(10)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            VStack(spacing: 8) {
                if controller.images.isEmpty {
                    ContentUnavailableView(
                        "No .dmg Images Found",
                        systemImage: "opticaldiscdrive",
                        description: Text("Drop a .dmg here, capture an Intel Mac in Backup & Capture, or download an official macOS installer.")
                    )
                    .frame(minHeight: 160)
                } else {
                    ForEach(controller.images) { img in
                        HStack(spacing: 12) {
                            Image(systemName: "externaldrive.fill")
                                .font(.title3)
                                .foregroundStyle(img.isUnusedByCatalog ? .orange : .accentColor)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(img.fileName)
                                        .font(.subheadline.bold())
                                    if img.manifest != nil {
                                        badge("MANIFEST", color: .green)
                                    }
                                    if img.isUnusedByCatalog {
                                        badge("UNUSED", color: .orange)
                                    }
                                }
                                Text("\(img.displayOS) • \(img.formattedSize) • Format: \(img.manifest?.compressionFormat ?? "Legacy DMG")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if controller.verifyingImageID == img.id {
                                ProgressView(value: controller.verificationProgress)
                                    .frame(width: 90)
                            } else {
                                Button("Verify") {
                                    Task { await controller.verifyImageSHA256(img) }
                                }
                                .controlSize(.small)
                                .disabled(controller.verifyingImageID != nil || controller.isVerifyingAllImages)
                            }

                            Button("Inspect") {
                                inspectingImage = img
                            }
                            .controlSize(.small)

                            Menu {
                                Button {
                                    controller.revealImageInFinder(img)
                                } label: {
                                    Label("Reveal in Finder", systemImage: "folder")
                                }

                                Button {
                                    inspectingImage = img
                                } label: {
                                    Label("Inspect Manifest & SHA-256", systemImage: "doc.text.magnifyingglass")
                                }

                                Divider()

                                Button {
                                    Task { await controller.recompressImage(img, to: .ulfo) }
                                } label: {
                                    Label("Re-compress to ULFO (Fast LZFSE)", systemImage: "arrow.triangle.2.circlepath")
                                }

                                Button {
                                    Task { await controller.recompressImage(img, to: .udzo) }
                                } label: {
                                    Label("Re-compress to UDZO (Legacy zlib)", systemImage: "archivebox")
                                }

                                Divider()

                                Button {
                                    renameDraft = img.fileName
                                    renamingImage = img
                                } label: {
                                    Label("Rename Image…", systemImage: "pencil")
                                }

                                Button(role: .destructive) {
                                    deletingImage = img
                                } label: {
                                    Label("Delete Image…", systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton)
                            .frame(width: 24)
                        }
                        .padding(10)
                        .background(.quaternary.opacity(0.35))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(8)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [6])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                for provider in providers {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                            Task { @MainActor in
                                await controller.importDroppedDMGs([url])
                            }
                        }
                    }
                }
                return true
            }
        }
    }

    // MARK: - Tab 2: Multi-Volume Parallel Intel Backup & Capture

    private var backupCaptureSection: some View {
        let spaceReport = controller.backupSpaceReport(for: selectedSourceVolumes)

        return VStack(alignment: .leading, spacing: 14) {
            GroupBox("Error-Proof Multi-Mac Parallel ASR Backup Pipeline") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Select 1 or multiple mounted Intel macOS volumes to capture in parallel (1 Admin prompt, isolated per-job staging):")
                        .font(.subheadline.weight(.medium))
                    Text("1. Verifies Intel (x86_64) & Sequoia 15.2 check  •  2. Purges local snapshots  •  3. Creates isolated GPT APFS staging bundle (-nospotlight)  •  4. Replicates via asr (--toSnapshot UUID) + optional non-destructive OOBE strip  •  5. Converts to ULFO/UDZO DMG with live % progress  •  6. Runs asr imagescan --nostream, writes .json manifest & logs to Audit History.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }

            spaceGuardBanner(report: spaceReport, label: "Pre-Flight Capture Space Guard (\(max(1, selectedSourceVolumes.count)) Volume(s))")

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("1. Select Source Intel macOS Volume(s) & OOBE Check")
                            .font(.headline)
                        Spacer()
                        if eligibleIdleIntelVolumes.count > 1 {
                            Button("Select All Intel (\(eligibleIdleIntelVolumes.count))") {
                                selectedSourceVolumeIDs = Set(eligibleIdleIntelVolumes.map(\.id))
                            }
                            .controlSize(.small)
                        }
                        if !selectedSourceVolumeIDs.isEmpty {
                            Button("Clear") {
                                selectedSourceVolumeIDs.removeAll()
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.bottom, 2)

                    if controller.mountedIntelSourceVolumes.isEmpty {
                        Text("No mounted macOS system volumes detected. Connect one or more Intel Macs in Target Disk Mode or external bootable Intel SSDs and click Refresh.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(6)
                    } else {
                        ForEach(controller.mountedIntelSourceVolumes) { vol in
                            let isBusy = controller.runningBackupVolumeIDs.contains(vol.id)
                            let isSelected = selectedSourceVolumeIDs.contains(vol.id)
                            let canSelect = vol.isIntelSystemVolume && !isBusy

                            HStack(spacing: 10) {
                                Button {
                                    guard canSelect else { return }
                                    if isSelected {
                                        selectedSourceVolumeIDs.remove(vol.id)
                                    } else {
                                        selectedSourceVolumeIDs.insert(vol.id)
                                        if selectedSourceVolumeIDs.count == 1, let ver = vol.detectedOSVersion {
                                            let major = ver.split(separator: ".").first.map(String.init) ?? "macOS"
                                            backupFileName = "Intel_macOS_\(major)_\(ver).dmg"
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: isBusy
                                              ? "arrow.triangle.2.circlepath.circle.fill"
                                              : (vol.isIntelSystemVolume
                                                 ? (isSelected ? "checkmark.square.fill" : "square")
                                                 : "xmark.octagon.fill"))
                                            .foregroundStyle(isBusy ? .orange : (vol.isIntelSystemVolume ? .blue : .red))
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text("\(vol.volumeName) (\(vol.mountPoint))")
                                                    .font(.subheadline.bold())
                                                if isBusy {
                                                    badge("CAPTURING", color: .orange)
                                                }
                                                if vol.isIntelSystemVolume {
                                                    badge(
                                                        vol.isOOBEReady ? "OOBE Ready ('Hello')" : "Needs Sysprep / OOBE",
                                                        color: vol.isOOBEReady ? .green : .orange
                                                    )
                                                }
                                                if vol.hasMDMProfile {
                                                    badge("MDM / DEP", color: .red)
                                                }
                                            }
                                            Text("macOS \(vol.detectedOSVersion ?? "Unknown") (\(vol.detectedOSBuild ?? "")) • \(vol.fileSystem) • \(vol.formattedSize)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(isBusy ? "Active Backup" : (vol.isIntelSystemVolume ? "Intel x86_64 OK" : "Blocked: Non-Intel"))
                                            .font(.caption2.bold())
                                            .foregroundStyle(isBusy ? .orange : (vol.isIntelSystemVolume ? .green : .red))
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!canSelect)

                                if vol.isIntelSystemVolume && !vol.isOOBEReady && vol.mountPoint != "/" && !isBusy {
                                    Button("Reset OOBE") {
                                        oobeResetVolume = vol
                                    }
                                    .controlSize(.small)
                                    .help("Removes .AppleSetupDone directly on the source volume so it boots to the macOS 'Hello' screen.")
                                }
                            }
                            .padding(8)
                            .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .padding(4)
            }

            GroupBox("2. Output DMG Configuration & Non-Destructive OOBE") {
                VStack(alignment: .leading, spacing: 10) {
                    if selectedSourceVolumes.count <= 1 {
                        HStack {
                            Text("Filename:")
                                .frame(width: 90, alignment: .trailing)
                            TextField("e.g. Sequoia_15.3.dmg", text: $backupFileName)
                                .textFieldStyle(.roundedBorder)
                        }
                    } else {
                        HStack {
                            Text("Batch Names:")
                                .frame(width: 90, alignment: .trailing)
                            Text("Auto-named per volume (Intel_macOS_<ver>_<VolumeName>.dmg) for all \(selectedSourceVolumes.count) parallel backups.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                    HStack {
                        Text("Compression:")
                            .frame(width: 90, alignment: .trailing)
                        Picker("Compression", selection: $controller.defaultFormat) {
                            ForEach(DMGCompressionFormat.allCases) { fmt in
                                Text(fmt.displayLabel).tag(fmt)
                            }
                        }
                        .labelsHidden()
                    }
                    HStack {
                        Text("Destination:")
                            .frame(width: 90, alignment: .trailing)
                        Text(selectedSourceVolumes.count > 1
                             ? "\(controller.activeDrivePath)/imgs/ (\(selectedSourceVolumes.count) images)"
                             : "\(controller.activeDrivePath)/imgs/\(backupFileName)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }

                    Divider()

                    Toggle(isOn: $cleanOOBEInImage) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ensure Clean 'Hello' Screen (OOBE) Inside Captured Image Only")
                                .font(.subheadline.weight(.medium))
                            Text("Removes .AppleSetupDone inside the staged backup copy so restored Macs boot directly to Setup Assistant, without modifying the source Mac's disk.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(6)
            }

            HStack {
                Text("Overwrite protection is active: you will be prompted before replacing any existing .dmg with the same filename.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    triggerBackupWithOverwriteCheck()
                } label: {
                    let count = selectedSourceVolumes.count
                    let text: String = {
                        if controller.dryRunMode {
                            return count > 1 ? "Simulate Parallel Backups (\(count))" : "Simulate Backup (Dry-Run)"
                        }
                        return count > 1 ? "Start Parallel Backups (\(count) Volumes)" : "Start ASR Backup Capture"
                    }()
                    Label(text, systemImage: "externaldrive.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    selectedSourceVolumes.isEmpty
                    || (selectedSourceVolumes.count == 1 && backupFileName.trimmingCharacters(in: .whitespaces).isEmpty)
                    || (!controller.dryRunMode && !spaceReport.hasEnoughSpace)
                )
            }

            if !backupQueueJobs.isEmpty {
                jobQueueCard(title: "Active & Recent Backup Queue (\(backupQueueJobs.count))", jobs: backupQueueJobs)
            }
        }
    }

    private func triggerBackupWithOverwriteCheck() {
        let targets = selectedSourceVolumes
        guard !targets.isEmpty else { return }
        let customName = targets.count == 1 ? backupFileName.trimmingCharacters(in: .whitespacesAndNewlines) : nil

        let plannedNames: [String] = targets.map { vol in
            let raw = (targets.count == 1 && !(customName ?? "").isEmpty)
                ? (customName ?? "")
                : AppController.defaultBackupFileName(for: vol)
            return raw.lowercased().hasSuffix(".dmg") ? raw : "\(raw).dmg"
        }

        let existingLower = Set(controller.images.map { $0.fileName.lowercased() })
        let conflicts = plannedNames.filter { existingLower.contains($0.lowercased()) }

        if !conflicts.isEmpty && !controller.dryRunMode {
            pendingBackupTargets = targets
            pendingBackupCustomName = customName
            conflictingBackupNames = conflicts
            showingOverwriteAlert = true
            return
        }

        let fmt = controller.defaultFormat
        let cleanOOBE = cleanOOBEInImage
        selectedSourceVolumeIDs.removeAll()
        Task {
            await controller.runParallelBackupCaptures(
                volumes: targets,
                format: fmt,
                singleCustomFileName: customName,
                cleanOOBEInImage: cleanOOBE
            )
        }
    }

    // MARK: - Tab 3: Master Downloader ("Hello"-Screen Golden Master Restore DMGs)

    private var masterDownloaderSection: some View {
        let spaceReport = controller.downloadSpaceReport(count: max(1, selectedMasterFeedItems.count))
        let existingNamesLower = Set(controller.images.map { $0.fileName.lowercased() })

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "bolt.shield.fill")
                    .font(.title3)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("True 'Hello'-Screen Golden Master .dmg Downloader")
                        .font(.headline)
                    Text("Downloads genuine 3–5 minute ASR-ready Golden Master .dmg images directly into \(controller.activeDrivePath)/imgs with resumable streaming, SHA-256 verification, and automatic asr imagescan.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(10)
            .background(Color.blue.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            spaceGuardBanner(
                report: spaceReport,
                label: "Pre-Flight Master Download Space Guard (\(max(1, selectedMasterFeedItems.count)) Image(s))"
            )

            if !controller.missingRequiredOSVersions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text("Missing Master DMGs in \(controller.activeDrivePath)/imgs: " +
                         controller.missingRequiredOSVersions.map { "macOS \($0.osMajor) \($0.osName) (\($0.modelsCount) Intel models)" }.joined(separator: " • "))
                        .font(.caption)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // 1. Private Master Image Catalog Feed (images.json)
            GroupBox("1. Shop / NAS Master Image Catalog Feed (images.json)") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField(
                            "https://your-nas-or-bucket.example.com/images.json  or  /Volumes/Share/images.json",
                            text: $controller.masterFeedURL
                        )
                        .textFieldStyle(.roundedBorder)

                        Button {
                            Task { await controller.refreshMasterFeed() }
                        } label: {
                            Label(controller.isRefreshingMasterFeed ? "Loading…" : "Load Feed", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(controller.isRefreshingMasterFeed || controller.masterFeedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button {
                            showingExportMasterFeedSheet = true
                        } label: {
                            Label("Export My Drive as images.json", systemImage: "square.and.arrow.up")
                        }
                        .help("Generate a ready-to-host images.json catalog from your existing Master .dmg images (or a sample template).")
                    }

                    if let feedErr = controller.masterFeedError {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(feedErr)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }

                    if !selectedMasterFeedItems.isEmpty {
                        HStack {
                            Text("\(selectedMasterFeedItems.count) Master .dmg image(s) selected for parallel resumable download")
                                .font(.subheadline.bold())
                            Spacer()
                            Button("Clear") { selectedMasterFeedIDs.removeAll() }
                                .controlSize(.small)
                            Button {
                                let batch = selectedMasterFeedItems
                                selectedMasterFeedIDs.removeAll()
                                Task { await controller.downloadMasterImages(batch) }
                            } label: {
                                Label(
                                    controller.dryRunMode
                                        ? "Simulate Download (\(selectedMasterFeedItems.count))"
                                        : "Download Selected (\(selectedMasterFeedItems.count) Parallel)",
                                    systemImage: "arrow.down.circle.fill"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!controller.dryRunMode && !spaceReport.hasEnoughSpace)
                        }
                        .padding(8)
                        .background(Color.accentColor.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    if controller.isRefreshingMasterFeed {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading Master Image Catalog…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(6)
                    } else if controller.masterFeedItems.isEmpty {
                        Text("Point this feed to your workshop NAS, S3/R2 bucket, Cloudflare share, or local images.json to let every bench Mac sync your Golden Master 'Hello'-screen .dmg library in one click.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(controller.masterFeedItems) { item in
                                let isBusy = controller.runningMasterDownloadIDs.contains(item.id)
                                let isSelected = selectedMasterFeedIDs.contains(item.id)
                                let isOnDrive = existingNamesLower.contains(item.fileName.lowercased())
                                let modelCount = controller.intelModels.filter { $0.latestOSMajor == item.osMajor }.count

                                HStack(spacing: 10) {
                                    Button {
                                        guard !isBusy else { return }
                                        if isSelected {
                                            selectedMasterFeedIDs.remove(item.id)
                                        } else {
                                            selectedMasterFeedIDs.insert(item.id)
                                        }
                                    } label: {
                                        Image(systemName: isBusy
                                              ? "arrow.triangle.2.circlepath.circle.fill"
                                              : (isSelected ? "checkmark.square.fill" : "square"))
                                            .foregroundStyle(isBusy ? .orange : .blue)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isBusy)

                                    Image(systemName: isOnDrive ? "checkmark.seal.fill" : "externaldrive.badge.icloud")
                                        .font(.title3)
                                        .foregroundStyle(isOnDrive ? .green : .blue)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(item.displayLabel)
                                                .font(.subheadline.bold())
                                            if item.cleanOOBE != false {
                                                badge("OOBE 'HELLO' READY", color: .green)
                                            }
                                            if item.sha256 != nil {
                                                badge("SHA-256", color: .blue)
                                            }
                                            if isOnDrive {
                                                badge("ON DRIVE", color: .green)
                                            } else if modelCount > 0 {
                                                badge("NEEDED BY \(modelCount) MODELS", color: .orange)
                                            }
                                            if isBusy {
                                                badge("DOWNLOADING", color: .orange)
                                            }
                                        }
                                        Text("\(item.fileName) • \(item.formattedSize)\(item.notes.map { " • \($0)" } ?? "")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }

                                    Spacer()

                                    Button {
                                        Task { await controller.downloadMasterImages([item]) }
                                    } label: {
                                        Label(
                                            isBusy ? "Downloading…" : (isOnDrive ? "Re-Download" : "Download → Drive"),
                                            systemImage: "arrow.down.circle.fill"
                                        )
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(isBusy || (!controller.dryRunMode && !controller.downloadSpaceReport(count: 1).hasEnoughSpace))
                                }
                                .padding(8)
                                .background(isSelected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
                .padding(6)
            }

            // 2. Direct Master .dmg URL or Local Master File Import
            GroupBox("2. Direct Master .dmg URL or Local Storage Import") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Master URL:")
                            .frame(width: 90, alignment: .trailing)
                        TextField("https://.../Sequoia_15_Intel_Hello.dmg  or  /Volumes/Share/Master.dmg", text: $directMasterURL)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Text("Filename:")
                            .frame(width: 90, alignment: .trailing)
                        TextField("Optional custom filename (auto-detected from URL)", text: $directMasterFileName)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Text("SHA-256:")
                            .frame(width: 90, alignment: .trailing)
                        TextField("Optional SHA-256 hex checksum for strict verification", text: $directMasterSHA)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Button {
                            controller.importLocalMasterDMGs()
                        } label: {
                            Label("Import Local Master .dmg…", systemImage: "folder.badge.plus")
                        }
                        .help("Copy an already-captured Golden Master .dmg (and optional .json manifest) from local storage into \(controller.activeDrivePath)/imgs.")

                        Spacer()

                        Button {
                            let url = directMasterURL
                            let name = directMasterFileName
                            let sha = directMasterSHA
                            Task {
                                await controller.downloadDirectMasterURL(
                                    urlString: url,
                                    fileName: name.isEmpty ? nil : name,
                                    expectedSHA256: sha.isEmpty ? nil : sha
                                )
                            }
                        } label: {
                            Label(
                                controller.dryRunMode ? "Simulate Direct Download" : "Download Master .dmg → Drive",
                                systemImage: "arrow.down.to.line.circle.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            directMasterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || (!controller.dryRunMode && !controller.downloadSpaceReport(count: 1).hasEnoughSpace)
                        )
                    }
                }
                .padding(6)
            }

            if !downloadQueueJobs.isEmpty {
                jobQueueCard(title: "Active & Recent Download Queue (\(downloadQueueJobs.count))", jobs: downloadQueueJobs)
            }
        }
    }

    // MARK: - Tab 4: Local & Apple Installers & Bootable USB Builder

    private var installerBuilderSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Collapsible 3-Step Golden Master Quick Guide
            GroupBox {
                DisclosureGroup(isExpanded: $showMasterWorkflowGuide) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Select a local macOS installer (.app, InstallAssistant.pkg, or .dmg) below — or download an official Apple installer app into /Applications.")
                            .font(.caption)
                        Text("2. Click 'Install → Disk (\"Hello\")' (Intel Host Mac) OR 'Flash → USB' (works on Apple Silicon & Intel Host Macs), boot a clean Intel Mac from it, and stop at the 'Hello' screen (do NOT create a user account).")
                            .font(.caption)
                        Text("3. Connect that Intel Mac in Target Disk Mode (hold T) and capture it once in Backup & Capture → you now have a reusable 3–5 minute 'Hello'-screen Golden Master .dmg!")
                            .font(.caption)
                        HStack {
                            Spacer()
                            Button {
                                controller.selectedBackupTab = .capture
                            } label: {
                                Label("Next Step: Open Backup & Capture →", systemImage: "externaldrive.badge.plus")
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "lightbulb.fill")
                            .foregroundStyle(.yellow)
                        Text("3-Step Guide: How to Turn Any Local / Apple Installer into a 3–5 Min 'Hello'-Screen Master .dmg")
                            .font(.subheadline.bold())
                    }
                }
                .padding(4)
            }

            // Local Storage + Apple Software Update Toolbar
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Local Storage (.app / .pkg / .dmg) & Official Apple Installers")
                        .font(.headline)
                    Text("Auto-scans /Applications & \(controller.activeDrivePath)/installers/ plus any local installer you select or drag-and-drop. Never writes fake installer DMGs into \(controller.activeDrivePath)/imgs/.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()

                Button {
                    controller.pickLocalInstallerFiles()
                } label: {
                    Label("Select Local Installer (.app / .pkg / .dmg)…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    Task { await controller.refreshOfficialInstallers() }
                } label: {
                    Label("Check Apple Updates", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(controller.isRefreshingInstallers)
            }

            // Drag & Drop + Unified Installer List
            VStack(spacing: 8) {
                if controller.isRefreshingInstallers && controller.allAvailableInstallers.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Scanning local storage & querying Apple Software Update catalog…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(18)
                } else if controller.allAvailableInstallers.isEmpty {
                    ContentUnavailableView(
                        "No Local or Apple Installers Listed",
                        systemImage: "shippingbox.and.arrow.backward",
                        description: Text("Click 'Select Local Installer (.app / .pkg / .dmg)…', drag & drop an installer file here, or click 'Check Apple Updates' to download from Apple.")
                    )
                    .frame(minHeight: 150)
                } else {
                    ForEach(controller.allAvailableInstallers) { item in
                        let isBusy = controller.runningDownloadInstallerIDs.contains(item.id)
                        let modelCount = controller.intelModels.filter { $0.latestOSMajor == item.osMajor }.count

                        HStack(spacing: 12) {
                            Image(systemName: iconForInstaller(item))
                                .font(.title3)
                                .foregroundStyle(colorForInstaller(item))

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(item.isInstalledLocally ? item.title : "\(item.title) \(item.version)")
                                        .font(.subheadline.bold())
                                    badge(item.sourceKind.rawValue, color: colorForInstaller(item))
                                    if !item.build.isEmpty {
                                        Text(item.build)
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.secondary.opacity(0.15))
                                            .clipShape(Capsule())
                                    }
                                    if isBusy {
                                        badge("DOWNLOADING", color: .orange)
                                    }
                                }
                                HStack(spacing: 6) {
                                    Text("macOS \(item.osMajor > 0 ? "\(item.osMajor) " : "")\(item.osName) • \(item.formattedSize)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if modelCount > 0 {
                                        Text("• Latest OS for \(modelCount) Intel model(s)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let path = item.localAppPath {
                                    Text(path)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }

                            Spacer()

                            if item.isInstalledLocally {
                                Button {
                                    installOSInstaller = item
                                } label: {
                                    Label("Install → Disk (\"Hello\")", systemImage: "internaldrive.fill")
                                }
                                .controlSize(.small)
                                .help("Erase an external target disk and install clean macOS via startosinstall (Intel Host Mac; .pkg & .dmg auto-unpacked).")

                                Button {
                                    usbFlashInstaller = item
                                } label: {
                                    Label("Flash → USB", systemImage: "externaldrive.badge.bolt")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .help("Create a bootable macOS USB installer via createinstallmedia (supports .app, .pkg, and .dmg).")

                                if item.isUserAddedLocal {
                                    Button(role: .destructive) {
                                        Task { await controller.removeLocalInstaller(item) }
                                    } label: {
                                        Image(systemName: "xmark.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Remove from list (does not delete file on disk).")
                                }
                            } else {
                                Button {
                                    Task { await controller.fetchAppleInstallerApp(item) }
                                } label: {
                                    Label(
                                        isBusy ? "Downloading…" : "Download Installer (.app)",
                                        systemImage: "arrow.down.circle.fill"
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(isBusy)
                                .help("Downloads official Apple 'Install macOS *.app' cleanly into /Applications via softwareupdate.")
                            }
                        }
                        .padding(10)
                        .background(Color.secondary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(8)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        isInstallerDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                        style: StrokeStyle(lineWidth: isInstallerDropTargeted ? 2 : 1, dash: [6])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isInstallerDropTargeted) { providers in
                for provider in providers {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                            Task { @MainActor in
                                await controller.addLocalInstallerURLs([url])
                            }
                        }
                    }
                }
                return true
            }

            if !downloadQueueJobs.isEmpty {
                jobQueueCard(title: "Active & Recent Installer Downloads (\(downloadQueueJobs.count))", jobs: downloadQueueJobs)
            }
        }
    }

    private func iconForInstaller(_ item: OfficialInstallerItem) -> String {
        switch item.sourceKind {
        case .appleCatalog: return "icloud.and.arrow.down.fill"
        case .applicationsFolder: return "app.badge.checkmark.fill"
        case .localApp: return "app.fill"
        case .localPkg: return "shippingbox.fill"
        case .localDMG: return "opticaldiscdrive.fill"
        }
    }

    private func colorForInstaller(_ item: OfficialInstallerItem) -> Color {
        switch item.sourceKind {
        case .appleCatalog: return .blue
        case .applicationsFolder: return .green
        case .localApp: return .purple
        case .localPkg: return .indigo
        case .localDMG: return .teal
        }
    }

    private func jobQueueCard(title: String, jobs: [ParallelJobState]) -> some View {
        GroupBox(title) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 8) {
                    ForEach(jobs) { job in
                        let state = job.asActiveJobState()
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
                                    Text(state.formattedElapsed(now: context.date))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    if let eta = state.formattedETA(now: context.date) {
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

    private func spaceGuardBanner(report: DriveSpaceReport, label: String) -> some View {
        let icon: String
        let color: Color
        let detail: String

        if !report.isMounted {
            icon = "exclamationmark.triangle.fill"
            color = .red
            detail = "Imaging drive '\(report.drivePath)' is not mounted."
        } else if report.hasEnoughSpace {
            icon = "checkmark.shield.fill"
            color = .green
            detail = "\(report.formattedAvailable) free of \(report.formattedTotal) (estimated need: \(report.formattedRequired)) — Ready."
        } else {
            icon = "xmark.octagon.fill"
            color = .red
            detail = "Low free space: \(report.formattedAvailable) free, need ~\(report.formattedRequired) (short by \(report.formattedDeficit)). Free space or delete unused .dmg images first."
        }

        return HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption.bold())
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(10)
        .background(color.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 8))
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

// MARK: - Supporting Sheets (Manifest Inspector, Rename, Bootable USB Creator)

private struct ImageManifestSheet: View {
    let image: OSImageItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(image.fileName)
                        .font(.title3.bold())
                    Text(image.fileURL.path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }

            Divider()

            if let m = image.manifest {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    row("OS Version", "macOS \(m.osMajor) \(m.osName) (\(m.osVersion) • Build \(m.osBuild))")
                    row("Architecture", m.architecture)
                    row("Compression", m.compressionFormat)
                    row("Source Type", m.sourceType ?? "N/A")
                    row("ASR Scanned", m.asrScanned ? "Yes (--nostream verified)" : "No")
                    row("Sealed Snapshot", m.sealedSnapshotUUID.isEmpty ? "N/A" : m.sealedSnapshotUUID)
                    row("Size on Disk", image.formattedSize)
                    row("Created At", m.createdAt)
                    row("Author", m.author ?? AppMetadata.author)
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("SHA-256 Checksum")
                            .font(.caption.bold())
                        Spacer()
                        Button("Copy SHA-256") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(m.sha256, forType: .string)
                        }
                        .controlSize(.small)
                    }
                    Text(m.sha256)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            } else {
                ContentUnavailableView(
                    "Legacy Image (No .json Manifest)",
                    systemImage: "doc.questionmark",
                    description: Text("Inferred OS: \(image.displayOS) • Size: \(image.formattedSize).\nClick 'Generate Missing Manifests' in the Image Library to index this image with SHA-256 metadata.")
                )
            }

            Spacer()
        }
        .padding(18)
        .frame(minWidth: 540, minHeight: 360)
    }

    private func row(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key + ":")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
        }
    }
}

private struct RenameImageSheet: View {
    let image: OSImageItem
    let onConfirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var newName: String

    init(image: OSImageItem, initialName: String, onConfirm: @escaping (String) -> Void) {
        self.image = image
        self.onConfirm = onConfirm
        self._newName = State(initialValue: initialName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename Disk Image")
                .font(.headline)
            Text("Both '\(image.fileName)' and its matching .json sidecar manifest (if present) will be renamed together.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("New filename (.dmg)", text: $newName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Rename") {
                    onConfirm(newName)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newName == image.fileName)
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

private struct BootableUSBSheet: View {
    @Bindable var controller: AppController
    let installer: OfficialInstallerItem
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDiskID: String?
    @State private var showingConfirm = false

    private var selectedDisk: ConnectedDiskInfo? {
        controller.tdmCandidateDisks.first { $0.id == selectedDiskID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Create Bootable macOS USB Installer")
                        .font(.title3.bold())
                    Text("Installer: \(installer.title) (\(installer.sourceKind.rawValue) — auto-supports .app, .pkg & .dmg via createinstallmedia)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
            }

            Divider()

            if controller.tdmCandidateDisks.isEmpty {
                ContentUnavailableView(
                    "No Eligible External USB Drives Found",
                    systemImage: "externaldrive.badge.xmark",
                    description: Text("Insert an external USB flash drive (16 GB+ recommended). Host internal disks and your active imaging drive are automatically excluded.")
                )
                .frame(minHeight: 160)
            } else {
                Text("Select External USB Target Disk (will be ERASED):")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                List(controller.tdmCandidateDisks, selection: $selectedDiskID) { disk in
                    HStack {
                        Image(systemName: "externaldrive.fill")
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(disk.deviceNode) — \(disk.mediaName)")
                                .font(.subheadline.bold())
                            Text("\(disk.formattedSize) • Bus: \(disk.busProtocol)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .tag(disk.id)
                }
                .frame(minHeight: 150)
            }

            HStack {
                Button {
                    Task { await controller.refreshDisks() }
                } label: {
                    Label("Rescan USBs", systemImage: "arrow.clockwise")
                }
                Spacer()
                Button(controller.dryRunMode ? "Simulate USB Flash (Dry-Run)" : "Erase & Create Bootable USB") {
                    showingConfirm = true
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.dryRunMode ? .orange : .red)
                .disabled(selectedDisk == nil)
            }
        }
        .padding(18)
        .frame(minWidth: 500, minHeight: 340)
        .alert("Confirm USB Erase & Flash", isPresented: $showingConfirm) {
            Button("Cancel", role: .cancel) {}
            Button(controller.dryRunMode ? "Simulate Flash" : "Erase & Flash USB", role: .destructive) {
                guard let disk = selectedDisk else { return }
                dismiss()
                Task {
                    await controller.flashInstallerToUSB(installer: installer, targetDisk: disk)
                }
            }
        } message: {
            if let disk = selectedDisk {
                Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")This will ERASE \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize)) and write a bootable \(installer.title) USB installer.")
            }
        }
    }
}

private struct InstallOSToDiskSheet: View {
    @Bindable var controller: AppController
    let installer: OfficialInstallerItem
    let onSwitchToUSB: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDiskID: String?
    @State private var showingConfirm = false

    private var selectedDisk: ConnectedDiskInfo? {
        controller.tdmCandidateDisks.first { $0.id == selectedDiskID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Install Clean macOS to External Disk (\"Hello\" Screen)")
                        .font(.title3.bold())
                    Text("Source: \(installer.title) (\(installer.sourceKind.rawValue)) — erases disk to APFS and runs Apple's startosinstall")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
            }

            Divider()

            if !controller.isHostIntel {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Apple Silicon Host Mac Detected (arm64)")
                            .font(.subheadline.bold())
                        Text("Apple restricts startosinstall from installing Intel (x86_64) macOS directly onto an external disk from an Apple Silicon Host Mac. Use 'Flash → Bootable USB' instead (works on all Macs), boot the Intel Mac from USB, install to 'Hello', and capture your Golden Master .dmg!")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            onSwitchToUSB()
                        } label: {
                            Label("Switch to Flash → Bootable USB", systemImage: "externaldrive.badge.bolt")
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if controller.tdmCandidateDisks.isEmpty {
                ContentUnavailableView(
                    "No Eligible External Target Disks Found",
                    systemImage: "externaldrive.badge.xmark",
                    description: Text("Connect an Intel Mac in Target Disk Mode (T) or an external SSD. Host internal disks and your active imaging drive are automatically protected.")
                )
                .frame(minHeight: 150)
            } else {
                Text("Select External Target Disk (will be ERASED to APFS 'Macintosh HD'):")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                List(controller.tdmCandidateDisks, selection: $selectedDiskID) { disk in
                    HStack {
                        Image(systemName: disk.isThunderbolt ? "bolt.horizontal.circle.fill" : "externaldrive.fill")
                            .foregroundStyle(disk.isThunderbolt ? .orange : .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(disk.deviceNode) — \(disk.mediaName)")
                                .font(.subheadline.bold())
                            Text("\(disk.formattedSize) • Bus: \(disk.busProtocol)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .tag(disk.id)
                }
                .frame(minHeight: 140)
            }

            HStack {
                Button {
                    Task { await controller.refreshDisks() }
                } label: {
                    Label("Rescan Disks", systemImage: "arrow.clockwise")
                }
                Spacer()
                Button(controller.dryRunMode ? "Simulate OS Install (Dry-Run)" : "Erase & Install Clean macOS") {
                    showingConfirm = true
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.dryRunMode ? .orange : .red)
                .disabled(selectedDisk == nil || (!controller.isHostIntel && !controller.dryRunMode))
            }
        }
        .padding(18)
        .frame(minWidth: 540, minHeight: 380)
        .alert("Confirm Erase & Clean macOS Install", isPresented: $showingConfirm) {
            Button("Cancel", role: .cancel) {}
            Button(controller.dryRunMode ? "Simulate Install" : "Erase & Install macOS", role: .destructive) {
                guard let disk = selectedDisk else { return }
                dismiss()
                Task {
                    await controller.installMacOSToTargetDisk(installer: installer, targetDisk: disk)
                }
            }
        } message: {
            if let disk = selectedDisk {
                Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")This will ERASE \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize)) and install clean macOS from \(installer.title). After installation, stop at the 'Hello' screen and capture a 3–5 min Golden Master .dmg!")
            }
        }
    }
}

private struct ExportMasterFeedSheet: View {
    let imageCount: Int
    let onExport: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var baseURL: String = "https://your-nas-or-bucket.example.com/mac-masters"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export Master Image Catalog (images.json)")
                .font(.headline)
            Text(imageCount > 0
                 ? "Generates images.json containing all \(imageCount) .dmg image(s) currently on your active imaging drive (including their SHA-256 checksums if manifests exist)."
                 : "Your drive has no .dmg images yet — this will export a clean 3-entry sample images.json template for Tahoe, Sequoia, and Monterey.")
                .font(.caption)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("Base Download URL (where you will host the .dmg files):")
                    .font(.caption.bold())
                TextField("https://your-nas-or-bucket.example.com/mac-masters", text: $baseURL)
                    .textFieldStyle(.roundedBorder)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Export images.json…") {
                    onExport(baseURL)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}
