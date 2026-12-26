//
//  RestoreImagesLibraryView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI

private enum RestoreImagesCategoryFilter: String, CaseIterable, Identifiable {
    case all = "All Images"
    case tdm = "Intel TDM (.dmg)"
    case intelT2 = "Intel T2 (.ipsw)"
    case appleSilicon = "Apple Silicon (.ipsw)"
    case coverageMatrix = "Coverage Matrix"

    var id: String { rawValue }
}

private enum CoveragePlatformFilter: String, CaseIterable, Identifiable {
    case all = "All Platforms"
    case intelTDM = "Intel TDM"
    case intelT2 = "Intel T2 DFU"
    case appleSilicon = "Apple Silicon DFU"

    var id: String { rawValue }
}

private enum CoverageStatusFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case covered = "Covered Offline"
    case missing = "Missing"

    var id: String { rawValue }
}

private enum RestoreLibraryAlert: Identifiable {
    case redownloadBridgeOS
    case redownloadMacOSIPSW

    var id: String {
        switch self {
        case .redownloadBridgeOS: return "redownload-bridgeos"
        case .redownloadMacOSIPSW: return "redownload-macos-ipsw"
        }
    }

    var title: String {
        switch self {
        case .redownloadBridgeOS: return "Re-Download & Overwrite BridgeOS IPSW?"
        case .redownloadMacOSIPSW: return "Re-Download & Overwrite macOS IPSW?"
        }
    }
}

/// Unified Read-Only Restore Images Library designed for Standard Users (and accessible to Admins).
/// Displays all backup images used across Intel TDM (.dmg), Intel T2 DFU (BridgeOS .ipsw), and
/// Apple Silicon M-Series DFU (macOS .ipsw) with 1-click selection, manifest inspection, and rescanning,
/// while strictly excluding destructive Admin actions (Delete, Rename, Recompress, Backup Capture).
struct RestoreImagesLibraryView: View {
    @Bindable var controller: AppController

    @State private var categoryFilter: RestoreImagesCategoryFilter = .all
    @State private var searchText: String = ""
    @State private var inspectingImage: OSImageItem?
    @State private var activeAlert: RestoreLibraryAlert? = nil
    @State private var isRescanningAll: Bool = false
    @State private var coveragePlatformFilter: CoveragePlatformFilter = .all
    @State private var coverageStatusFilter: CoverageStatusFilter = .all

    private var t2: IntelT2DFUController { controller.intelT2DFU }
    private var mSeries: AppleSiliconController { controller.appleSilicon }
    private var canManageLibrary: Bool { controller.auth.hasPermission(.backupAndImageLibrary) }
    private var isLibrarySyncOrDeployBusy: Bool { controller.isSyncingImages || controller.isDeploying }

