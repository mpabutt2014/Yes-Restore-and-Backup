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

    // Multi-version parallel downloader state
    @State private var selectedInstallerIDs: Set<String> = []

    // Image management state
    @State private var inspectingImage: OSImageItem?
    @State private var renamingImage: OSImageItem?
    @State private var renameDraft: String = ""
    @State private var deletingImage: OSImageItem?

    // OOBE reset confirmation state
    @State private var oobeResetVolume: MountedVolumeInfo?

    // Bootable USB creator sheet state
    @State private var usbFlashInstaller: OfficialInstallerItem?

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

    private var selectedInstallers: [OfficialInstallerItem] {
        controller.officialInstallers.filter {
            selectedInstallerIDs.contains($0.id)
            && !controller.runningDownloadInstallerIDs.contains($0.id)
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
                    case .downloader:
                        downloaderSection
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
                .help("Simulates backup, download, re-compress, USB flash, and OOBE reset commands without modifying disks.")

                Button {
                    Task {
                        await controller.refreshImages()
                        await controller.refreshDisks()
                        if controller.selectedBackupTab == .downloader {
                            await controller.refreshOfficialInstallers()
                        }
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
        .task(id: controller.selectedBackupTab) {
            if controller.selectedBackupTab == .downloader && controller.officialInstallers.isEmpty {
                await controller.refreshOfficialInstallers()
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

    // MARK: - Tab 3: Multi-Version Parallel Official Apple macOS Downloader

    private var downloaderSection: some View {
        let spaceReport = controller.downloadSpaceReport(count: max(1, selectedInstallers.count))

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Official Apple macOS Full Installer Downloader → DMG / Bootable USB")
                        .font(.headline)
                    Text("100% native via Apple's built-in softwareupdate catalog. Download or package multiple macOS versions simultaneously, or flash a bootable USB installer.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Format", selection: $controller.defaultFormat) {
                    Text("ULFO").tag(DMGCompressionFormat.ulfo)
                    Text("UDZO").tag(DMGCompressionFormat.udzo)
                }
                .frame(width: 110)

                Button {
                    Task { await controller.refreshOfficialInstallers() }
                } label: {
                    Label("Check Apple Updates", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(controller.isRefreshingInstallers)
            }

            spaceGuardBanner(report: spaceReport, label: "Pre-Flight Download Space Guard (\(max(1, selectedInstallers.count)) Version(s))")

            if !controller.missingRequiredOSVersions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text("Recommended downloads missing from \(controller.activeDrivePath)/imgs: " +
                         controller.missingRequiredOSVersions.map { "macOS \($0.osMajor) \($0.osName) (\($0.modelsCount) Intel models)" }.joined(separator: " • "))
                        .font(.caption)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if !selectedInstallers.isEmpty {
                HStack {
                    Text("\(selectedInstallers.count) macOS version(s) queued for simultaneous download/packaging (1 Admin prompt)")
                        .font(.subheadline.bold())
                    Spacer()
                    Button("Clear Selection") {
                        selectedInstallerIDs.removeAll()
                    }
                    .controlSize(.small)
                    Button {
                        let batch = selectedInstallers
                        let fmt = controller.defaultFormat
                        selectedInstallerIDs.removeAll()
                        Task {
                            await controller.runParallelOfficialDownloads(installers: batch, format: fmt)
                        }
                    } label: {
                        Label(
                            controller.dryRunMode
                                ? "Simulate Parallel Downloads (\(selectedInstallers.count))"
                                : "Download / Package Selected (\(selectedInstallers.count) Parallel)",
                            systemImage: "arrow.down.circle.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!controller.dryRunMode && !spaceReport.hasEnoughSpace)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if controller.isRefreshingInstallers {
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("Querying Apple Software Update catalog for full macOS installers…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            } else if controller.officialInstallers.isEmpty {
                ContentUnavailableView(
                    "No Full Installers Listed Yet",
                    systemImage: "icloud.and.arrow.down",
                    description: Text("Click 'Check Apple Updates' to query Apple's Software Update servers (requires internet connection) or place an 'Install macOS *.app' in /Applications.")
                )
                .frame(minHeight: 150)
            } else {
                VStack(spacing: 8) {
                    ForEach(controller.officialInstallers) { item in
                        let isBusy = controller.runningDownloadInstallerIDs.contains(item.id)
                        let isSelected = selectedInstallerIDs.contains(item.id)

                        HStack(spacing: 12) {
                            Button {
                                guard !isBusy else { return }
                                if isSelected {
                                    selectedInstallerIDs.remove(item.id)
                                } else {
                                    selectedInstallerIDs.insert(item.id)
                                }
                            } label: {
                                Image(systemName: isBusy
                                      ? "arrow.triangle.2.circlepath.circle.fill"
                                      : (isSelected ? "checkmark.square.fill" : "square"))
                                    .foregroundStyle(isBusy ? .orange : .blue)
                            }
                            .buttonStyle(.plain)
                            .disabled(isBusy)

                            Image(systemName: item.isInstalledLocally ? "app.badge.checkmark.fill" : "icloud.and.arrow.down.fill")
                                .font(.title3)
                                .foregroundStyle(item.isInstalledLocally ? .green : .blue)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("\(item.title) \(item.version)")
                                        .font(.subheadline.bold())
                                    Text("Build \(item.build)")
                                        .font(.caption2)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.secondary.opacity(0.15))
                                        .clipShape(Capsule())
                                    if item.isInstalledLocally {
                                        badge("IN /APPLICATIONS", color: .green)
                                    }
                                    if isBusy {
                                        badge("IN PROGRESS", color: .orange)
                                    }
                                }
                                let modelCount = controller.intelModels.filter { $0.latestOSMajor == item.osMajor }.count
                                Text("Size: \(item.formattedSize) • Latest official OS for \(modelCount) Intel Mac model(s)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if item.isInstalledLocally {
                                Button {
                                    usbFlashInstaller = item
                                } label: {
                                    Label("Flash → USB", systemImage: "externaldrive.badge.bolt")
                                }
                                .controlSize(.small)
                                .help("Create a bootable macOS USB installer via Apple's createinstallmedia.")
                            }

                            Button {
                                Task { await controller.downloadAndBuildOfficialDMG(installer: item, format: controller.defaultFormat) }
                            } label: {
                                Label(
                                    isBusy ? "Running…" : (item.isInstalledLocally ? "Package → DMG" : "Download → DMG"),
                                    systemImage: item.isInstalledLocally ? "shippingbox.fill" : "arrow.down.circle.fill"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isBusy || (!controller.dryRunMode && !controller.downloadSpaceReport(count: 1).hasEnoughSpace))
                        }
                        .padding(10)
                        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            if !downloadQueueJobs.isEmpty {
                jobQueueCard(title: "Active & Recent Download Queue (\(downloadQueueJobs.count))", jobs: downloadQueueJobs)
            }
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
                    Text("Installer: \(installer.title) \(installer.version) (via Apple's createinstallmedia)")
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
