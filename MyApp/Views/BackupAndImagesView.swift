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

    // Backup capture state
    @State private var selectedSourceVolumeID: String?
    @State private var backupFileName: String = "Intel_macOS_Backup.dmg"
    @State private var isDropTargeted: Bool = false

    // Image management state
    @State private var inspectingImage: OSImageItem?
    @State private var renamingImage: OSImageItem?
    @State private var renameDraft: String = ""
    @State private var deletingImage: OSImageItem?

    // OOBE reset confirmation state
    @State private var oobeResetVolume: MountedVolumeInfo?

    // Bootable USB creator sheet state
    @State private var usbFlashInstaller: OfficialInstallerItem?

    private var selectedSourceVolume: MountedVolumeInfo? {
        controller.mountedIntelSourceVolumes.first { $0.id == selectedSourceVolumeID }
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
                    Task { await controller.generateMissingManifests() }
                } label: {
                    Label("Generate Missing Manifests", systemImage: "doc.badge.plus")
                }
                .disabled(controller.hasRunningJob || controller.images.isEmpty)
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
                                .disabled(controller.verifyingImageID != nil)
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
                                .disabled(controller.hasRunningJob)

                                Button {
                                    Task { await controller.recompressImage(img, to: .udzo) }
                                } label: {
                                    Label("Re-compress to UDZO (Legacy zlib)", systemImage: "archivebox")
                                }
                                .disabled(controller.hasRunningJob)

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

    // MARK: - Tab 2: Error-Proof Intel Backup & Capture

    private var backupCaptureSection: some View {
        let spaceReport = controller.backupSpaceReport(for: selectedSourceVolume)

        return VStack(alignment: .leading, spacing: 14) {
            GroupBox("Error-Proof Intel macOS ASR Backup Pipeline") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Automatically executes the 6-stage APFS Signed System Volume (SSV) capture pipeline:")
                        .font(.subheadline.weight(.medium))
                    Text("1. Verifies Intel (x86_64) architecture & checks Sequoia 15.2 bug  •  2. Purges local Time Machine snapshots  •  3. Creates GPT-wrapped APFS staging bundle (-nospotlight)  •  4. Replicates via asr (--toSnapshot UUID) + verifies Preboot/Cryptexes  •  5. Converts to compressed read-only ULFO/UDZO DMG  •  6. Runs asr imagescan --nostream & writes .json manifest.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }

            spaceGuardBanner(report: spaceReport, label: "Pre-Flight Capture Space Guard")

            GroupBox("1. Select Source Intel macOS Volume & OOBE Check") {
                VStack(alignment: .leading, spacing: 8) {
                    if controller.mountedIntelSourceVolumes.isEmpty {
                        Text("No mounted macOS system volumes detected. Connect an Intel Mac in Target Disk Mode or external bootable Intel SSD and click Refresh.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(6)
                    } else {
                        ForEach(controller.mountedIntelSourceVolumes) { vol in
                            HStack(spacing: 10) {
                                Button {
                                    if vol.isIntelSystemVolume {
                                        selectedSourceVolumeID = vol.id
                                        if let ver = vol.detectedOSVersion {
                                            let major = ver.split(separator: ".").first.map(String.init) ?? "macOS"
                                            backupFileName = "Intel_macOS_\(major)_\(ver).dmg"
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: vol.isIntelSystemVolume
                                              ? (selectedSourceVolumeID == vol.id ? "checkmark.circle.fill" : "circle")
                                              : "xmark.octagon.fill")
                                            .foregroundStyle(vol.isIntelSystemVolume ? .blue : .red)
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text("\(vol.volumeName) (\(vol.mountPoint))")
                                                    .font(.subheadline.bold())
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
                                        Text(vol.isIntelSystemVolume ? "Intel x86_64 OK" : "Blocked: Non-Intel")
                                            .font(.caption2.bold())
                                            .foregroundStyle(vol.isIntelSystemVolume ? .green : .red)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!vol.isIntelSystemVolume)

                                if vol.isIntelSystemVolume && !vol.isOOBEReady && vol.mountPoint != "/" {
                                    Button("Reset OOBE") {
                                        oobeResetVolume = vol
                                    }
                                    .controlSize(.small)
                                    .disabled(controller.hasRunningJob)
                                    .help("Removes .AppleSetupDone so this volume boots directly to the macOS 'Hello' screen.")
                                }
                            }
                            .padding(8)
                            .background(selectedSourceVolumeID == vol.id ? Color.accentColor.opacity(0.12) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .padding(4)
            }

            GroupBox("2. Output DMG Configuration") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Filename:")
                            .frame(width: 90, alignment: .trailing)
                        TextField("e.g. Sequoia_15.3.dmg", text: $backupFileName)
                            .textFieldStyle(.roundedBorder)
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
                        Text("\(controller.activeDrivePath)/imgs/\(backupFileName)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                .padding(6)
            }

            HStack {
                Text("Tip: For a spotless master image, reset OOBE above or run 'macdeploy sysprep --shutdown' on the source Intel Mac before capturing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    guard let src = selectedSourceVolume else { return }
                    Task {
                        await controller.runBackupCapture(
                            sourceVolume: src,
                            outputFileName: backupFileName,
                            format: controller.defaultFormat
                        )
                    }
                } label: {
                    Label(
                        controller.dryRunMode ? "Simulate Backup (Dry-Run)" : "Start ASR Backup Capture",
                        systemImage: "externaldrive.badge.plus"
                    )
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    selectedSourceVolume == nil
                    || backupFileName.trimmingCharacters(in: .whitespaces).isEmpty
                    || controller.hasRunningJob
                    || (!controller.dryRunMode && !spaceReport.hasEnoughSpace)
                )
            }
        }
    }

    // MARK: - Tab 3: Native Official Apple macOS Full Downloader -> DMG & Bootable USB

    private var downloaderSection: some View {
        let spaceReport = controller.downloadSpaceReport()

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Official Apple macOS Full Installer Downloader → DMG / Bootable USB")
                        .font(.headline)
                    Text("100% native via Apple's built-in softwareupdate catalog (zero external tools). Downloads full macOS versions, packages ASR-scanned .dmg images, or creates bootable USB installers.")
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

            spaceGuardBanner(report: spaceReport, label: "Pre-Flight Download & Packaging Space Guard")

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
                        HStack(spacing: 12) {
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
                                .disabled(controller.hasRunningJob)
                                .help("Create a bootable macOS USB installer via Apple's createinstallmedia.")
                            }

                            Button {
                                Task { await controller.downloadAndBuildOfficialDMG(installer: item, format: controller.defaultFormat) }
                            } label: {
                                Label(
                                    item.isInstalledLocally ? "Package → DMG" : "Download → DMG",
                                    systemImage: item.isInstalledLocally ? "shippingbox.fill" : "arrow.down.circle.fill"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(controller.hasRunningJob || (!controller.dryRunMode && !spaceReport.hasEnoughSpace))
                        }
                        .padding(10)
                        .background(.quaternary.opacity(0.35))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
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
                .disabled(selectedDisk == nil || controller.hasRunningJob)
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