    private var filteredTDMImages: [OSImageItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return controller.images }
        return controller.images.filter {
            $0.fileName.localizedCaseInsensitiveContains(q)
                || $0.displayOS.localizedCaseInsensitiveContains(q)
                || ($0.manifest?.osBuild.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var filteredT2IPSWs: [IPSWImageInfo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return t2.localIPSWs }
        return t2.localIPSWs.filter {
            $0.fileName.localizedCaseInsensitiveContains(q)
                || $0.displayLabel.localizedCaseInsensitiveContains(q)
                || ($0.buildVersion?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var filteredMSeriesIPSWs: [IPSWImageInfo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return mSeries.localIPSWs }
        return mSeries.localIPSWs.filter {
            $0.fileName.localizedCaseInsensitiveContains(q)
                || $0.displayLabel.localizedCaseInsensitiveContains(q)
                || ($0.buildVersion?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var totalReadyCount: Int {
        controller.images.count + t2.localIPSWs.count + mSeries.localIPSWs.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSummaryCard

                // Category Filter + Search Row (responsive at 980-1100px widths)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        categoryFilterPicker
                        searchFieldBox
                            .frame(maxWidth: 280)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        categoryFilterPicker
                        searchFieldBox
                    }
                }

                if !controller.auth.canManageBackupAndLibrary {
                    InlineNoticeBar(
                        icon: "lock.shield.fill",
                        message: "Standard User Read-Only Library — You can inspect, search, review Golden Image Coverage, and select cached images for restore. Downloading 15 GB IPSWs, importing, or deleting images requires Backup & Image Library permission.",
                        tone: .info
                    )
                }

                if categoryFilter == .coverageMatrix {
                    goldenImageCoverageMatrixSection
                }

                if categoryFilter == .all || categoryFilter == .tdm {
                    tdmBackupImagesSection
                }

                if categoryFilter == .all || categoryFilter == .intelT2 {
                    intelT2BridgeOSImagesSection
                }

                if categoryFilter == .all || categoryFilter == .appleSilicon {
                    appleSiliconIPSWImagesSection
                }
            }
            .padding(18)
        }
        .navigationTitle("Restore Images (TDM & DFU)")
        .toolbar {
            ToolbarItemGroup {
                if controller.auth.canUseInternetRecoveryRescue {
                    Button {
                        controller.internetRecoveryRescue.openWizard(origin: .tdmRestore, app: controller)
                    } label: {
                        Label(
                            controller.internetRecoveryRescue.isActive ? "Active Rescue…" : "Rescue Stuck Mac",
                            systemImage: "wand.and.stars.inverse"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.pink)
                    .help("Automated Internet Recovery Rescue Wizard (DFU → ECID Lock → TDM Restore)")
                }

                Button {
                    Task { await rescanAllImages() }
                } label: {
                    Label(isRescanningAll ? "Scanning…" : "Rescan All Images", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(isRescanningAll)
            }
        }
        .sheet(item: $inspectingImage) { img in
            ReadOnlyImageManifestSheet(image: img)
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
            case .redownloadBridgeOS:
                Button("Cancel", role: .cancel) { activeAlert = nil }
                Button("Re-Download & Overwrite", role: .destructive) {
                    activeAlert = nil
                    Task { await t2.downloadLatestAndAutoSelect(drivePath: controller.activeDrivePath) }
                }
            case .redownloadMacOSIPSW:
                Button("Cancel", role: .cancel) { activeAlert = nil }
                Button("Re-Download & Overwrite", role: .destructive) {
                    activeAlert = nil
                    Task { await mSeries.downloadLatestMacOSAndAutoSelect(drivePath: controller.activeDrivePath) }
                }
            }
        } message: { alert in
            switch alert {
            case .redownloadBridgeOS:
                Text("This will download the latest official Apple BridgeOS IPSW (~740 MB) into \(controller.activeDrivePath)/ipsw/intel-t2/ and overwrite any existing copy with the same filename.")
            case .redownloadMacOSIPSW:
                Text("This will download the latest official Apple UniversalMac macOS IPSW (~15 GB) into \(controller.activeDrivePath)/ipsw/ and overwrite any existing copy with the same filename.")
            }
        }
    }

    private var categoryFilterPicker: some View {
        Picker("Image Category", selection: $categoryFilter) {
            ForEach(RestoreImagesCategoryFilter.allCases) { cat in
                Text(cat.rawValue).tag(cat)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Image Category Filter")
    }

    private var searchFieldBox: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Filter images by name or macOS version…", text: $searchText)
                .textFieldStyle(.plain)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search filter")
                .help("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
        )
    }

    // MARK: - Top Summary Banner

    private var headerSummaryCard: some View {
        GroupBox {
            HStack(spacing: 14) {
                Image(systemName: "opticaldiscdrive.fill")
                    .font(.title.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(Color.teal)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Backup & Firmware Restore Images")
                            .font(.title3.bold())
                        StatusPill(
                            text: canManageLibrary ? "LIBRARY MANAGER" : "READ-ONLY LIBRARY",
                            icon: canManageLibrary ? "checkmark.shield.fill" : "lock.shield.fill",
                            tint: .teal
                        )
                        StatusPill(text: "\(totalReadyCount) Ready", icon: "checkmark.seal.fill", tint: totalReadyCount > 0 ? .green : .orange)
                    }
                    Text("Inspect and select verified macOS .dmg backup images for Intel TDM restores and signed Apple .ipsw firmware images for Intel T2 & Apple Silicon DFU restores.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    let coverageRows = controller.computeGoldenImageCoverage()
                    let coveredCount = coverageRows.filter(\.coveredOffline).count
                    HStack(spacing: 12) {
                        Label("\(controller.images.count) Intel TDM (.dmg)", systemImage: "bolt.horizontal.circle.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.blue)
                        Label("\(t2.localIPSWs.count) T2 BridgeOS (.ipsw)", systemImage: "cpu.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                        Label("\(mSeries.localIPSWs.count) M-Series macOS (.ipsw)", systemImage: "cpu")
                            .font(.caption.bold())
                            .foregroundStyle(.indigo)
                        if !coverageRows.isEmpty {
                            Button {
                                categoryFilter = .coverageMatrix
                            } label: {
                                Label(
                                    "Coverage: \(coveredCount)/\(coverageRows.count)",
                                    systemImage: coveredCount == coverageRows.count ? "checkmark.seal.fill" : "square.grid.2x2"
                                )
                                .font(.caption.bold())
                                .foregroundStyle(coveredCount == coverageRows.count ? .green : .teal)
                            }
                            .buttonStyle(.plain)
                            .help("Open Golden Image Coverage Matrix")
                        }
                    }
                }

                Spacer(minLength: 8)

                Button {
                    Task { await rescanAllImages() }
                } label: {
                    Label(isRescanningAll ? "Rescanning…" : "Rescan Images", systemImage: "arrow.clockwise")
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .teal))
                .disabled(isRescanningAll)
            }
            .padding(6)
        }
    }

    // MARK: - Section 1: Intel TDM Backup Images (.dmg)

    private var tdmBackupImagesSection: some View {
        let pinnedImage = controller.preferredTDMOverrideImageID.flatMap { id in
            controller.images.first(where: { $0.id == id })
        }

        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Label("Intel TDM Backup Images (.dmg)", systemImage: "bolt.horizontal.circle.fill")
                                .font(.headline)
                                .foregroundStyle(.blue)
                            StatusPill(text: "\(controller.images.count) Available", tint: controller.images.isEmpty ? .orange : .blue)
                        }
                        if let pinnedImage {
                            Text("Pinned Default Override: \(pinnedImage.fileName) (\(pinnedImage.displayOS)) — Zero-Prohibitory compatibility protection stays enforced.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Text("Active Mode: Auto-Select Latest Compatible macOS .dmg per Intel Mac model (recommended).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if pinnedImage != nil {
                        Button {
                            controller.preferredTDMOverrideImageID = nil
                            controller.statusBanner = "Intel TDM image selection reset to Auto-Match Latest Compatible macOS."
                        } label: {
                            Label("Reset to Auto-Match", systemImage: "sparkles")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .green, compact: true))
                    }

                    if controller.auth.canAccess(.tdmRestore) {
                        Button {
                            controller.selectedSection = .tdmRestore
                        } label: {
                            Label("Open Intel TDM →", systemImage: "arrow.right.circle.fill")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))
                    }
                }

                Divider()

                if controller.images.isEmpty {
                    InlineNoticeBar(
                        icon: "exclamationmark.triangle.fill",
                        message: "No macOS .dmg backup images were found in \(controller.activeDrivePath)/imgs. Click Rescan Images or ask an Administrator to load macOS .dmg images onto the bench drive.",
                        tone: .warning
                    )
                } else if filteredTDMImages.isEmpty {
                    Text("No Intel TDM .dmg images match '\(searchText)'.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(filteredTDMImages) { img in
                        let isPinned = (controller.preferredTDMOverrideImageID == img.id)
                        let isInUse = controller.activeRestoreImageFileNames.contains(img.fileName)

                        HStack(spacing: 12) {
                            Image(systemName: "externaldrive.fill")
                                .font(.title3)
                                .foregroundStyle(isPinned ? .green : .blue)
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(img.fileName)
                                        .font(.subheadline.bold())
                                    if isPinned {
                                        StatusPill(text: "SELECTED FOR TDM", icon: "checkmark.circle.fill", tint: .green)
                                    }
                                    if img.manifest != nil {
                                        StatusPill(text: "VERIFIED MANIFEST", tint: .teal)
                                    }
                                    if isInUse {
                                        StatusPill(text: "IN USE", tint: .blue)
                                    }
                                }
                                Text("\(img.displayOS) • \(img.formattedSize) • Format: \(img.manifest?.compressionFormat ?? "Standard DMG")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button {
                                inspectingImage = img
                            } label: {
                                Label("Inspect", systemImage: "doc.text.magnifyingglass")
                            }
                            .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))

                            if controller.auth.canAccess(.tdmRestore) {
                                Button {
                                    controller.preferredTDMOverrideImageID = img.id
                                    controller.selectedSection = .tdmRestore
                                } label: {
                                    Label(isPinned ? "Open in TDM" : "Use in Intel TDM", systemImage: "bolt.horizontal.circle.fill")
                                }
                                .buttonStyle(BenchPrimaryButtonStyle(tint: isPinned ? .green : .blue, compact: true))
                            }
                        }
                        .padding(10)
                        .background(isPinned ? Color.green.opacity(0.08) : Color.secondary.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                                .stroke(isPinned ? Color.green.opacity(0.35) : Color.clear, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Section 2: Intel T2 DFU BridgeOS Firmware (.ipsw)

    private var intelT2BridgeOSImagesSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Label("Intel T2 DFU BridgeOS Firmware (.ipsw)", systemImage: "cpu.fill")
                                .font(.headline)
                                .foregroundStyle(.orange)
                            StatusPill(
                                text: t2.localIPSWs.isEmpty ? "Download Available" : "\(t2.localIPSWs.count) Cached",
                                tint: t2.localIPSWs.isEmpty ? .orange : .green
                            )
                        }
                        Text("Used by Intel T2 DFU Restore, Revive, and the Internet Recovery Stuck Mac Rescue Wizard (2018–2020 T2 Macs).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if canManageLibrary {
                        if t2.localIPSWs.isEmpty {
                            Button {
                                Task { await t2.downloadLatestAndAutoSelect(drivePath: controller.activeDrivePath) }
                            } label: {
                                Label(
                                    t2.isDownloadingFirmware ? "Downloading BridgeOS…" : "Download Official BridgeOS IPSW",
                                    systemImage: "arrow.down.circle.fill"
                                )
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: .orange, compact: true))
                            .disabled(t2.isDownloadingFirmware || t2.isCheckingFirmware || isLibrarySyncOrDeployBusy)
                        } else {
                            Button {
                                activeAlert = .redownloadBridgeOS
                            } label: {
                                Label(
                                    t2.isDownloadingFirmware ? "Downloading BridgeOS…" : "Re-Download",
                                    systemImage: "arrow.down.circle"
                                )
                            }
                            .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))
                            .disabled(t2.isDownloadingFirmware || t2.isCheckingFirmware || isLibrarySyncOrDeployBusy)
                            .help(isLibrarySyncOrDeployBusy ? "Disabled while Deploy or Two-Way Sync is running." : "Re-download latest official Apple BridgeOS IPSW")
                        }
                    }

                    if controller.auth.canAccess(.intelT2DFU) {
                        Button {
                            controller.selectedSection = .intelT2DFU
                        } label: {
                            Label("Open Intel T2 DFU →", systemImage: "arrow.right.circle.fill")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))
                    }
                }

