//
//  BackupAndImagesView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI
import UniformTypeIdentifiers

struct BackupAndImagesView: View {
    @Bindable var controller: AppController

    // Backup capture state
    @State private var selectedSourceVolumeID: String?
    @State private var backupFileName: String = "Intel_macOS_Backup.dmg"
    @State private var selectedFormat: DMGCompressionFormat = .ulfo
    @State private var isDropTargeted: Bool = false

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
                Toggle("Dry-Run", isOn: $controller.dryRunMode)
                    .toggleStyle(.switch)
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
    }

    // MARK: - Tab 1: Image Library & Verification

    private var imageLibrarySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Images in \(controller.activeDrivePath)/imgs")
                        .font(.headline)
                    Text("Drag & drop any .dmg here to import. Legacy images work automatically or can be indexed with sidecar .json manifests.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await controller.generateMissingManifests() }
                } label: {
                    Label("Generate Missing Manifests", systemImage: "doc.badge.plus")
                }
                .disabled(controller.activeJob.isRunning || controller.images.isEmpty)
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
                                        Text("MANIFEST")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.green.opacity(0.15))
                                            .foregroundStyle(.green)
                                            .clipShape(Capsule())
                                    }
                                    if img.isUnusedByCatalog {
                                        Text("UNUSED")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.orange.opacity(0.15))
                                            .foregroundStyle(.orange)
                                            .clipShape(Capsule())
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
                                Button("Verify SHA-256") {
                                    Task { await controller.verifyImageSHA256(img) }
                                }
                                .controlSize(.small)
                                .disabled(controller.verifyingImageID != nil)
                            }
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
        VStack(alignment: .leading, spacing: 14) {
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

            GroupBox("1. Select Source Intel macOS Volume") {
                VStack(alignment: .leading, spacing: 8) {
                    if controller.mountedIntelSourceVolumes.isEmpty {
                        Text("No mounted macOS system volumes detected. Connect an Intel Mac in Target Disk Mode or external bootable Intel SSD and click Refresh.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(6)
                    } else {
                        ForEach(controller.mountedIntelSourceVolumes) { vol in
                            Button {
                                if vol.isIntelSystemVolume {
                                    selectedSourceVolumeID = vol.id
                                    if let ver = vol.detectedOSVersion {
                                        let major = ver.split(separator: ".").first.map(String.init) ?? "macOS"
                                        backupFileName = "Intel_macOS_\(major)_\(ver).dmg"
                                    }
                                }
                            } label: {
                                HStack {
                                    Image(systemName: vol.isIntelSystemVolume
                                          ? (selectedSourceVolumeID == vol.id ? "checkmark.circle.fill" : "circle")
                                          : "xmark.octagon.fill")
                                        .foregroundStyle(vol.isIntelSystemVolume ? .blue : .red)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(vol.volumeName) (\(vol.mountPoint))")
                                            .font(.subheadline.bold())
                                        Text("macOS \(vol.detectedOSVersion ?? "Unknown") (\(vol.detectedOSBuild ?? "")) • \(vol.fileSystem) • \(vol.formattedSize)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(vol.isIntelSystemVolume ? "Intel x86_64 OK" : "Blocked: Non-Intel")
                                        .font(.caption2.bold())
                                        .foregroundStyle(vol.isIntelSystemVolume ? .green : .red)
                                }
                                .padding(8)
                                .background(selectedSourceVolumeID == vol.id ? Color.accentColor.opacity(0.12) : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .disabled(!vol.isIntelSystemVolume)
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
                        Picker("Compression", selection: $selectedFormat) {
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
                Text("Tip: Run 'macdeploy sysprep --shutdown' on the source Intel Mac before capturing for a clean 'Hello' screen image.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    guard let src = selectedSourceVolume else { return }
                    Task {
                        await controller.runBackupCapture(
                            sourceVolume: src,
                            outputFileName: backupFileName,
                            format: selectedFormat
                        )
                    }
                } label: {
                    Label(
                        controller.dryRunMode ? "Simulate Backup (Dry-Run)" : "Start ASR Backup Capture",
                        systemImage: "externaldrive.badge.plus"
                    )
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedSourceVolume == nil || backupFileName.trimmingCharacters(in: .whitespaces).isEmpty || controller.activeJob.isRunning)
            }
        }
    }

    // MARK: - Tab 3: Native Official Apple macOS Full Downloader -> DMG

    private var downloaderSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Official Apple macOS Full Installer Downloader → DMG")
                        .font(.headline)
                    Text("100% native via Apple's built-in softwareupdate catalog (zero external tools). Downloads full macOS versions and packages them into ASR-scanned .dmg images in \(controller.activeDrivePath)/imgs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Format", selection: $selectedFormat) {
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
                                        Text("IN /APPLICATIONS")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.green.opacity(0.15))
                                            .foregroundStyle(.green)
                                            .clipShape(Capsule())
                                    }
                                }
                                let modelCount = controller.intelModels.filter { $0.latestOSMajor == item.osMajor }.count
                                Text("Size: \(item.formattedSize) • Latest official OS for \(modelCount) Intel Mac model(s)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button {
                                Task { await controller.downloadAndBuildOfficialDMG(installer: item, format: selectedFormat) }
                            } label: {
                                Label(
                                    item.isInstalledLocally ? "Package → DMG" : "Download → DMG",
                                    systemImage: item.isInstalledLocally ? "shippingbox.fill" : "arrow.down.circle.fill"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(controller.activeJob.isRunning)
                        }
                        .padding(10)
                        .background(.quaternary.opacity(0.35))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }
}
