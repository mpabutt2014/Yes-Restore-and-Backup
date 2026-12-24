//
//  BackupAndImagesView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum BackupSheet: Identifiable {
    case inspectManifest(OSImageItem)
    case renameImage(OSImageItem)
    case bootableUSB(OfficialInstallerItem)
    case installOS(OfficialInstallerItem)
    case exportMasterFeed

    var id: String {
        switch self {
        case .inspectManifest(let img): return "inspect-\(img.id)"
        case .renameImage(let img): return "rename-\(img.id)"
        case .bootableUSB(let inst): return "usb-\(inst.id)"
        case .installOS(let inst): return "install-\(inst.id)"
        case .exportMasterFeed: return "export-feed"
        }
    }
}

private enum BackupAlert: Identifiable {
    case deleteImage(OSImageItem)
    case resetOOBE(MountedVolumeInfo)
    case overwriteBackups(targets: [MountedVolumeInfo], customName: String?, conflicts: [String])

    var id: String {
        switch self {
        case .deleteImage(let img): return "delete-\(img.id)"
        case .resetOOBE(let vol): return "oobe-\(vol.id)"
        case .overwriteBackups(_, _, let conflicts): return "overwrite-\(conflicts.joined(separator: ","))"
        }
    }

    var title: String {
        switch self {
        case .deleteImage: return "Delete Disk Image Permanently?"
        case .resetOOBE: return "Reset Volume to Clean 'Hello' Screen (OOBE)?"
        case .overwriteBackups: return "Overwrite Existing Disk Image(s)?"
        }
    }
}

struct BackupAndImagesView: View {
    @Bindable var controller: AppController

    // Transient UI-only state (persistent draft state lives in controller.backupDraft)
    @State private var isDropTargeted: Bool = false
    @State private var isInstallerDropTargeted: Bool = false
    @State private var showMasterWorkflowGuide: Bool = false
    @State private var showBackupPipelineSteps: Bool = false
    @State private var showDirectMasterURL: Bool = false
    @State private var consoleExpandTick: Int = 0

    private var backupFileNameBinding: Binding<String> {
        Binding(
            get: { controller.backupDraft.backupFileName },
            set: { controller.backupDraft.backupFileName = $0 }
        )
    }

    private var cleanOOBEInImageBinding: Binding<Bool> {
        Binding(
            get: { controller.backupDraft.cleanOOBEInImage },
            set: { controller.backupDraft.cleanOOBEInImage = $0 }
        )
    }

    private var directMasterURLBinding: Binding<String> {
        Binding(
            get: { controller.backupDraft.directMasterURL },
            set: { controller.backupDraft.directMasterURL = $0 }
        )
    }

    private var directMasterFileNameBinding: Binding<String> {
        Binding(
            get: { controller.backupDraft.directMasterFileName },
            set: { controller.backupDraft.directMasterFileName = $0 }
        )
    }

    private var directMasterSHA256Binding: Binding<String> {
        Binding(
            get: { controller.backupDraft.directMasterSHA256 },
            set: { controller.backupDraft.directMasterSHA256 = $0 }
        )
    }

    private var librarySearchTextBinding: Binding<String> {
        Binding(
            get: { controller.backupDraft.librarySearchText },
            set: { controller.backupDraft.librarySearchText = $0 }
        )
    }

    // Consolidated modal & alert state
    @State private var activeSheet: BackupSheet?
    @State private var activeAlert: BackupAlert?

    private var eligibleIdleIntelVolumes: [MountedVolumeInfo] {
        controller.mountedIntelSourceVolumes.filter {
            $0.isIntelSystemVolume && !controller.runningBackupVolumeIDs.contains($0.id)
        }
    }

    private var selectedSourceVolumes: [MountedVolumeInfo] {
        controller.mountedIntelSourceVolumes.filter {
            controller.backupDraft.selectedSourceVolumeIDs.contains($0.id)
            && $0.isIntelSystemVolume
            && !controller.runningBackupVolumeIDs.contains($0.id)
        }
    }

    private var selectedMasterFeedItems: [MasterImageFeedItem] {
        controller.masterFeedItems.filter {
            controller.backupDraft.selectedMasterFeedIDs.contains($0.id)
            && !controller.runningMasterDownloadIDs.contains($0.id)
        }
    }

    private var backupQueueJobs: [ParallelJobState] {
        controller.jobs.filter { $0.category == .backup }.reversed()
    }

    private var downloadQueueJobs: [ParallelJobState] {
        controller.jobs.filter { $0.category == .download }.reversed()
    }

    private var installerQueueJobs: [ParallelJobState] {
        controller.jobs.filter { job in
            if job.category == .download { return true }
            if job.category == .tdmRestore {
                return job.title.hasPrefix("Bootable ")
                    || job.title.hasPrefix("Install macOS ")
                    || job.title.hasPrefix("Prepare External Drive")
            }
            return false
        }.reversed()
    }

    private var isCustomBackupFilenameValid: Bool {
        let trimmed = controller.backupDraft.backupFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !trimmed.contains("/") && !trimmed.contains(":") && !trimmed.contains("..") && !trimmed.hasPrefix(".")
    }

    private var directMasterDerivedID: String {
        let cleanedName = controller.backupDraft.directMasterFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = controller.backupDraft.directMasterURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDerived: String
        if !cleanedName.isEmpty {
            rawDerived = cleanedName
        } else {
            let noQuery = trimmedURL.components(separatedBy: "?").first ?? trimmedURL
            let last = (noQuery as NSString).lastPathComponent
            rawDerived = last.isEmpty ? "Master_Restore.dmg" : last
        }
        let safeBase = AppController.sanitizeFileName(rawDerived, fallback: "Master_Restore")
        let derivedName = safeBase.lowercased().hasSuffix(".dmg") ? safeBase : "\(safeBase).dmg"
        return "direct-\(derivedName)"
    }