                if t2.isDownloadingFirmware {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(t2.firmwareDownloadTitle.isEmpty ? "Downloading Official Apple BridgeOS IPSW…" : t2.firmwareDownloadTitle)
                                .font(.caption.bold())
                            Spacer()
                            Text("\(Int(t2.firmwareDownloadProgress * 100))%")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.orange)
                            if canManageLibrary {
                                Button("Cancel", role: .destructive) {
                                    t2.cancelFirmwareDownload()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        ProgressView(value: t2.firmwareDownloadProgress).tint(.orange)
                        Text(t2.firmwareDownloadStep)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                }

                Divider()

                if t2.localIPSWs.isEmpty {
                    InlineNoticeBar(
                        icon: canManageLibrary ? "icloud.and.arrow.down" : "lock.shield.fill",
                        message: canManageLibrary
                            ? "No local BridgeOS .ipsw cached in \(controller.activeDrivePath)/ipsw/intel-t2/. Click 'Download Official BridgeOS IPSW' above (~740 MB) or launch Rescue Stuck Mac to download automatically."
                            : "No local BridgeOS .ipsw cached on the bench drive. Library downloads, imports, and deletions require Backup & Image Library permission — ask an Admin to grant access or download the BridgeOS IPSW.",
                        tone: .info
                    )
                } else if filteredT2IPSWs.isEmpty {
                    Text("No Intel T2 BridgeOS .ipsw images match '\(searchText)'.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(filteredT2IPSWs) { ipsw in
                        let isActive = (t2.selectedIPSW?.id == ipsw.id)
                        HStack(spacing: 12) {
                            Image(systemName: isActive ? "checkmark.seal.fill" : "doc.zipper")
                                .font(.title3)
                                .foregroundStyle(isActive ? .green : .orange)
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(ipsw.displayLabel)
                                        .font(.subheadline.bold())
                                    if isActive {
                                        StatusPill(text: "ACTIVE FOR T2 DFU", icon: "checkmark.circle.fill", tint: .green)
                                    }
                                    StatusPill(text: ipsw.formattedSize, tint: .secondary)
                                }
                                Text(ipsw.fileName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            if isActive {
                                if controller.auth.canAccess(.intelT2DFU) {
                                    Button {
                                        controller.selectedSection = .intelT2DFU
                                    } label: {
                                        Label("Use in T2 DFU", systemImage: "cpu.fill")
                                    }
                                    .buttonStyle(BenchPrimaryButtonStyle(tint: .green, compact: true))
                                }
                            } else {
                                Button {
                                    t2.selectedIPSWID = ipsw.id
                                    controller.statusBanner = "Active Intel T2 BridgeOS image set to \(ipsw.displayLabel)."
                                } label: {
                                    Label("Set Active", systemImage: "checkmark.circle")
                                }
                                .buttonStyle(BenchPrimaryButtonStyle(tint: .orange, compact: true))
                            }
                        }
                        .padding(10)
                        .background(isActive ? Color.green.opacity(0.08) : Color.secondary.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                                .stroke(isActive ? Color.green.opacity(0.35) : Color.clear, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Section 3: Apple Silicon M-Series DFU Firmware (.ipsw)

    private var appleSiliconIPSWImagesSection: some View {
        let isUsingOnlineLatest = (mSeries.selectedIPSWID == AppleSiliconController.appleLatestIPSWToken)

        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Label("Apple Silicon (M1–M4) DFU Firmware (.ipsw)", systemImage: "cpu")
                                .font(.headline)
                                .foregroundStyle(.indigo)
                            StatusPill(
                                text: mSeries.localIPSWs.isEmpty ? "Online Fallback Ready" : "\(mSeries.localIPSWs.count) Local IPSW\(mSeries.localIPSWs.count == 1 ? "" : "s")",
                                tint: mSeries.localIPSWs.isEmpty ? .orange : .indigo
                            )
                        }
                        Text("Used by Apple Silicon M-Series DFU Restore & Revive (~10–15 min with local cached UniversalMac .ipsw).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if canManageLibrary {
                        if mSeries.localIPSWs.isEmpty {
                            Button {
                                Task { await mSeries.downloadLatestMacOSAndAutoSelect(drivePath: controller.activeDrivePath) }
                            } label: {
                                Label(
                                    mSeries.isDownloadingIPSW ? "Downloading macOS IPSW…" : "Download Official macOS IPSW",
                                    systemImage: "arrow.down.circle.fill"
                                )
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: .indigo, compact: true))
                            .disabled(mSeries.isDownloadingIPSW || mSeries.isCheckingFirmware || isLibrarySyncOrDeployBusy)
                        } else {
                            Button {
                                activeAlert = .redownloadMacOSIPSW
                            } label: {
                                Label(
                                    mSeries.isDownloadingIPSW ? "Downloading macOS IPSW…" : "Re-Download",
                                    systemImage: "arrow.down.circle"
                                )
                            }
                            .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                            .disabled(mSeries.isDownloadingIPSW || mSeries.isCheckingFirmware || isLibrarySyncOrDeployBusy)
                            .help(isLibrarySyncOrDeployBusy ? "Disabled while Deploy or Two-Way Sync is running." : "Re-download latest official Apple macOS IPSW")
                        }
                    }

                    if controller.auth.canAccess(.appleSilicon) {
                        Button {
                            mSeries.selectedTab = .dfuRestore
                            controller.selectedSection = .appleSilicon
                        } label: {
                            Label("Open Apple Silicon DFU →", systemImage: "arrow.right.circle.fill")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                    }
                }

                if mSeries.isDownloadingIPSW {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(mSeries.ipswDownloadTitle.isEmpty ? "Downloading Official Apple macOS IPSW…" : mSeries.ipswDownloadTitle)
                                .font(.caption.bold())
                            Spacer()
                            Text("\(Int(mSeries.ipswDownloadProgress * 100))%")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.indigo)
                            if canManageLibrary {
                                Button("Cancel", role: .destructive) {
                                    mSeries.cancelIPSWDownload()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        ProgressView(value: mSeries.ipswDownloadProgress).tint(.indigo)
                        Text(mSeries.ipswDownloadStep)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(Color.indigo.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                }

                Divider()

                // Online Apple Latest Signed Option
                HStack(spacing: 12) {
                    Image(systemName: "icloud.and.arrow.down.fill")
                        .font(.title3)
                        .foregroundStyle(isUsingOnlineLatest ? .green : .indigo)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Apple Latest Signed macOS (Online Auto-Download)")
                                .font(.subheadline.bold())
                            if isUsingOnlineLatest {
                                StatusPill(text: "ACTIVE FOR M-SERIES DFU", icon: "checkmark.circle.fill", tint: .green)
                            }
                            StatusPill(text: "~20–40 min", tint: .secondary)
                        }
                        Text("Downloads the newest Apple-signed UniversalMac firmware live via cfgutil when no local IPSW is selected.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if !isUsingOnlineLatest {
                        Button {
                            mSeries.selectedIPSWID = AppleSiliconController.appleLatestIPSWToken
                            controller.statusBanner = "Apple Silicon DFU set to Online Latest Signed macOS."
                        } label: {
                            Label("Select Online", systemImage: "icloud.and.arrow.down")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                    }
                }
                .padding(10)
                .background(isUsingOnlineLatest ? Color.green.opacity(0.08) : Color.secondary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

                if mSeries.localIPSWs.isEmpty {
                    InlineNoticeBar(
                        icon: canManageLibrary ? "info.circle.fill" : "lock.shield.fill",
                        message: canManageLibrary
                            ? "No local UniversalMac_*.ipsw cached in \(controller.activeDrivePath)/ipsw/. Click 'Download Official macOS IPSW' above (~15 GB) for fast offline restores, or use Online Auto-Download."
                            : "No local UniversalMac_*.ipsw cached on the bench drive. 15 GB IPSW downloads, imports, and deletions require Backup & Image Library permission — ask an Admin to grant access or populate the bench drive, or select Online Auto-Download.",
                        tone: .info
                    )
                } else if filteredMSeriesIPSWs.isEmpty {
                    Text("No Apple Silicon .ipsw images match '\(searchText)'.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(filteredMSeriesIPSWs) { ipsw in
                        let isActive = (mSeries.selectedIPSWID == ipsw.id)
                        HStack(spacing: 12) {
                            Image(systemName: isActive ? "checkmark.seal.fill" : "doc.zipper")
                                .font(.title3)
                                .foregroundStyle(isActive ? .green : .indigo)
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(ipsw.displayLabel)
                                        .font(.subheadline.bold())
                                    if isActive {
                                        StatusPill(text: "ACTIVE FOR M-SERIES DFU", icon: "checkmark.circle.fill", tint: .green)
                                    }
                                    StatusPill(text: ipsw.formattedSize, tint: .secondary)
                                    StatusPill(
                                        text: ipsw.isValidManifest ? "\(ipsw.supportedProductTypes.count) M-Series Models" : "Manifest Unverified",
                                        tint: ipsw.isValidManifest ? .teal : .orange
                                    )
                                }
                                Text(ipsw.fileName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            if isActive {
                                if controller.auth.canAccess(.appleSilicon) {
                                    Button {
                                        mSeries.selectedTab = .dfuRestore
                                        controller.selectedSection = .appleSilicon
                                    } label: {
                                        Label("Use in M-Series DFU", systemImage: "cpu")
                                    }
                                    .buttonStyle(BenchPrimaryButtonStyle(tint: .green, compact: true))
                                }
                            } else {
                                Button {
                                    mSeries.selectedIPSWID = ipsw.id
                                    controller.statusBanner = "Active Apple Silicon DFU image set to \(ipsw.displayLabel)."
                                } label: {
                                    Label("Set Active", systemImage: "checkmark.circle")
                                }
                                .buttonStyle(BenchPrimaryButtonStyle(tint: .indigo, compact: true))
                            }
                        }
                        .padding(10)
                        .background(isActive ? Color.green.opacity(0.08) : Color.secondary.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                                .stroke(isActive ? Color.green.opacity(0.35) : Color.clear, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Section 4: F6 Golden Image Coverage Matrix

    private var goldenImageCoverageMatrixSection: some View {
        let allRows = controller.computeGoldenImageCoverage()
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        let platformFiltered = allRows.filter { row in
            switch coveragePlatformFilter {
            case .all: return true
            case .intelTDM: return row.platform == "Intel TDM"
            case .intelT2: return row.platform == "Intel T2 DFU"
            case .appleSilicon: return row.platform == "Apple Silicon DFU"
            }
        }

        let statusFiltered = platformFiltered.filter { row in
            switch coverageStatusFilter {
            case .all: return true
            case .covered: return row.coveredOffline
            case .missing: return !row.coveredOffline
            }
        }

        let visibleRows = statusFiltered.filter { row in
            guard !q.isEmpty else { return true }
            return row.modelIdentifier.localizedCaseInsensitiveContains(q)
                || row.marketingName.localizedCaseInsensitiveContains(q)
                || row.requiredOSLabel.localizedCaseInsensitiveContains(q)
                || row.platform.localizedCaseInsensitiveContains(q)
                || (row.matchedFileName?.localizedCaseInsensitiveContains(q) ?? false)
        }

        let coveredTotal = allRows.filter(\.coveredOffline).count
        let missingTotal = allRows.count - coveredTotal
        let signingWarnings = allRows.filter(\.isSigningWarning).count

        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Label("Golden Image Coverage Matrix", systemImage: "square.grid.2x2.fill")
                                .font(.headline)
                                .foregroundStyle(.teal)
                            StatusPill(
                                text: "\(coveredTotal)/\(allRows.count) Covered Offline",
                                icon: missingTotal == 0 ? "checkmark.seal.fill" : "checklist",
                                tint: missingTotal == 0 ? .green : .teal
                            )
                            if missingTotal > 0 {
                                StatusPill(text: "\(missingTotal) Missing", icon: "exclamationmark.triangle.fill", tint: .orange)
                            }
                            if signingWarnings > 0 {
                                StatusPill(text: "\(signingWarnings) Signing Warning\(signingWarnings == 1 ? "" : "s")", icon: "signature", tint: .red)
                            }
                        }
                        Text("Verifies offline restore readiness across every Intel TDM (.dmg), Intel T2 BridgeOS (.ipsw), and Apple Silicon (.ipsw) hardware line against images currently stored on the active bench drive.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                // Filter controls (platform + coverage status)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Picker("Platform", selection: $coveragePlatformFilter) {
                            ForEach(CoveragePlatformFilter.allCases) { plat in
                                Text(plat.rawValue).tag(plat)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .accessibilityLabel("Coverage Matrix Platform Filter")

                        Picker("Coverage Status", selection: $coverageStatusFilter) {
                            ForEach(CoverageStatusFilter.allCases) { st in
                                Text(st.rawValue).tag(st)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 280)
                        .accessibilityLabel("Coverage Status Filter")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Platform", selection: $coveragePlatformFilter) {
                            ForEach(CoveragePlatformFilter.allCases) { plat in
                                Text(plat.rawValue).tag(plat)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Picker("Coverage Status", selection: $coverageStatusFilter) {
                            ForEach(CoverageStatusFilter.allCases) { st in
                                Text(st.rawValue).tag(st)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }

                Divider()

                if visibleRows.isEmpty {
                    InlineNoticeBar(
                        icon: "magnifyingglass",
                        message: "No hardware lines match the current platform, status, and search filters.",
                        tone: .info
                    )
                } else {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(visibleRows) { row in
                            coverageMatrixRowCard(row)
                        }
                    }
                }
            }
            .padding(6)
        }
    }

    private func coverageMatrixRowCard(_ row: GoldenImageCoverageRow) -> some View {
        let platformColor: Color = {
            switch row.platform {
            case "Intel TDM": return .blue
            case "Intel T2 DFU": return .orange
            case "Apple Silicon DFU": return .indigo
            default: return .secondary
            }
        }()

        return HStack(spacing: 10) {
            Image(systemName: row.coveredOffline ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(row.coveredOffline ? (row.isSigningWarning ? .orange : .green) : .orange)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.modelIdentifier)
                        .font(.subheadline.bold().monospaced())
                    Text(row.marketingName)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    StatusPill(text: row.platform, tint: platformColor)
                }
                HStack(spacing: 8) {
                    Text("Required: \(row.requiredOSLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let matched = row.matchedFileName {
                        Text("• Matched: \(matched)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.green)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("• No compatible local image on bench drive")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if let signLabel = row.signingStatusLabel, !signLabel.isEmpty {
                    StatusPill(
                        text: signLabel,
                        icon: row.isSigningWarning ? "exclamationmark.triangle.fill" : "checkmark.shield.fill",
                        tint: row.isSigningWarning ? .orange : .teal
                    )
                }
                StatusPill(
                    text: row.coveredOffline ? "COVERED" : "MISSING",
                    tint: row.coveredOffline ? .green : .red
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(row.coveredOffline ? Color.green.opacity(0.05) : Color.orange.opacity(0.07))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                .stroke(
                    row.coveredOffline
                        ? (row.isSigningWarning ? Color.orange.opacity(0.32) : Color.green.opacity(0.22))
                        : Color.orange.opacity(0.32),
                    lineWidth: 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
    }

    private func rescanAllImages() async {
        guard !isRescanningAll else { return }
        isRescanningAll = true
        defer { isRescanningAll = false }
        async let tdmTask: Void = controller.refreshImages()
        async let t2Task: Void = t2.refreshAll(drivePath: controller.activeDrivePath, checkRemoteFeed: false)
        async let mTask: Void = mSeries.refreshLocalIPSWs(drivePath: controller.activeDrivePath)
        _ = await (tdmTask, t2Task, mTask)
        controller.statusBanner = "Rescanned Restore Images: \(controller.images.count) TDM .dmg • \(t2.localIPSWs.count) T2 .ipsw • \(mSeries.localIPSWs.count) M-Series .ipsw."
    }
}

/// Read-only manifest inspection sheet for Standard Users (shows OS version, build, compression, and SHA-256).
private struct ReadOnlyImageManifestSheet: View {
    let image: OSImageItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(image.fileName)
                        .font(.title3.bold())
                    Text("\(image.displayOS) • \(image.formattedSize)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
                    .keyboardShortcut(.cancelAction)
                Button("Done") { dismiss() }
                    .buttonStyle(BenchPrimaryButtonStyle(tint: .blue, compact: true))
                    .keyboardShortcut(.defaultAction)
            }

            Divider()

            if let m = image.manifest {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    manifestRow("OS Version", "macOS \(m.osMajor) \(m.osName) (\(m.osVersion) • Build \(m.osBuild))")
                    manifestRow("Architecture", m.architecture)
                    manifestRow("Compression", m.compressionFormat)
                    manifestRow("ASR Scanned", m.asrScanned ? "Yes (--nostream verified)" : "No")
                    manifestRow("Size on Disk", image.formattedSize)
                    manifestRow("Created At", m.createdAt)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("SHA-256 Checksum")
                            .font(.caption.bold())
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(m.sha256, forType: .string)
                        } label: {
                            Label("Copy SHA-256", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .teal, compact: true))
                    }
                    Text(m.sha256)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                }
            } else {
                InlineNoticeBar(
                    icon: "info.circle.fill",
                    message: "This .dmg does not have a sidecar .json manifest yet. It can still be restored normally using Intel TDM Restore.",
                    tone: .info
                )
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func manifestRow(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                .frame(width: 115, alignment: .leading)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
        }
    }
}