    private var filteredImages: [OSImageItem] {
        let q = controller.backupDraft.librarySearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return controller.images }
        return controller.images.filter {
            $0.fileName.localizedCaseInsensitiveContains(q)
                || $0.displayOS.localizedCaseInsensitiveContains(q)
                || ($0.manifest?.compressionFormat.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var activeTabDisplayedJobs: [ParallelJobState] {
        let relevant: [ParallelJobState] = {
            switch controller.selectedBackupTab {
            case .library:
                return controller.jobs.filter { $0.category == .backup || $0.category == .download }.reversed()
            case .capture:
                return backupQueueJobs
            case .masterDownloader:
                return downloadQueueJobs
            case .installerBuilder:
                return installerQueueJobs
            }
        }()
        let running = relevant.filter(\.isRunning)
        return running.isEmpty ? Array(relevant.prefix(2)) : running
    }

    private func autoSelectSingleIntelVolumeIfNeeded() {
        guard controller.backupDraft.selectedSourceVolumeIDs.isEmpty, eligibleIdleIntelVolumes.count == 1,
              let only = eligibleIdleIntelVolumes.first else { return }
        controller.backupDraft.selectedSourceVolumeIDs = [only.id]
        if let ver = only.detectedOSVersion {
            let major = ver.split(separator: ".").first.map(String.init) ?? "macOS"
            controller.backupDraft.backupFileName = "Intel_macOS_\(major)_\(ver).dmg"
        }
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

            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        backupActiveTabHero(scrollProxy: scrollProxy)
                            .id("backupLiveHeroAnchor")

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

                        LiveConsoleView(
                            controller: controller,
                            collapsibleWhenIdle: true,
                            showProgressHero: activeTabDisplayedJobs.isEmpty,
                            externalExpandTrigger: consoleExpandTick
                        )
                        .id("backupLiveConsoleAnchor")
                    }
                    .padding(20)
                }
                .onChange(of: controller.jobs.count) { _, _ in
                    withAnimation(.easeInOut(duration: 0.25)) {
                        scrollProxy.scrollTo("backupLiveHeroAnchor", anchor: .top)
                    }
                }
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
            } else if controller.selectedBackupTab == .masterDownloader {
                if controller.masterFeedItems.isEmpty {
                    showDirectMasterURL = true
                }
                if !controller.masterFeedURL.isEmpty && controller.masterFeedItems.isEmpty {
                    await controller.refreshMasterFeed()
                }
            } else if controller.selectedBackupTab == .capture {
                if controller.backupDraft.backupFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    controller.backupDraft.backupFileName = "Intel_macOS_Backup.dmg"
                }
                autoSelectSingleIntelVolumeIfNeeded()
            }
        }
        .onAppear {
            if controller.backupDraft.backupFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                controller.backupDraft.backupFileName = "Intel_macOS_Backup.dmg"
            }
        }
        .onChange(of: controller.mountedIntelSourceVolumes.map(\.id)) { _, validIDs in
            controller.backupDraft.selectedSourceVolumeIDs.formIntersection(Set(validIDs))
            if controller.selectedBackupTab == .capture {
                autoSelectSingleIntelVolumeIfNeeded()
            }
        }
        .onChange(of: controller.masterFeedItems.map(\.id)) { _, validIDs in
            controller.backupDraft.selectedMasterFeedIDs.formIntersection(Set(validIDs))
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .inspectManifest(let img):
                ImageManifestSheet(image: img)
            case .renameImage(let img):
                RenameImageSheet(image: img, initialName: img.fileName) { newName in
                    Task { await controller.renameImage(img, to: newName) }
                }
            case .bootableUSB(let installer):
                BootableUSBSheet(controller: controller, installer: installer)
            case .installOS(let installer):
                InstallOSToDiskSheet(controller: controller, installer: installer)
            case .exportMasterFeed:
                ExportMasterFeedSheet(imageCount: controller.images.count) { baseURL in
                    controller.exportMasterFeedJSON(baseURL: baseURL)
                }
            }
        }
        .alert(
            activeAlert?.title ?? "",
            isPresented: Binding(
                get: { activeAlert != nil },
                set: { if !$0 { activeAlert = nil } }
            ),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .deleteImage(let img):
                Button("Cancel", role: .cancel) { activeAlert = nil }
                Button("Delete Image", role: .destructive) {
                    activeAlert = nil
                    Task { await controller.deleteImage(img) }
                }
            case .resetOOBE(let vol):
                Button("Cancel", role: .cancel) { activeAlert = nil }
                Button(controller.dryRunMode ? "Simulate OOBE Reset" : "Reset OOBE Now", role: .destructive) {
                    activeAlert = nil
                    Task { await controller.resetVolumeOOBE(volume: vol) }
                }
            case .overwriteBackups(let targets, let customName, _):
                Button("Cancel", role: .cancel) { activeAlert = nil }
                Button("Overwrite & Capture", role: .destructive) {
                    let fmt = controller.defaultFormat
                    let cleanOOBE = controller.backupDraft.cleanOOBEInImage
                    activeAlert = nil
                    controller.backupDraft.selectedSourceVolumeIDs.removeAll()
                    Task {
                        await controller.runParallelBackupCaptures(
                            volumes: targets,
                            format: fmt,
                            singleCustomFileName: customName,
                            cleanOOBEInImage: cleanOOBE
                        )
                    }
                }
            }
        } message: { alert in
            switch alert {
            case .deleteImage(let img):
                Text("This will permanently remove '\(img.fileName)' (and its .json manifest) from \(controller.activeDrivePath)/imgs, reclaiming \(img.formattedSize).")
            case .resetOOBE(let vol):
                Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")Removes .AppleSetupDone from '\(vol.volumeName)' (\(vol.mountPoint)) so restored Intel Macs boot straight to the clean macOS 'Hello' Setup Assistant.")
            case .overwriteBackups(_, _, let conflicts):
                Text("The following image(s) already exist in \(controller.activeDrivePath)/imgs and will be replaced:\n\n\(conflicts.joined(separator: "\n"))")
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
                    Label(
                        controller.runningMaintenanceKeys.contains("verify-all") ? "Generating…" : "Generate Missing Manifests",
                        systemImage: "doc.badge.plus"
                    )
                }
                .disabled(controller.images.isEmpty || controller.runningMaintenanceKeys.contains("verify-all"))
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
                        Label(
                            controller.isCleaningStaging ? "Cleaning…" : "Clean Stale Temp (\(breakdown.formattedStaleStaging))",
                            systemImage: "trash.slash"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(controller.hasRunningJob || controller.isCleaningStaging)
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
                let isVerifyFailure = verifyMsg.localizedCaseInsensitiveContains("mismatch")
                    || verifyMsg.localizedCaseInsensitiveContains("failed")
                    || verifyMsg.localizedCaseInsensitiveContains("error")
                HStack {
                    Image(systemName: isVerifyFailure ? "xmark.octagon.fill" : "checkmark.seal.fill")
                        .foregroundStyle(isVerifyFailure ? .red : .green)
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

            if controller.images.count > 5 {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Filter \(controller.images.count) .dmg images by filename, macOS version, or format…", text: librarySearchTextBinding)
                        .textFieldStyle(.plain)
                    if !controller.backupDraft.librarySearchText.isEmpty {
                        Button {
                            controller.backupDraft.librarySearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear image library search")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
            }

            VStack(spacing: 8) {
                if controller.images.isEmpty {
                    ContentUnavailableView(
                        "No .dmg Images Found",
                        systemImage: "opticaldiscdrive",
                        description: Text("Drop a .dmg here, capture an Intel Mac in Backup & Capture, or download an official macOS installer.")
                    )
                    .frame(minHeight: 160)
                } else if filteredImages.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching .dmg Images", systemImage: "magnifyingglass")
                    } description: {
                        Text("No images match '\(controller.backupDraft.librarySearchText)'.")
                    } actions: {
                        Button("Clear Search") { controller.backupDraft.librarySearchText = "" }
                    }
                    .frame(minHeight: 120)
                } else {
                    ForEach(filteredImages) { img in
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
                                    if controller.activeRestoreImageFileNames.contains(img.fileName) {
                                        badge("IN USE", color: .blue)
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

                            let isUsedByActiveRestore = controller.activeRestoreImageFileNames.contains(img.fileName)
                            let isImageBusy = controller.runningMaintenanceKeys.contains(img.id) || controller.verifyingImageID == img.id || isUsedByActiveRestore

                            Button("Inspect") {
                                activeSheet = .inspectManifest(img)
                            }
                            .controlSize(.small)

                            Menu {
                                Button {
                                    controller.revealImageInFinder(img)
                                } label: {
                                    Label("Reveal in Finder", systemImage: "folder")
                                }

                                Divider()

                                Button {
                                    Task { await controller.recompressImage(img, to: .ulfo) }
                                } label: {
                                    Label("Re-compress to ULFO (Fast LZFSE)", systemImage: "arrow.triangle.2.circlepath")
                                }
                                .disabled(isImageBusy)

                                Button {
                                    Task { await controller.recompressImage(img, to: .udzo) }
                                } label: {
                                    Label("Re-compress to UDZO (Legacy zlib)", systemImage: "archivebox")
                                }
                                .disabled(isImageBusy)

                                Divider()

                                Button {
                                    activeSheet = .renameImage(img)
                                } label: {
                                    Label("Rename Image…", systemImage: "pencil")
                                }
                                .disabled(isImageBusy)

                                Button(role: .destructive) {
                                    activeAlert = .deleteImage(img)
                                } label: {
                                    Label("Delete Image…", systemImage: "trash")
                                }
                                .disabled(isImageBusy)
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton)
                            .frame(width: 24)
                            .help(isUsedByActiveRestore ? "In use by active TDM restore — Rename, Re-compress, and Delete are locked until restore finishes." : "Image actions")
                            .accessibilityLabel("Actions for \(img.fileName)")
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
                handleFileURLDrop(providers: providers) { urls in
                    await controller.importDroppedDMGs(urls)
                }
            }
        }
    }

    // MARK: - Tab 2: Multi-Volume Parallel Intel Backup & Capture

    private var backupCaptureSection: some View {
        let spaceReport = controller.backupSpaceReport(for: selectedSourceVolumes)

        return VStack(alignment: .leading, spacing: 14) {
            if !spaceReport.isMounted || !spaceReport.hasEnoughSpace {
                spaceGuardBanner(report: spaceReport, label: "Pre-Flight Capture Space Guard (\(max(1, selectedSourceVolumes.count)) Volume(s))")
            }

            DisclosureGroup(isExpanded: $showBackupPipelineSteps) {
                Text("1. Verifies Intel (x86_64) & Sequoia 15.2 check  •  2. Purges local snapshots  •  3. Creates isolated GPT APFS staging bundle (-nospotlight)  •  4. Replicates via asr (--toSnapshot UUID) + optional non-destructive OOBE strip  •  5. Converts to ULFO/UDZO DMG with live % progress  •  6. Runs asr imagescan --nostream, writes .json manifest & logs to Audit History.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(.purple)
                    Text("Multi-Mac Parallel ASR Backup Pipeline (1 Admin prompt, isolated staging)")
                        .font(.subheadline.weight(.medium))
                }
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("1. Select Source Intel macOS Volume(s) & OOBE Check")
                            .font(.headline)
                        Spacer()
                        if eligibleIdleIntelVolumes.count > 1 {
                            Button("Select All Intel (\(eligibleIdleIntelVolumes.count))") {
                                controller.backupDraft.selectedSourceVolumeIDs = Set(eligibleIdleIntelVolumes.map(\.id))
                            }
                            .controlSize(.small)
                        }
                        if !controller.backupDraft.selectedSourceVolumeIDs.isEmpty {
                            Button("Clear") {
                                controller.backupDraft.selectedSourceVolumeIDs.removeAll()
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
                            let isSelected = controller.backupDraft.selectedSourceVolumeIDs.contains(vol.id)
                            let canSelect = vol.isIntelSystemVolume && !isBusy

                            HStack(spacing: 10) {
                                Button {
                                    guard canSelect else { return }
                                    if isSelected {
                                        controller.backupDraft.selectedSourceVolumeIDs.remove(vol.id)
                                    } else {
                                        controller.backupDraft.selectedSourceVolumeIDs.insert(vol.id)
                                        if controller.backupDraft.selectedSourceVolumeIDs.count == 1, let ver = vol.detectedOSVersion {
                                            let major = ver.split(separator: ".").first.map(String.init) ?? "macOS"
                                            controller.backupDraft.backupFileName = "Intel_macOS_\(major)_\(ver).dmg"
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
                                    let isOOBEBusy = controller.runningMaintenanceKeys.contains(vol.id)
                                    Button(isOOBEBusy ? "Resetting…" : "Reset OOBE") {
                                        activeAlert = .resetOOBE(vol)
                                    }
                                    .controlSize(.small)
                                    .disabled(isOOBEBusy)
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
                            TextField("e.g. Sequoia_15.3.dmg", text: backupFileNameBinding)
                                .textFieldStyle(.roundedBorder)
                        }
                        if !controller.backupDraft.backupFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isCustomBackupFilenameValid {
                            Text("Filename cannot contain '/', ':', '..', or start with a dot.")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(.leading, 98)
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
                        .accessibilityLabel("DMG compression format")
                    }
                    HStack {
                        Text("Destination:")
                            .frame(width: 90, alignment: .trailing)
                        Text(selectedSourceVolumes.count > 1
                             ? "\(controller.activeDrivePath)/imgs/ (\(selectedSourceVolumes.count) images)"
                             : "\(controller.activeDrivePath)/imgs/\(controller.backupDraft.backupFileName)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }

                    Divider()

                    Toggle(isOn: cleanOOBEInImageBinding) {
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

            HStack(spacing: 10) {
                if spaceReport.isMounted && spaceReport.hasEnoughSpace {
                    StatusPill(
                        text: "\(spaceReport.formattedAvailable) free (need ~\(spaceReport.formattedRequired))",
                        color: .green,
                        icon: "checkmark.shield.fill"
                    )
                }
                Text("Overwrite protection active.")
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
                .controlSize(.large)
                .disabled(
                    selectedSourceVolumes.isEmpty
                    || (selectedSourceVolumes.count == 1 && !isCustomBackupFilenameValid)
                    || (!controller.dryRunMode && !spaceReport.hasEnoughSpace)
                )
            }
        }
    }

    private func triggerBackupWithOverwriteCheck() {
        let targets = selectedSourceVolumes
        guard !targets.isEmpty else { return }
        let customName = targets.count == 1 ? controller.backupDraft.backupFileName.trimmingCharacters(in: .whitespacesAndNewlines) : nil

        var plannedNames: [String] = []
        var usedLower: Set<String> = []
        for vol in targets {
            let raw = (targets.count == 1 && !(customName ?? "").isEmpty)
                ? (customName ?? "")
                : AppController.defaultBackupFileName(for: vol)
            let safeBase = AppController.sanitizeFileName(raw, fallback: "Intel_Backup_\(vol.deviceIdentifier)")
            var sanitized = safeBase.lowercased().hasSuffix(".dmg") ? safeBase : "\(safeBase).dmg"
            if targets.count > 1 || usedLower.contains(sanitized.lowercased()) {
                let stem = String(sanitized.dropLast(4))
                let devSuffix = AppController.sanitizeFileName(vol.deviceIdentifier, fallback: "vol")
                if !stem.lowercased().hasSuffix("_\(devSuffix.lowercased())") {
                    sanitized = "\(stem)_\(devSuffix).dmg"
                }
            }
            var idx = 2
            while usedLower.contains(sanitized.lowercased()) {
                sanitized = "\(String(sanitized.dropLast(4)))_\(idx).dmg"
                idx += 1
            }
            usedLower.insert(sanitized.lowercased())
            plannedNames.append(sanitized)
        }

        let existingLower = Set(controller.images.map { $0.fileName.lowercased() })
        let conflicts = plannedNames.filter { existingLower.contains($0.lowercased()) }

        if !conflicts.isEmpty && !controller.dryRunMode {
            activeAlert = .overwriteBackups(targets: targets, customName: customName, conflicts: conflicts)
            return
        }

        let fmt = controller.defaultFormat
        let cleanOOBE = controller.backupDraft.cleanOOBEInImage
        controller.backupDraft.selectedSourceVolumeIDs.removeAll()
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
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("Golden Master .dmg Downloader")
                            .font(.headline)
                        if spaceReport.isMounted && spaceReport.hasEnoughSpace {
                            StatusPill(text: "\(spaceReport.formattedAvailable) free", color: .green, icon: "checkmark.shield.fill")
                        }
                    }
                    Text("Resumable streaming into \(controller.activeDrivePath)/imgs with SHA-256 verification and automatic asr imagescan.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    controller.importLocalMasterDMGs()
                } label: {
                    Label("Import Local Master .dmg…", systemImage: "folder.badge.plus")
                }
                .help("Copy an already-captured Golden Master .dmg (and optional .json manifest) from local storage into \(controller.activeDrivePath)/imgs.")
            }

            if !spaceReport.isMounted || !spaceReport.hasEnoughSpace {
                spaceGuardBanner(
                    report: spaceReport,
                    label: "Pre-Flight Master Download Space Guard (\(max(1, selectedMasterFeedItems.count)) Image(s))"
                )
            }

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
                            activeSheet = .exportMasterFeed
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
                            Button("Clear") { controller.backupDraft.selectedMasterFeedIDs.removeAll() }
                                .controlSize(.small)
                            Button {
                                let batch = selectedMasterFeedItems
                                controller.backupDraft.selectedMasterFeedIDs.removeAll()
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
                        let singleDownloadHasSpace = controller.dryRunMode || controller.downloadSpaceReport(count: 1).hasEnoughSpace
                        VStack(spacing: 8) {
                            ForEach(controller.masterFeedItems) { item in
                                let isBusy = controller.runningMasterDownloadIDs.contains(item.id)
                                let isSelected = controller.backupDraft.selectedMasterFeedIDs.contains(item.id)
                                let isOnDrive = existingNamesLower.contains(item.fileName.lowercased())
                                let modelCount = controller.intelModels.filter { $0.latestOSMajor == item.osMajor }.count

                                HStack(spacing: 10) {
                                    Button {
                                        guard !isBusy else { return }
                                        if isSelected {
                                            controller.backupDraft.selectedMasterFeedIDs.remove(item.id)
                                        } else {
                                            controller.backupDraft.selectedMasterFeedIDs.insert(item.id)
                                        }
                                    } label: {
                                        Image(systemName: isBusy
                                              ? "arrow.triangle.2.circlepath.circle.fill"
                                              : (isSelected ? "checkmark.square.fill" : "square"))
                                            .foregroundStyle(isBusy ? .orange : .blue)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isBusy)
                                    .accessibilityLabel(isSelected ? "Deselect \(item.displayLabel)" : "Select \(item.displayLabel)")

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
                                    .disabled(isBusy || !singleDownloadHasSpace)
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

            // 2. Direct Master .dmg URL (collapsible once feed is loaded)
            GroupBox {
                DisclosureGroup(isExpanded: $showDirectMasterURL) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Master URL:")
                                .frame(width: 90, alignment: .trailing)
                            TextField("https://.../Sequoia_15_Intel_Hello.dmg  or  /Volumes/Share/Master.dmg", text: directMasterURLBinding)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack {
                            Text("Filename:")
                                .frame(width: 90, alignment: .trailing)
                            TextField("Optional custom filename (auto-detected from URL)", text: directMasterFileNameBinding)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack {
                            Text("SHA-256:")
                                .frame(width: 90, alignment: .trailing)
                            TextField("Optional SHA-256 hex checksum for strict verification", text: directMasterSHA256Binding)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack {
                            Spacer()
                            let isDirectBusy = controller.runningMasterDownloadIDs.contains(directMasterDerivedID)
                            Button {
                                let url = controller.backupDraft.directMasterURL
                                let name = controller.backupDraft.directMasterFileName
                                let sha = controller.backupDraft.directMasterSHA256
                                Task {
                                    await controller.downloadDirectMasterURL(
                                        urlString: url,
                                        fileName: name.isEmpty ? nil : name,
                                        expectedSHA256: sha.isEmpty ? nil : sha
                                    )
                                }
                            } label: {
                                Label(
                                    isDirectBusy
                                        ? "Downloading…"
                                        : (controller.dryRunMode ? "Simulate Direct Download" : "Download Master .dmg → Drive"),
                                    systemImage: "arrow.down.to.line.circle.fill"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(
                                isDirectBusy
                                || controller.backupDraft.directMasterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || (!controller.dryRunMode && !controller.downloadSpaceReport(count: 1).hasEnoughSpace)
                            )
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("2. Direct Master .dmg URL")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(4)
            }
        }
    }

    // MARK: - Tab 4: Local & Apple Installers & Bootable USB Builder

    private var installerBuilderSection: some View {
        let appsFree = controller.applicationsFreeBytes
        let lowAppsSpace = appsFree > 0 && appsFree < 20_000_000_000
        return VStack(alignment: .leading, spacing: 14) {
            // Collapsible 3-Step Golden Master Quick Guide
            GroupBox {
                DisclosureGroup(isExpanded: $showMasterWorkflowGuide) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Select a local macOS installer (.app, InstallAssistant.pkg, or .dmg) below — or download an official Apple installer app into /Applications.")
                            .font(.caption)
                        Text("2. Click 'Install → External Drive' to prepare an external USB/Thunderbolt hard drive or SSD (GUI Installer, Bootable External Drive / Single Partition, or Direct CLI startosinstall — works on Apple Silicon & Intel Host Macs), then boot to the 'Hello' screen (do NOT create a user account).")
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

            if lowAppsSpace {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text("Low /Applications free space: \(ByteCountFormatter.string(fromByteCount: appsFree, countStyle: .file)) available. Downloading an official Apple macOS installer requires at least 20 GB free on your startup disk.")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                }
                .padding(10)
                .background(Color.red.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 8))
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
                                    activeSheet = .installOS(item)
                                } label: {
                                    Label("Install → External Drive", systemImage: "externaldrive.fill.badge.plus")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .help("Install macOS onto an external USB/Thunderbolt hard drive, SSD, or single external partition (supports Prepare Drive + Apple Installer GUI, Bootable External Drive, and Direct CLI startosinstall on Apple Silicon & Intel).")

                                Button {
                                    activeSheet = .bootableUSB(item)
                                } label: {
                                    Label("Flash → USB / Drive", systemImage: "externaldrive.badge.bolt")
                                }
                                .controlSize(.small)
                                .help("Create a bootable macOS installer on a whole USB / external drive OR a single external partition (supports .app, .pkg, and .dmg).")

                                if item.isUserAddedLocal {
                                    Button(role: .destructive) {
                                        Task { await controller.removeLocalInstaller(item) }
                                    } label: {
                                        Image(systemName: "xmark.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Remove from list (does not delete file on disk).")
                                    .accessibilityLabel("Remove \(item.title) from list")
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
                                .disabled(isBusy || (!controller.dryRunMode && lowAppsSpace))
                                .help(lowAppsSpace ? "Requires at least 20 GB free on /Applications to download an official Apple macOS installer." : "Downloads official Apple 'Install macOS *.app' cleanly into /Applications via softwareupdate.")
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
                handleFileURLDrop(providers: providers) { urls in
                    await controller.addLocalInstallerURLs(urls)
                }
            }


        }
    }

    private func handleFileURLDrop(
        providers: [NSItemProvider],
        onURLs: @escaping @MainActor ([URL]) async -> Void
    ) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }

        Task {
            var collected: [URL] = []
            for provider in matching {
                let url: URL? = await withCheckedContinuation { continuation in
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        if let u = item as? URL {
                            continuation.resume(returning: u)
                        } else if let data = item as? Data,
                                  let u = URL(dataRepresentation: data, relativeTo: nil) {
                            continuation.resume(returning: u)
                        } else if let str = item as? String, let u = URL(string: str), u.isFileURL {
                            continuation.resume(returning: u)
                        } else {
                            continuation.resume(returning: nil)
                        }
                    }
                }
                if let url {
                    collected.append(url)
                }
            }
            if !collected.isEmpty {
                await onURLs(collected)
            }
        }
        return true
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

    @ViewBuilder
    private func backupActiveTabHero(scrollProxy: ScrollViewProxy) -> some View {
        let relevantJobs: [ParallelJobState] = {
            switch controller.selectedBackupTab {
            case .library:
                return controller.jobs.filter { $0.category == .backup || $0.category == .download }.reversed()
            case .capture:
                return backupQueueJobs
            case .masterDownloader:
                return downloadQueueJobs
            case .installerBuilder:
                return installerQueueJobs
            }
        }()

        let running = relevantJobs.filter(\.isRunning)
        let displayed = running.isEmpty ? Array(relevantJobs.prefix(2)) : running

        if !displayed.isEmpty {
            let runningTitle: String = {
                switch controller.selectedBackupTab {
                case .capture: return "Live Backup Capture Progress — Real-Time Status"
                case .masterDownloader: return "Live Master DMG Download Progress"
                case .installerBuilder: return "Live Installer & USB Builder Progress"
                case .library: return "Live Backup & Image Activity"
                }
            }()
            let completedTitle: String = {
                switch controller.selectedBackupTab {
                case .capture: return "Latest Backup Capture Result"
                case .masterDownloader: return "Latest Download Result"
                case .installerBuilder: return "Latest Installer / USB Result"
                case .library: return "Latest Backup & Image Result"
                }
            }()
            let accent: Color = (controller.selectedBackupTab == .capture) ? .purple : .blue
            LiveOperationProgressHeroSection(
                runningTitle: runningTitle,
                completedTitle: completedTitle,
                accentColor: accent,
                items: displayed.map { makeBackupHeroItem(for: $0, accent: accent) },
                onViewConsole: {
                    consoleExpandTick += 1
                    withAnimation(.easeInOut(duration: 0.25)) {
                        scrollProxy.scrollTo("backupLiveConsoleAnchor", anchor: .bottom)
                    }
                }
            )
        }
    }

    private func makeBackupHeroItem(for job: ParallelJobState, accent: Color) -> OperationHeroItem {
        let stepLine = job.isRunning
            ? (job.currentStep.isEmpty ? "Working..." : job.currentStep)
            : (job.lastResultMessage ?? "Completed")
        let stages = OperationStageMapper.backupAndImagesStages(forTitle: job.title, category: job.category)
        let stageIdx = OperationStageMapper.backupAndImagesStageIndex(
            title: job.title,
            category: job.category,
            step: job.currentStep,
            progress: job.progress,
            isRunning: job.isRunning,
            didFail: job.didFail
        )
        return OperationHeroItem(
            id: job.id.uuidString,
            title: job.title,
            subtitle: stepLine,
            progress: job.progress,
            isRunning: job.isRunning,
            isDryRun: job.isDryRun,
            didFail: job.didFail,
            startedAt: job.startedAt,
            completedAt: job.completedAt,
            accentColor: accent,
            stages: stages,
            activeStageIndex: stageIdx,
            throughputText: job.asActiveJobState().formattedThroughput,
            isCancelling: controller.cancellingJobIDs.contains(job.id),
            onCancel: job.isRunning ? { Task { await controller.cancelJob(id: job.id) } } : nil,
            onSelect: { controller.selectJob(job.id) }
        )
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

    private var normalizedName: String {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed.lowercased().hasSuffix(".dmg") ? trimmed : "\(trimmed).dmg"
    }

    private var validationError: String? {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("/") || trimmed.contains(":") || trimmed.contains("..") || trimmed.hasPrefix(".") {
            return "Filename cannot contain '/', ':', '..', or start with a dot."
        }
        return nil
    }

    private var canRename: Bool {
        validationError == nil
            && !normalizedName.isEmpty
            && normalizedName.caseInsensitiveCompare(image.fileName) != .orderedSame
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
            if let err = validationError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") {
                    onConfirm(normalizedName)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canRename)
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

private enum ExternalTargetScope: String, CaseIterable, Identifiable {
    case wholeDisk = "Whole External Drive (Erase All)"
    case singlePartition = "Single External Partition (Keep Others)"

    var id: String { rawValue }
}

private struct BootableUSBSheet: View {
    private enum PendingTarget {
        case wholeDisk(ConnectedDiskInfo, String)
        case singlePartition(MountedVolumeInfo)
    }

    @Bindable var controller: AppController
    let installer: OfficialInstallerItem
    @Environment(\.dismiss) private var dismiss

    @State private var targetScope: ExternalTargetScope = .wholeDisk
    @State private var selectedDiskID: String?
    @State private var selectedVolumeID: String?
    @State private var volumeName: String
    @State private var pendingConfirm: PendingTarget?

    init(controller: AppController, installer: OfficialInstallerItem) {
        self.controller = controller
        self.installer = installer
        self._volumeName = State(initialValue: "Install macOS \(installer.osName)")
    }

    private var availableDisks: [ConnectedDiskInfo] {
        controller.tdmCandidateDisks.filter { !controller.runningTargetDiskIDs.contains($0.id) }
    }

    private var availablePartitionVolumes: [MountedVolumeInfo] {
        let busyVolumeIDs = Set(
            controller.connectedDisks
                .filter { controller.runningTargetDiskIDs.contains($0.id) }
                .flatMap(\.volumes)
                .map(\.id)
        )
        return controller.externalPartitionVolumes.filter { !busyVolumeIDs.contains($0.id) }
    }

    private var selectedDisk: ConnectedDiskInfo? {
        availableDisks.first { $0.id == selectedDiskID }
    }

    private var selectedVolume: MountedVolumeInfo? {
        availablePartitionVolumes.first { $0.id == selectedVolumeID }
    }

    private var selectedTargetBytes: Int64? {
        targetScope == .wholeDisk ? selectedDisk?.sizeBytes : selectedVolume?.sizeBytes
    }

    private var usbCapacityWarning: (isBlocking: Bool, message: String)? {
        guard let bytes = selectedTargetBytes, bytes > 0 else { return nil }
        if bytes < 14_000_000_000 {
            return (true, "Selected target is \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) — too small for a bootable macOS installer (minimum 14 GB; 16 GB+ recommended).")
        }
        if bytes < 16_000_000_000 {
            return (false, "Selected target is \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) — tight fit for modern macOS installers (16 GB+ recommended).")
        }
        return nil
    }

    private var canProceed: Bool {
        let hasTarget = targetScope == .wholeDisk ? (selectedDisk != nil) : (selectedVolume != nil)
        guard hasTarget else { return false }
        if !controller.dryRunMode && usbCapacityWarning?.isBlocking == true { return false }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Create Bootable macOS USB / External Drive Installer")
                        .font(.title3.bold())
                    Text("Installer: \(installer.title) (\(installer.sourceKind.rawValue) — auto-supports .app, .pkg & .dmg via createinstallmedia)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            Picker("Target Scope", selection: $targetScope) {
                ForEach(ExternalTargetScope.allCases) { scope in
                    Text(scope.rawValue).tag(scope)
                }
            }
            .pickerStyle(.segmented)

            if targetScope == .wholeDisk {
                if availableDisks.isEmpty {
                    ContentUnavailableView(
                        "No Eligible Idle External Drives Found",
                        systemImage: "externaldrive.badge.xmark",
                        description: Text("Connect an external USB flash drive, SSD, or hard drive (16 GB+ recommended). Host internal disks, busy disks, and your active imaging drive are automatically excluded.")
                    )
                    .frame(minHeight: 150)
                } else {
                    Text("Select External Drive (whole disk will be ERASED to Mac OS Extended + GPT):")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    List(availableDisks, selection: $selectedDiskID) { disk in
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

                    HStack {
                        Text("Volume Name:")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        TextField("Install macOS \(installer.osName)", text: $volumeName)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            } else {
                if availablePartitionVolumes.isEmpty {
                    ContentUnavailableView(
                        "No Eligible Idle External Partitions Found",
                        systemImage: "externaldrive.badge.xmark",
                        description: Text("Mount an external hard drive partition (16 GB+ recommended). Host internal volumes, busy disks, and your active imaging volume (\(controller.activeDrivePath)) are automatically protected.")
                    )
                    .frame(minHeight: 150)
                } else {
                    Text("Select External Partition (ONLY this partition will be erased; other partitions stay untouched):")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    List(availablePartitionVolumes, selection: $selectedVolumeID) { vol in
                        HStack {
                            Image(systemName: "externaldrive.fill.badge.checkmark")
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(vol.volumeName)  (\(vol.mountPoint))")
                                    .font(.subheadline.bold())
                                Text("\(vol.formattedSize) • \(vol.formattedFree) free • \(vol.deviceIdentifier)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .tag(vol.id)
                    }
                    .frame(minHeight: 150)
                }
            }

            if let capWarn = usbCapacityWarning {
                HStack(spacing: 8) {
                    Image(systemName: capWarn.isBlocking ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(capWarn.isBlocking ? .red : .orange)
                    Text(capWarn.message)
                        .font(.caption)
                        .foregroundStyle(capWarn.isBlocking ? .red : .orange)
                    Spacer()
                }
                .padding(8)
                .background((capWarn.isBlocking ? Color.red : Color.orange).opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Button {
                    Task { await controller.refreshDisks() }
                } label: {
                    Label("Rescan Drives", systemImage: "arrow.clockwise")
                }
                Spacer()
                Button(
                    controller.dryRunMode
                        ? "Simulate Flash (Dry-Run)"
                        : (targetScope == .wholeDisk ? "Erase Drive & Create Bootable Installer" : "Erase Partition & Write Installer")
                ) {
                    if targetScope == .wholeDisk, let disk = selectedDisk {
                        pendingConfirm = .wholeDisk(disk, volumeName)
                    } else if targetScope == .singlePartition, let vol = selectedVolume {
                        pendingConfirm = .singlePartition(vol)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.dryRunMode ? .orange : .red)
                .disabled(!canProceed)
            }
        }
        .padding(18)
        .frame(minWidth: 560, minHeight: 390)
        .onAppear {
            if selectedDiskID == nil && availableDisks.count == 1 {
                selectedDiskID = availableDisks.first?.id
            }
            if selectedVolumeID == nil && availablePartitionVolumes.count == 1 {
                selectedVolumeID = availablePartitionVolumes.first?.id
            }
        }
        .onChange(of: targetScope) { _, scope in
            if scope == .wholeDisk && selectedDiskID == nil && availableDisks.count == 1 {
                selectedDiskID = availableDisks.first?.id
            } else if scope == .singlePartition && selectedVolumeID == nil && availablePartitionVolumes.count == 1 {
                selectedVolumeID = availablePartitionVolumes.first?.id
            }
        }
        .alert(
            "Confirm Erase & Create Bootable Installer",
            isPresented: Binding(
                get: { pendingConfirm != nil },
                set: { if !$0 { pendingConfirm = nil } }
            ),
            presenting: pendingConfirm
        ) { target in
            Button("Cancel", role: .cancel) { pendingConfirm = nil }
            Button(controller.dryRunMode ? "Simulate Flash" : "Erase & Write Installer", role: .destructive) {
                pendingConfirm = nil
                dismiss()
                switch target {
                case .wholeDisk(let disk, let chosenName):
                    Task {
                        await controller.flashInstallerToUSB(
                            installer: installer,
                            targetDisk: disk,
                            volumeName: chosenName
                        )
                    }
                case .singlePartition(let vol):
                    Task {
                        await controller.flashInstallerToExternalVolume(
                            installer: installer,
                            targetVolume: vol
                        )
                    }
                }
            }
        } message: { target in
            switch target {
            case .wholeDisk(let disk, _):
                Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")This will ERASE ALL DATA on \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize)) and write a bootable \(installer.title) installer.")
            case .singlePartition(let vol):
                Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")This will ERASE ONLY the partition '\(vol.volumeName)' (\(vol.mountPoint) • \(vol.formattedSize)) and write a bootable \(installer.title) installer. Other partitions on the same external hard drive will remain untouched.")
            }
        }
    }
}

private struct InstallOSToDiskSheet: View {
    private struct PendingOperation {
        let mode: ExternalInstallMode
        let disk: ConnectedDiskInfo?
        let volume: MountedVolumeInfo?
        let volumeName: String
        let ownerUser: String?
    }

    @Bindable var controller: AppController
    let installer: OfficialInstallerItem
    @Environment(\.dismiss) private var dismiss

    @State private var selectedMode: ExternalInstallMode
    @State private var targetScope: ExternalTargetScope = .wholeDisk
    @State private var selectedDiskID: String?
    @State private var selectedVolumeID: String?
    @State private var volumeName: String
    @State private var ownerUser: String = NSUserName()
    @State private var pendingOperation: PendingOperation?

    init(controller: AppController, installer: OfficialInstallerItem) {
        self.controller = controller
        self.installer = installer
        let isOlderThanHost = installer.osMajor > 0 && installer.osMajor < controller.hostOSMajor
        let initialMode: ExternalInstallMode = isOlderThanHost ? .bootableExternalDrive : .prepareAndLaunchGUI
        self._selectedMode = State(initialValue: initialMode)
        self._volumeName = State(initialValue: initialMode == .bootableExternalDrive ? "Install macOS \(installer.osName)" : "Macintosh HD")
    }

    private var isInstallerOlderThanHost: Bool {
        installer.osMajor > 0 && installer.osMajor < controller.hostOSMajor
    }

    private var isGUIModeBlockedByHostOS: Bool {
        selectedMode == .prepareAndLaunchGUI && isInstallerOlderThanHost && !controller.dryRunMode
    }

    private var availableDisks: [ConnectedDiskInfo] {
        controller.tdmCandidateDisks.filter { !controller.runningTargetDiskIDs.contains($0.id) }
    }

    private var availablePartitionVolumes: [MountedVolumeInfo] {
        let busyVolumeIDs = Set(
            controller.connectedDisks
                .filter { controller.runningTargetDiskIDs.contains($0.id) }
                .flatMap(\.volumes)
                .map(\.id)
        )
        return controller.externalPartitionVolumes.filter { !busyVolumeIDs.contains($0.id) }
    }

    private var selectedDisk: ConnectedDiskInfo? {
        availableDisks.first { $0.id == selectedDiskID }
    }

    private var selectedVolume: MountedVolumeInfo? {
        availablePartitionVolumes.first { $0.id == selectedVolumeID }
    }

    private var usesSinglePartition: Bool {
        selectedMode == .bootableExternalDrive && targetScope == .singlePartition
    }

    private var installCapacityWarning: (isBlocking: Bool, message: String)? {
        let bytes = usesSinglePartition ? selectedVolume?.sizeBytes : selectedDisk?.sizeBytes
        guard let bytes, bytes > 0 else { return nil }
        let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        if selectedMode == .bootableExternalDrive {
            if bytes < 14_000_000_000 {
                return (true, "Target is \(formatted) — too small for a bootable installer (minimum 14 GB; 16 GB+ recommended).")
            }
            if bytes < 16_000_000_000 {
                return (false, "Target is \(formatted) — tight fit for a bootable macOS installer (16 GB+ recommended).")
            }
        } else {
            if bytes < 24_000_000_000 {
                return (true, "Target is \(formatted) — too small for a full macOS installation (minimum 24 GB; 32 GB+ recommended).")
            }
            if bytes < 32_000_000_000 {
                return (false, "Target is \(formatted) — tight fit for a full macOS installation (32 GB+ recommended).")
            }
        }
        return nil
    }

    private var canProceed: Bool {
        guard !isGUIModeBlockedByHostOS else { return false }
        let hasTarget = usesSinglePartition ? (selectedVolume != nil) : (selectedDisk != nil)
        guard hasTarget else { return false }
        if !controller.dryRunMode && installCapacityWarning?.isBlocking == true { return false }
        return true
    }

    private var primaryButtonTitle: String {
        if controller.dryRunMode {
            return "Simulate External Drive Action (Dry-Run)"
        }
        switch selectedMode {
        case .prepareAndLaunchGUI:
            return "Erase Drive & Open macOS Installer"
        case .bootableExternalDrive:
            return usesSinglePartition
                ? "Erase Partition & Write Bootable Installer"
                : "Erase Drive & Create Bootable Installer"
        case .directStartOSInstall:
            return "Erase & Run Direct startosinstall"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Install macOS to External Hard Drive / SSD")
                        .font(.title3.bold())
                    Text("Source: \(installer.title) (\(installer.sourceKind.rawValue)) — supports external USB & Thunderbolt hard drives, SSDs, and partitions")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Install Mode Selector (3 working modes across Apple Silicon & Intel Host Macs)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("External Hard Drive Install Method:")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Picker("Install Mode", selection: $selectedMode) {
                            ForEach(ExternalInstallMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: selectedMode) { _, newMode in
                            if newMode == .bootableExternalDrive {
                                if volumeName == "Macintosh HD" || volumeName.isEmpty {
                                    volumeName = "Install macOS \(installer.osName)"
                                }
                            } else {
                                targetScope = .wholeDisk
                                if volumeName.hasPrefix("Install macOS") || volumeName.isEmpty {
                                    volumeName = "Macintosh HD"
                                }
                            }
                        }

                        Text(selectedMode.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // Informative Host Environment & Compatibility Guidance
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: isGUIModeBlockedByHostOS ? "exclamationmark.triangle.fill" : "info.circle.fill")
                                .foregroundStyle(isInstallerOlderThanHost ? .orange : .blue)
                            Text("Host: \(controller.isHostIntel ? "Intel (x86_64)" : "Apple Silicon (arm64)") • macOS \(controller.hostOSVersionString) • SIP \(controller.isSIPEnabled ? "Enabled" : "Disabled")")
                                .font(.caption.bold())
                            Spacer()
                        }

                        if isInstallerOlderThanHost {
                            Text("Apple prevents running an older macOS \(installer.osMajor) installer GUI from inside newer macOS \(controller.hostOSVersionString). Use 'Bootable External Drive' (works immediately for ANY macOS version) — or restore a Golden Master .dmg directly onto your external SSD in 3–5 minutes.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button {
                                dismiss()
                                controller.selectedSection = .tdmRestore
                            } label: {
                                Label("Or Restore Master .dmg to External Hard Drive (3–5 min) →", systemImage: "bolt.horizontal.circle.fill")
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        } else if selectedMode == .directStartOSInstall && controller.isSIPEnabled {
                            Text("SIP is currently Enabled — Apple's startosinstall typically hides --volume in normal macOS boot (the engine checks before erasing your drive). Use 'Prepare Drive + Open Installer' for SIP-safe installation onto an external hard drive.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background((isInstallerOlderThanHost ? Color.orange : Color.blue).opacity(0.09))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    // Whole Drive vs Single Partition toggle (for Bootable External Drive mode)
                    if selectedMode == .bootableExternalDrive {
                        Picker("Target Scope", selection: $targetScope) {
                            ForEach(ExternalTargetScope.allCases) { scope in
                                Text(scope.rawValue).tag(scope)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    // Target External Drive or External Partition Picker
                    if usesSinglePartition {
                        if availablePartitionVolumes.isEmpty {
                            ContentUnavailableView(
                                "No Eligible Idle External Partitions Found",
                                systemImage: "externaldrive.badge.xmark",
                                description: Text("Connect an external hard drive with a mounted partition (16 GB+ recommended). Host internal volumes, busy disks, and \(controller.activeDrivePath) are automatically protected.")
                            )
                            .frame(minHeight: 130)
                        } else {
                            Text("Select External Partition (ONLY this partition will be erased; other partitions stay safe):")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            List(availablePartitionVolumes, selection: $selectedVolumeID) { vol in
                                HStack {
                                    Image(systemName: "externaldrive.fill.badge.checkmark")
                                        .foregroundStyle(.teal)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(vol.volumeName)  (\(vol.mountPoint))")
                                            .font(.subheadline.bold())
                                        Text("\(vol.formattedSize) • \(vol.formattedFree) free • \(vol.deviceIdentifier)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .tag(vol.id)
                            }
                            .frame(minHeight: 130)
                        }
                    } else {
                        if availableDisks.isEmpty {
                            ContentUnavailableView(
                                "No Eligible Idle External Hard Drives / SSDs Found",
                                systemImage: "externaldrive.badge.xmark",
                                description: Text("Connect an external USB or Thunderbolt hard drive / SSD, or an Intel Mac in Target Disk Mode (T). Host internal disks, busy disks, and your active imaging drive are automatically protected.")
                            )
                            .frame(minHeight: 130)
                        } else {
                            Text(
                                selectedMode == .bootableExternalDrive
                                    ? "Select External Hard Drive / SSD (will be ERASED to Mac OS Extended + GPT):"
                                    : "Select External Hard Drive / SSD (will be ERASED to APFS '\(volumeName.isEmpty ? "Macintosh HD" : volumeName)'):"
                            )
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)

                            List(availableDisks, selection: $selectedDiskID) { disk in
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
                            .frame(minHeight: 130)
                        }

                        // Volume Name & Optional Apple Silicon Owner Username
                        HStack(spacing: 12) {
                            HStack(spacing: 6) {
                                Text("Volume Name:")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                TextField("Macintosh HD", text: $volumeName)
                                    .textFieldStyle(.roundedBorder)
                            }

                            if selectedMode == .directStartOSInstall && !controller.isHostIntel {
                                HStack(spacing: 6) {
                                    Text("Admin User:")
                                        .font(.caption.bold())
                                        .foregroundStyle(.secondary)
                                    TextField("Volume Owner", text: $ownerUser)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 140)
                                }
                            }
                        }
                    }
                }
            }

            if let capWarn = installCapacityWarning {
                HStack(spacing: 8) {
                    Image(systemName: capWarn.isBlocking ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(capWarn.isBlocking ? .red : .orange)
                    Text(capWarn.message)
                        .font(.caption)
                        .foregroundStyle(capWarn.isBlocking ? .red : .orange)
                    Spacer()
                }
                .padding(8)
                .background((capWarn.isBlocking ? Color.red : Color.orange).opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            Divider()

            HStack {
                Button {
                    Task { await controller.refreshDisks() }
                } label: {
                    Label("Rescan Disks", systemImage: "arrow.clockwise")
                }
                Spacer()
                Button(primaryButtonTitle) {
                    let user = (selectedMode == .directStartOSInstall && !controller.isHostIntel) ? ownerUser : nil
                    pendingOperation = PendingOperation(
                        mode: selectedMode,
                        disk: usesSinglePartition ? nil : selectedDisk,
                        volume: usesSinglePartition ? selectedVolume : nil,
                        volumeName: volumeName,
                        ownerUser: user
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.dryRunMode ? .orange : (selectedMode == .prepareAndLaunchGUI ? .blue : .red))
                .disabled(!canProceed)
            }
        }
        .padding(18)
        .frame(minWidth: 620, minHeight: 500)
        .onAppear {
            if selectedDiskID == nil && availableDisks.count == 1 {
                selectedDiskID = availableDisks.first?.id
            }
            if selectedVolumeID == nil && availablePartitionVolumes.count == 1 {
                selectedVolumeID = availablePartitionVolumes.first?.id
            }
        }
        .onChange(of: targetScope) { _, scope in
            if scope == .wholeDisk && selectedDiskID == nil && availableDisks.count == 1 {
                selectedDiskID = availableDisks.first?.id
            } else if scope == .singlePartition && selectedVolumeID == nil && availablePartitionVolumes.count == 1 {
                selectedVolumeID = availablePartitionVolumes.first?.id
            }
        }
        .alert(
            "Confirm External Drive Operation",
            isPresented: Binding(
                get: { pendingOperation != nil },
                set: { if !$0 { pendingOperation = nil } }
            ),
            presenting: pendingOperation
        ) { op in
            Button("Cancel", role: .cancel) { pendingOperation = nil }
            Button(controller.dryRunMode ? "Run Simulation" : "Erase & Continue", role: .destructive) {
                pendingOperation = nil
                dismiss()
                Task {
                    await controller.installMacOSToTargetDisk(
                        installer: installer,
                        targetDisk: op.disk,
                        targetVolume: op.volume,
                        mode: op.mode,
                        volumeName: op.volumeName,
                        ownerUser: op.ownerUser
                    )
                }
            }
        } message: { op in
            if let vol = op.volume {
                Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")This will ERASE ONLY partition '\(vol.volumeName)' (\(vol.mountPoint) — \(vol.formattedSize)) and write a bootable \(installer.title) installer. Other partitions on the same external drive remain untouched.")
            } else if let disk = op.disk {
                let effectiveName = op.volumeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Macintosh HD" : op.volumeName
                switch op.mode {
                case .prepareAndLaunchGUI:
                    Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")This will ERASE \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize)) to APFS '\(effectiveName)' and launch Apple's '\(installer.title)' GUI installer so you can select '\(effectiveName)' via 'Show All Disks…'.")
                case .bootableExternalDrive:
                    Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")This will ERASE \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize)) and write a full bootable \(installer.title) external drive installer.")
                case .directStartOSInstall:
                    Text("\(controller.dryRunMode ? "[DRY-RUN] " : "")This will pre-check startosinstall --volume support, then ERASE \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize)) to APFS '\(effectiveName)' and install clean macOS from \(installer.title).")
                }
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
                    .keyboardShortcut(.cancelAction)
                Button("Export images.json…") {
                    onExport(baseURL)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}
