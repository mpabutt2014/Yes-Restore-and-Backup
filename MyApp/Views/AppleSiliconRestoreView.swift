//
//  AppleSiliconRestoreView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum AppleSiliconAlert {
    case confirmRestore
    case confirmRevive
    case cancelJob(AppleSiliconJobState)
    case cancelAllJobs
    case deleteIPSW(IPSWImageInfo)
    case clearConfiguratorCache
    case flushSharedCache
    case eraseOOBEPanics

    var title: String {
        switch self {
        case .confirmRestore:
            return "DFU Restore — Erase & Install Clean macOS ('Hello' Screen)"
        case .confirmRevive:
            return "DFU Revive — Repair Firmware & RecoveryOS"
        case .cancelJob:
            return "Abort Active M-Series DFU Restore?"
        case .cancelAllJobs:
            return "Abort All Active M-Series DFU Restores?"
        case .deleteIPSW:
            return "Delete Local IPSW?"
        case .clearConfiguratorCache:
            return "Clear Apple Configurator Firmware Cache?"
        case .flushSharedCache:
            return "Flush Shared Apple Content Cache?"
        case .eraseOOBEPanics:
            return "Erase Remote Kernel Panic Logs?"
        }
    }
}

struct AppleSiliconRestoreView: View {
    @Bindable var controller: AppController

    private var mSeries: AppleSiliconController {
        controller.appleSilicon
    }

    private var draft: AppleSiliconDraftState {
        controller.appleSiliconDraft
    }

    @State private var isRescueGuideExpanded: Bool = false
    @State private var showHostReadinessDetails: Bool = false
    @State private var showIPSWLibrary: Bool = false
    @State private var showWorkflowA: Bool = false
    @State private var showWorkflowB: Bool = false
    @State private var guideSearchText: String = ""
    @State private var activeAlert: AppleSiliconAlert? = nil
    @State private var isDropTargeted: Bool = false
    @State private var showingSavedLogsSheet: Bool = false
    @State private var liveHeroScrollTrigger: Int = 0
    @State private var focusedBarcodeECID: String? = nil
    @State private var barcodePairBanner: String? = nil
    @State private var dismissedSafeToUnplugJobIDs: Set<UUID> = []
    @State private var oobeSSHPassword: String = ""
    @State private var oobeClearUnifiedLogs: Bool = false
    @State private var useForensicConsoleStream: Bool = false
    @State private var forensicFilterMode: DFUConsoleFilterMode = .all
    @State private var forensicSearchText: String = ""
    @State private var viewingPassiveForensicStream: Bool = false
    @State private var showDiagnosisEvidence: Bool = false
    @State private var showRescueFaultEvidence: Bool = false
    @State private var selectedExclamationTargetECID: String? = nil

    private var selectedDevices: [AppleSiliconDevice] {
        mSeries.devices.filter {
            draft.selectedECIDs.contains($0.ecid)
                && !mSeries.runningDeviceECIDs.contains(ECIDNormalizer.canonicalKey($0.ecid))
        }
    }

    private var completedSafeToUnplugJobs: [AppleSiliconJobState] {
        mSeries.jobs.filter { !$0.isRunning && !$0.didFail && !dismissedSafeToUnplugJobIDs.contains($0.id) }
    }

    private var activeBarcodeTargetECID: String? {
        if let focused = focusedBarcodeECID, mSeries.devices.contains(where: { $0.ecid == focused }) {
            return focused
        }
        if let firstEmptySelected = selectedDevices.first(where: {
            (draft.perECIDSerialInputs[$0.ecid] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return firstEmptySelected.ecid
        }
        return selectedDevices.first?.ecid ?? mSeries.devices.first?.ecid
    }

    private var selectedHasIBootRecovery: Bool {
        selectedDevices.contains(where: \.isStuckInIBootRecovery)
    }

    private var selectedLocalIPSW: IPSWImageInfo? {
        mSeries.selectedLocalIPSW
    }

    private var selectedHasIPSWMismatch: Bool {
        guard let ipsw = selectedLocalIPSW else { return false }
        return selectedDevices.contains { dev in
            let modelID = dev.deviceType.isEmpty ? dev.matchedModel?.modelIdentifier : dev.deviceType
            let cpid = dev.usbCPID.isEmpty ? nil : dev.usbCPID
            let bdid = dev.usbBDID.isEmpty ? nil : dev.usbBDID
            return ipsw.supports(deviceType: modelID, cpid: cpid, bdid: bdid) == false
        }
    }

    private var filteredGuideModels: [AppleSiliconMacModel] {
        let q = guideSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return mSeries.models }
        return mSeries.models.filter {
            $0.marketingName.localizedCaseInsensitiveContains(q)
                || $0.modelIdentifier.localizedCaseInsensitiveContains(q)
                || $0.chipFamily.localizedCaseInsensitiveContains(q)
                || $0.family.localizedCaseInsensitiveContains(q)
        }
    }

    private var effectiveGuideModelID: String {
        let saved = draft.guideModelID
        if !saved.isEmpty, mSeries.models.contains(where: { $0.id == saved }) {
            return saved
        }
        if mSeries.models.contains(where: { $0.id == "MacBookAir10,1" }) {
            return "MacBookAir10,1"
        }
        return mSeries.models.first?.id ?? "MacBookAir10,1"
    }

    private var activeGuideModel: AppleSiliconMacModel? {
        mSeries.models.first(where: { $0.id == effectiveGuideModelID }) ?? mSeries.models.first
    }

    // C-16: Single consolidated enum-backed alert presenter (prevents macOS SwiftUI from dropping chained alerts).
    var body: some View {
        contentWithLifecycle
            .alert(
                activeAlert?.title ?? "",
                isPresented: Binding(
                    get: { activeAlert != nil },
                    set: { if !$0 { activeAlert = nil } }
                ),
                presenting: activeAlert
            ) { alert in
                alertButtons(for: alert)
            } message: { alert in
                alertMessage(for: alert)
            }
    }

    @ViewBuilder
    private func alertButtons(for alert: AppleSiliconAlert) -> some View {
        switch alert {
        case .confirmRestore:
            Button("Cancel", role: .cancel) { activeAlert = nil }
            Button(
                "Erase & DFU Restore (\(selectedDevices.count) Mac\(selectedDevices.count == 1 ? "" : "s"))",
                role: .destructive
            ) {
                activeAlert = nil
                let targets = selectedDevices
                let ipsw = selectedLocalIPSW
                let serialOverrides = draft.perECIDSerialInputs
                let portLabels = Dictionary(uniqueKeysWithValues: targets.compactMap { dev -> (String, String)? in
                    guard let label = controller.displayPortLabel(forDiskOrECID: dev.ecid), !label.isEmpty else { return nil }
                    return (dev.ecid, label)
                })
                liveHeroScrollTrigger += 1
                Task {
                    await mSeries.runDFUBatch(
                        devices: targets,
                        operation: .dfuRestore,
                        ipsw: ipsw,
                        drivePath: controller.activeDrivePath,
                        dryRun: controller.dryRunMode,
                        perECIDSerialOverrides: serialOverrides,
                        perECIDPortLabels: portLabels,
                        onAuditUpdated: { await controller.refreshAuditLogs() }
                    )
                }
            }

        case .confirmRevive:
            Button("Cancel", role: .cancel) { activeAlert = nil }
            Button("Start DFU Revive (\(selectedDevices.count) Mac\(selectedDevices.count == 1 ? "" : "s"))") {
                activeAlert = nil
                let targets = selectedDevices
                let ipsw = selectedLocalIPSW
                let serialOverrides = draft.perECIDSerialInputs
                let portLabels = Dictionary(uniqueKeysWithValues: targets.compactMap { dev -> (String, String)? in
                    guard let label = controller.displayPortLabel(forDiskOrECID: dev.ecid), !label.isEmpty else { return nil }
                    return (dev.ecid, label)
                })
                liveHeroScrollTrigger += 1
                Task {
                    await mSeries.runDFUBatch(
                        devices: targets,
                        operation: .dfuRevive,
                        ipsw: ipsw,
                        drivePath: controller.activeDrivePath,
                        dryRun: controller.dryRunMode,
                        perECIDSerialOverrides: serialOverrides,
                        perECIDPortLabels: portLabels,
                        onAuditUpdated: { await controller.refreshAuditLogs() }
                    )
                }
            }

        case .cancelJob(let job):
            Button("Keep Running (Recommended)", role: .cancel) { activeAlert = nil }
            Button("Force Cancel Restore", role: .destructive) {
                let id = job.id
                activeAlert = nil
                mSeries.cancelJob(id: id)
            }

        case .cancelAllJobs:
            Button("Keep Running (Recommended)", role: .cancel) { activeAlert = nil }
            Button("Force Cancel All", role: .destructive) {
                activeAlert = nil
                mSeries.cancelAllActive()
            }

        case .deleteIPSW(let ipsw):
            Button("Cancel", role: .cancel) { activeAlert = nil }
            Button("Delete", role: .destructive) {
                activeAlert = nil
                guard !mSeries.hasRunningJob && !mSeries.isDownloadingIPSW else { return }
                if mSeries.selectedIPSWID == ipsw.id {
                    mSeries.selectedIPSWID = AppleSiliconController.appleLatestIPSWToken
                }
                Task { await mSeries.deleteIPSW(ipsw, drivePath: controller.activeDrivePath) }
            }

        case .clearConfiguratorCache:
            Button("Cancel", role: .cancel) { activeAlert = nil }
            Button("Clear Cache", role: .destructive) {
                activeAlert = nil
                Task { await mSeries.clearConfiguratorFirmwareCache(drivePath: controller.activeDrivePath) }
            }

        case .flushSharedCache:
            Button("Cancel", role: .cancel) { activeAlert = nil }
            Button("Flush Shared Cache", role: .destructive) {
                activeAlert = nil
                Task { await mSeries.flushSharedContentCache() }
            }

        case .eraseOOBEPanics:
            Button("Cancel", role: .cancel) {
                activeAlert = nil
                oobeSSHPassword = "" // L-13: Clear plaintext SSH password on cancel
            }
            Button(controller.dryRunMode ? "Dry-Run Panic Erase" : "Erase Panic Logs", role: .destructive) {
                activeAlert = nil
                let host = draft.remoteSSHHost
                let user = draft.remoteSSHUser
                let pass = oobeSSHPassword
                let clearUnified = oobeClearUnifiedLogs
                let dryRun = controller.dryRunMode
                oobeSSHPassword = "" // L-13: Clear plaintext SSH password immediately after capture
                Task {
                    await mSeries.eraseOOBEPanicLogs(
                        host: host,
                        adminUser: user,
                        password: pass,
                        clearUnifiedLogs: clearUnified,
                        dryRun: dryRun,
                        drivePath: controller.activeDrivePath
                    )
                    oobeSSHPassword = "" // L-13: Guarantee cleared on completion
                    await controller.refreshSavedJobLogs()
                }
            }
        }
    }

    @ViewBuilder
    private func alertMessage(for alert: AppleSiliconAlert) -> some View {
        switch alert {
        case .confirmRestore:
            Text(restoreConfirmMessage)
        case .confirmRevive:
            let names = selectedDevices.map { "\($0.displayName) (ECID \($0.ecid))" }.joined(separator: "\n")
            Text("Revive repairs Apple Silicon firmware and RecoveryOS while attempting to preserve existing user data on:\n\n\(names)\n\n(Note: Revive does NOT wipe user data to the 'Hello' screen.)")
        case .cancelJob(let job):
            let elapsed = OperationStageMapper.formatElapsed(startedAt: job.startedAt, completedAt: nil, now: Date()) ?? "running"
            Text("Restore for \(job.deviceLabel) is actively running (\(Int(job.progress * 100))% • Elapsed: \(elapsed)). Cancelling mid-flash can leave the target Mac at the ! Recovery screen until you re-run DFU Restore.")
        case .cancelAllJobs:
            Text("This will immediately terminate all active cfgutil DFU restore processes. Interrupted Macs may boot to the ! Recovery screen until restored again.")
        case .deleteIPSW(let ipsw):
            Text("Permanently delete \(ipsw.fileName) from \(controller.activeDrivePath)/ipsw?")
        case .clearConfiguratorCache:
            let sizeLabel = mSeries.readiness?.configuratorCache.formattedTotalSize ?? "cached firmware"
            Text("This permanently deletes \(sizeLabel) of downloaded firmware files from Apple Configurator's Host SSD cache (typically 15–40 GB). Future restores without a local IPSW will need to re-download from Apple.")
        case .flushSharedCache:
            let used = mSeries.contentCacheStatus?.formattedCacheUsed ?? "all cached OS packages"
            Text("This permanently wipes \(used) from the Host Mac's shared Apple Content Cache. Target Macs reinstalling over Thunderbolt Bridge / LAN will need to download macOS fresh from Apple's servers.")
        case .eraseOOBEPanics:
            Text("Permanently remove macOS kernel panic logs, ResetCounter, ProxiedDevice-Bridge, PanicReporter staging files, and DumpPanic breadcrumbs on \(draft.remoteSSHHost)\(oobeClearUnifiedLogs ? " — plus clear Unified Logs" : "")?")
        }
    }

    private var pinnedTabHeader: some View {
        HStack(spacing: 10) {
            Picker("M-Series Mode", selection: Binding(
                get: { mSeries.selectedTab },
                set: { mSeries.selectedTab = $0 }
            )) {
                Text("DFU Restore & Rescue").tag(AppleSiliconTab.dfuRestore)
                Text("Clean User Data (OOBE)").tag(AppleSiliconTab.oobeDataClear)
                Text("No-DFU Host OS Cache").tag(AppleSiliconTab.noDFUHostCache)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Apple Silicon Mode")

            if mSeries.hasAnyDeviceInIBootRecovery {
                StatusPill(text: "! iBoot Recovery", icon: "exclamationmark.triangle.fill", tint: .orange)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.regularMaterial)
    }

    private var mainScrollContent: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear.frame(height: 0).id("mSeriesTopAnchor")

                    if let msg = mSeries.statusMessage {
                        InlineNoticeBar(icon: "info.circle.fill", message: msg, tint: .blue) {
                            Button("Dismiss") { mSeries.statusMessage = nil }
                                .buttonStyle(.borderless)
                                .font(.caption)
                        }
                    }

                    switch mSeries.selectedTab {
                    case .dfuRestore:
                        dfuRestoreSection(scrollProxy: scrollProxy)
                    case .oobeDataClear:
                        oobeDataClearSection(scrollProxy: scrollProxy)
                    case .noDFUHostCache:
                        noDFUHostCacheSection
                    }
                }
                .padding(18)
            }
            .onChange(of: liveHeroScrollTrigger) { _, _ in
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("mSeriesLiveHeroAnchor", anchor: .top)
                }
            }
            .onChange(of: mSeries.isDownloadingIPSW) { _, isDownloading in
                if isDownloading {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        scrollProxy.scrollTo("mSeriesLiveHeroAnchor", anchor: .top)
                    }
                }
            }
        }
    }

    private var baseWorkbenchView: some View {
        VStack(spacing: 0) {
            pinnedTabHeader
            Divider()
            mainScrollContent
        }
        .navigationTitle("Apple Silicon (M-Series)")
        .toolbar {
            ToolbarItemGroup {
                if controller.auth.hasPermission(.settingsAndBenchConfig) {
                    Button {
                        controller.dryRunMode.toggle()
                    } label: {
                        Label(
                            controller.dryRunMode ? "Dry-Run: ON" : "Dry-Run: OFF",
                            systemImage: controller.dryRunMode ? "shield.checkered" : "shield.lefthalf.filled"
                        )
                    }
                    .tint(controller.dryRunMode ? .orange : .secondary)
                }

                Button {
                    Task { await mSeries.refreshAll(drivePath: controller.activeDrivePath) }
                } label: {
                    Label(mSeries.isScanningDevices ? "Scanning…" : "Refresh All", systemImage: "arrow.clockwise")
                }
                .disabled(mSeries.isScanningDevices)
            }
        }
        .sheet(isPresented: $showingSavedLogsSheet) {
            SavedJobLogsSheet(controller: controller)
        }
    }

    private var contentWithLifecycle: some View {
        baseWorkbenchView
            .onAppear {
                consumePendingBarcodeIfNeeded()
            }
            .onDisappear {
                oobeSSHPassword = "" // L-13: Clear plaintext SSH password when leaving view
            }
            .onChange(of: mSeries.selectedTab) { _, newTab in
                if newTab != .oobeDataClear {
                    oobeSSHPassword = "" // L-13: Clear plaintext SSH password on tab switch
                }
            }
            .onChange(of: controller.pendingBarcodeDispatch) { _, _ in
                consumePendingBarcodeIfNeeded()
            }
            .task {
                if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                    await mSeries.refreshAll(drivePath: controller.activeDrivePath)
                    if controller.auth.hasPermission(.backupAndImageLibrary) && mSeries.lastFirmwareCheck == nil {
                        await mSeries.checkForLatestMacOSFirmware(drivePath: controller.activeDrivePath)
                    }
                    if mSeries.hasAnyDeviceInIBootRecovery {
                        isRescueGuideExpanded = true
                    }
                }
            }
            .onChange(of: mSeries.devices) { _, newDevices in
                let validECIDs = Set(newDevices.map(\.ecid))
                draft.selectedECIDs = draft.selectedECIDs.intersection(validECIDs)
                if draft.selectedECIDs.isEmpty, newDevices.count == 1, let only = newDevices.first {
                    draft.selectedECIDs.insert(only.ecid)
                }
                if let focused = focusedBarcodeECID, !validECIDs.contains(focused) {
                    focusedBarcodeECID = nil
                }
                if let target = selectedExclamationTargetECID, !validECIDs.contains(target) {
                    selectedExclamationTargetECID = nil
                }
                if newDevices.contains(where: \.isStuckInIBootRecovery) {
                    isRescueGuideExpanded = true
                }
            }
    }

    private func consumePendingBarcodeIfNeeded() {
        guard let raw = controller.consumePendingBarcode(for: .appleSilicon) else { return }
        let normalized = SerialBarcodeNormalizer.normalize(raw)
        guard !normalized.isEmpty else { return }
        if let targetECID = activeBarcodeTargetECID {
            draft.perECIDSerialInputs[targetECID] = normalized
            let devName = mSeries.devices.first(where: { $0.ecid == targetECID })?.displayName ?? "ECID \(targetECID)"
            barcodePairBanner = "Paired Serial \(normalized) → \(devName)"
            if let nextUnpaired = selectedDevices.first(where: {
                $0.ecid != targetECID && (draft.perECIDSerialInputs[$0.ecid] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                focusedBarcodeECID = nextUnpaired.ecid
            } else {
                focusedBarcodeECID = targetECID
            }
        } else {
            barcodePairBanner = "Scanned Serial \(normalized) — connect a DFU/Recovery Mac to assign to a slot."
        }
    }

    private var restoreConfirmMessage: String {
        let names = selectedDevices.map { "\($0.displayName) (\($0.bootState.rawValue), ECID \($0.ecid))" }.joined(separator: "\n")
        let ipswDesc = selectedLocalIPSW?.fileName ?? "Latest Signed macOS IPSW from Apple"
        let etaNote = selectedLocalIPSW != nil
            ? "Typical duration: ~10–15 min (Local IPSW). Live progress tracks every Apple AMRestore step (DFU → ASR macOS Stream → Cryptex1 → RecoveryOS → Seal)."
            : "Typical duration: ~20–40 min (downloads ~15 GB from Apple before flashing). Live progress tracks every Apple AMRestore step."
        let recoveryWarning = selectedHasIBootRecovery
            ? "\n\n⚠️ WARNING: One or more selected Macs are in ! iBoot Recovery (Not True DFU). If Restore fails with Error 4042, use 'Put Mac into DFU (1-Click)' or Smart (!) Rescue first!"
            : ""
        let lowSpaceWarning: String = {
            guard let r = mSeries.readiness, !r.hasRecommendedHostFreeSpace else { return "" }
            let actionHint = controller.auth.hasPermission(.backupAndImageLibrary)
                ? "Free space or click 'Move Mac IPSW to Drive' first to avoid slowdowns or stalls."
                : "Free space on the Host Mac, select an available IPSW in Restore Images, or ask an operator with Backup & Image Library permission to import/move IPSWs to the bench drive."
            return "\n\n⚠️ LOW HOST SSD SPACE: Only \(r.formattedHostFreeSpace) free on this Host Mac (< 60 GB recommended). \(actionHint)"
        }()
        return "This will COMPLETELY ERASE all data and reflash firmware + clean macOS ('Hello' screen) on:\n\n\(names)\n\nImage: \(ipswDesc)\n\(etaNote)\(recoveryWarning)\(lowSpaceWarning)\n\nDo NOT unplug the USB-C cable during restore."
    }

    // MARK: - TAB 1: WITH DFU MODE

    private func dfuRestoreSection(scrollProxy: ScrollViewProxy) -> some View {
        let canViewConsole = controller.auth.hasPermission(.liveConsole)
        let shouldShowJobsCard = canViewConsole
            ? (!mSeries.jobs.isEmpty || mSeries.isPassiveForensicCaptureActive || !mSeries.passiveForensicLines.isEmpty)
            : mSeries.jobs.contains(where: { $0.diagnosis != nil })
        return VStack(alignment: .leading, spacing: 14) {
            hostReadinessCard
                .id("mSeriesLiveHeroAnchor")
            hostConflictGuardCard(scrollProxy: scrollProxy)
            if !completedSafeToUnplugJobs.isEmpty {
                ForEach(completedSafeToUnplugJobs.prefix(2)) { job in
                    mSeriesSafeToUnplugBanner(for: job)
                }
            }
            if !mSeries.jobs.isEmpty || mSeries.isDownloadingIPSW || mSeries.ipswDownloadResult != nil {
                mSeriesLiveProgressHero(scrollProxy: scrollProxy)
            }
            if !canViewConsole && mSeries.jobs.contains(where: { !$0.isRunning }) {
                HStack {
                    Spacer()
                    Button {
                        mSeries.clearFinishedJobs()
                    } label: {
                        Label("Clear Finished Jobs", systemImage: "trash")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
                }
            }
            connectedDevicesCard(scrollProxy: scrollProxy)
            smartExclamationRescueCard(scrollProxy: scrollProxy)
                .id("mSeriesSmartRescueAnchor")
            ipswSelectionAndActionCard
            vdmHardwareControlCard
            if shouldShowJobsCard {
                activeJobsAndConsoleCard
                    .id("mSeriesLiveConsoleAnchor")
            }
            iBootRecoveryAndDFURescueCard
            if controller.auth.hasPermission(.backupAndImageLibrary) {
                autoFirmwareEngineCard
                ipswLibraryAndDownloaderCard
            }
        }
    }

    private func resolvedPortLabel(for job: AppleSiliconJobState) -> String? {
        if let explicit = job.portLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let byECID = controller.displayPortLabel(forDiskOrECID: job.ecid), !byECID.isEmpty {
            return byECID
        }
        return nil
    }

    private func mSeriesSafeToUnplugBanner(for job: AppleSiliconJobState) -> some View {
        let pairedSerial = SerialBarcodeNormalizer.normalize(job.targetSerial ?? draft.perECIDSerialInputs[job.ecid] ?? "")
        let elapsed = OperationStageMapper.formatElapsed(startedAt: job.startedAt, completedAt: job.completedAt, now: Date()) ?? "done"
        let title = job.operation == .dfuRestore
            ? "SAFE TO UNPLUG — M-Series DFU Restore Complete"
            : "SAFE TO UNPLUG — M-Series DFU Revive Complete"

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                mSeriesSafeToUnplugInfo(job: job, title: title, pairedSerial: pairedSerial, elapsed: elapsed)
                Spacer(minLength: 8)
                mSeriesSafeToUnplugActions(job: job, pairedSerial: pairedSerial)
            }
            VStack(alignment: .leading, spacing: 10) {
                mSeriesSafeToUnplugInfo(job: job, title: title, pairedSerial: pairedSerial, elapsed: elapsed)
                HStack(spacing: 8) {
                    mSeriesSafeToUnplugActions(job: job, pairedSerial: pairedSerial)
                    Spacer()
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.14))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                .stroke(Color.green.opacity(0.65), lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
    }

    private func mSeriesSafeToUnplugInfo(job: AppleSiliconJobState, title: String, pairedSerial: String, elapsed: String) -> some View {
        let portLabel = resolvedPortLabel(for: job)
        return HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color.green)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.headline.bold())
                        .foregroundStyle(.green)
                    if let portLabel, !portLabel.isEmpty {
                        StatusPill(text: portLabel, icon: "cable.connector.horizontal", tint: .blue)
                    }
                    if job.isDryRun {
                        StatusPill(text: "DRY-RUN", tint: .orange)
                    }
                    if !pairedSerial.isEmpty {
                        StatusPill(text: "SN: \(pairedSerial)", icon: "barcode", tint: .teal)
                    }
                }
                Text("\(job.deviceLabel)\(portLabel.map { " • \($0)" } ?? "") • ECID \(job.ecid) • \(job.ipswName) • Elapsed \(elapsed)")
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
        }
    }

    @ViewBuilder
    private func mSeriesSafeToUnplugActions(job: AppleSiliconJobState, pairedSerial: String) -> some View {
        Button {
            printMSeriesQCLabel(for: job, serial: pairedSerial)
        } label: {
            Label(pairedSerial.isEmpty ? "Print QC QR Sticker" : "Print QR (\(pairedSerial))", systemImage: "qrcode")
        }
        .buttonStyle(BenchSecondaryButtonStyle(tint: .green, compact: true))

        Button {
            dismissedSafeToUnplugJobIDs.insert(job.id)
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss Safe to Unplug banner for \(job.deviceLabel)")
        .help("Dismiss banner")
    }

    private func printMSeriesQCLabel(for job: AppleSiliconJobState, serial: String) {
        let durationSec = max(1, Int((job.completedAt ?? Date()).timeIntervalSince(job.startedAt)))
        let opUser = controller.auth.currentUsername.isEmpty ? "tech" : controller.auth.currentUsername
        var noteParts = ["ECID=\(job.ecid)"]
        if let port = resolvedPortLabel(for: job), !port.isEmpty {
            noteParts.append("Port=\(port)")
        }
        noteParts.append("Operator=\(opUser)")
        let entry = AuditLogEntry(
            id: job.id,
            timestamp: ISO8601DateFormatter().string(from: job.completedAt ?? Date()),
            mode: job.operation.rawValue,
            serial: serial.isEmpty ? "ECID-\(job.ecid)" : serial,
            modelID: "AppleSilicon",
            modelName: job.deviceLabel,
            cpu: "Apple Silicon",
            ramGB: "",
            ssd: "Internal SSD",
            smart: "Verified",
            batteryCycles: "",
            image: job.ipswName,
            osLabel: job.operation == .dfuRestore ? "macOS DFU Restore" : "macOS DFU Revive",
            durationSeconds: durationSec,
            status: "SUCCESS",
            notes: noteParts.joined(separator: " | ")
        )
        _ = QCLabelGenerator.printThermalLabel(
            for: entry,
            preferredPrinterName: controller.completionWebhookConfig.preferredThermalPrinterName,
            silent: false
        )
    }

    private func mSeriesLiveProgressHero(scrollProxy: ScrollViewProxy) -> some View {
        var items: [OperationHeroItem] = []

        if mSeries.isDownloadingIPSW || mSeries.ipswDownloadResult != nil {
            let dlTitle = mSeries.ipswDownloadTitle.isEmpty ? "macOS IPSW Download" : mSeries.ipswDownloadTitle
            let dlSub = mSeries.isDownloadingIPSW
                ? (mSeries.ipswDownloadStep.isEmpty ? "Downloading signed macOS IPSW..." : mSeries.ipswDownloadStep)
                : (mSeries.ipswDownloadResult ?? "Completed")
            let dlStage = OperationStageMapper.ipswDownloadStageIndex(
                step: mSeries.ipswDownloadStep,
                progress: mSeries.ipswDownloadProgress,
                isRunning: mSeries.isDownloadingIPSW,
                didFail: mSeries.ipswDownloadDidFail
            )
            items.append(
                OperationHeroItem(
                    id: "mseries-ipsw-download",
                    title: dlTitle,
                    subtitle: dlSub,
                    progress: mSeries.isDownloadingIPSW ? mSeries.ipswDownloadProgress : (mSeries.ipswDownloadDidFail ? mSeries.ipswDownloadProgress : 1.0),
                    isRunning: mSeries.isDownloadingIPSW,
                    isDryRun: false,
                    didFail: mSeries.ipswDownloadDidFail,
                    startedAt: mSeries.ipswDownloadStartedAt,
                    completedAt: mSeries.ipswDownloadCompletedAt,
                    accentColor: .blue,
                    stages: OperationStageMapper.ipswDownloadStages,
                    activeStageIndex: dlStage,
                    onCancel: mSeries.isDownloadingIPSW ? { mSeries.cancelIPSWDownload() } : nil
                )
            )
        }

        let running = mSeries.jobs.filter(\.isRunning)
        let displayedJobs = running.isEmpty ? Array(mSeries.jobs.prefix(2)) : running
        for job in displayedJobs {
            let opTitle = job.operation == .dfuRestore ? "M-Series DFU Restore" : "M-Series DFU Revive"
            let stepLine = job.isRunning
                ? (job.currentStep.isEmpty ? "Working..." : job.currentStep)
                : (job.lastResultMessage ?? "Completed")
            let stages = OperationStageMapper.mSeriesDFUStages(operation: job.operation)
            let stageIdx = OperationStageMapper.mSeriesDFUStageIndex(
                operation: job.operation,
                step: job.currentStep,
                progress: job.progress,
                isRunning: job.isRunning,
                didFail: job.didFail
            )
            let portTag = resolvedPortLabel(for: job).map { " [\($0)]" } ?? ""
            let pairedSN = SerialBarcodeNormalizer.normalize(job.targetSerial ?? draft.perECIDSerialInputs[job.ecid] ?? "")
            items.append(
                OperationHeroItem(
                    id: job.id.uuidString,
                    title: "\(opTitle) -> \(job.deviceLabel)\(portTag)",
                    subtitle: stepLine,
                    progress: job.progress,
                    isRunning: job.isRunning,
                    isDryRun: job.isDryRun,
                    didFail: job.didFail,
                    isLikelyPostFlashSuccess: job.diagnosis?.isLikelyPostFlashSuccess == true,
                    startedAt: job.startedAt,
                    completedAt: job.completedAt,
                    accentColor: .indigo,
                    stages: stages,
                    activeStageIndex: stageIdx,
                    targetScreenHint: OperationStageMapper.mSeriesTargetScreenHint(
                        operation: job.operation,
                        stageIndex: stageIdx,
                        isRunning: job.isRunning,
                        didFail: job.didFail
                    ),
                    enableMSeriesWaitCoach: job.operation == .dfuRestore,
                    onCancel: job.isRunning ? {
                        if job.isDryRun {
                            mSeries.cancelJob(id: job.id)
                        } else {
                            activeAlert = .cancelJob(job)
                        }
                    } : nil,
                    onSelect: {
                        viewingPassiveForensicStream = false
                        mSeries.selectedJobID = job.id
                    },
                    onPrintQRSticker: (!job.isRunning && !job.didFail && !job.isDryRun) ? {
                        printMSeriesQCLabel(for: job, serial: pairedSN)
                    } : nil
                )
            )
        }

        return LiveOperationProgressHeroSection(
            runningTitle: "Live M-Series DFU Progress — Real-Time Apple AMRestore Telemetry",
            completedTitle: "Latest M-Series DFU Result",
            accentColor: .indigo,
            items: items,
            onViewConsole: (controller.auth.hasPermission(.liveConsole) && (!mSeries.jobs.isEmpty || mSeries.isPassiveForensicCaptureActive || !mSeries.passiveForensicLines.isEmpty)) ? {
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("mSeriesLiveConsoleAnchor", anchor: .top)
                }
            } : nil
        )
    }

    // MARK: - Built-In Auto-Firmware Engine Card (M-Series macOS IPSW)

    private var autoFirmwareEngineCard: some View {
        let canManageLibrary = controller.auth.hasPermission(.backupAndImageLibrary)
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Auto-Selected M-Series Firmware:")
                                .font(.subheadline.bold())
                            if let sel = selectedLocalIPSW {
                                Label("\(sel.displayLabel) (Auto-Selected)", systemImage: "checkmark.seal.fill")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.16))
                                    .foregroundStyle(.green)
                                    .clipShape(Capsule())
                            } else {
                                Label("Online Latest Signed macOS (Apple)", systemImage: "icloud.and.arrow.down")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.indigo.opacity(0.16))
                                    .foregroundStyle(.indigo)
                                    .clipShape(Capsule())
                            }
                        }

                        if let check = mSeries.lastFirmwareCheck {
                            HStack(spacing: 8) {
                                Text(check.statusSummary)
                                    .font(.caption)
                                    .foregroundStyle(check.updateAvailable ? .orange : .secondary)
                                Text("• Source: \(check.feedSourceLabel)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Checks official Apple MESU feed, downloads the latest signed UniversalMac IPSW to \(controller.activeDrivePath)/ipsw/, verifies SHA-1, and selects it automatically.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        Button {
                            Task { await mSeries.checkForLatestMacOSFirmware(drivePath: controller.activeDrivePath) }
                        } label: {
                            Label(mSeries.isCheckingFirmware ? "Checking..." : "Check Latest", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(mSeries.isCheckingFirmware || mSeries.isDownloadingIPSW)

                        Button {
                            Task { await mSeries.downloadLatestMacOSAndAutoSelect(drivePath: controller.activeDrivePath) }
                        } label: {
                            Label(
                                mSeries.isDownloadingIPSW
                                    ? "Downloading..."
                                    : (mSeries.lastFirmwareCheck?.updateAvailable == true || mSeries.localIPSWs.isEmpty
                                        ? "Download Latest & Auto-Select"
                                        : "Re-Verify Latest"),
                                systemImage: "arrow.down.circle.fill"
                            )
                        }
                        .buttonStyle(.bordered)
                        .tint(.indigo)
                        .disabled(!canManageLibrary || mSeries.isDownloadingIPSW || mSeries.isCheckingFirmware)
                        .help(canManageLibrary ? "Download and verify the latest signed Apple Silicon macOS IPSW." : "Requires Backup & Image Library permission.")
                    }
                }
            }
            .padding(6)
        } label: {
            Label("Built-In Auto-Firmware Engine (Apple Silicon macOS)", systemImage: "arrow.down.doc.fill")
                .font(.headline)
        }
    }

    // MARK: - Host Readiness Card

    private var hostReadinessHasIssues: Bool {
        guard let r = mSeries.readiness else { return false }
        let libraryCacheIssues = controller.auth.hasPermission(.backupAndImageLibrary) && r.configuratorCache.hasCachedFiles
        return !r.isCfgutilReady
            || (!mSeries.blockAppleConfiguratorGUI && r.appleConfiguratorAppRunning)
            || mSeries.hostConflictStatus.finderActiveRestoreLogPath != nil
            || !r.tssReachable
            || !r.hasRecommendedHostFreeSpace
            || libraryCacheIssues
    }

    private var dfuExecutionBlockReason: String? {
        guard !controller.dryRunMode else { return nil }
        if mSeries.readiness?.isCfgutilReady != true {
            return "Apple Configurator CLI (cfgutil) is missing — install Apple Configurator to enable DFU Restore & Revive."
        }
        if let activeLog = mSeries.hostConflictStatus.finderActiveRestoreLogPath {
            let name = URL(fileURLWithPath: activeLog).lastPathComponent
            return "Finder is actively restoring a Mac (\(name)) — wait for Finder to finish before starting DFU Restore."
        }
        if !mSeries.blockAppleConfiguratorGUI && (mSeries.readiness?.appleConfiguratorAppRunning == true || mSeries.hostConflictStatus.configuratorGUIRunning) {
            return "Apple Configurator GUI is open and locks USB DFU devices — quit Apple Configurator or enable Host Conflict Guard above before flashing."
        }
        if mSeries.readiness?.tssReachable == false {
            return "Apple TSS signing server (gs.apple.com) is unreachable — connect to the internet to sign macOS firmware."
        }
        return nil
    }

    private var hostReadinessCard: some View {
        let r = mSeries.readiness
        let canManageLibrary = controller.auth.hasPermission(.backupAndImageLibrary)
        let canManagePerms = controller.auth.hasPermission(.permissionsAndUpdates)
        let canRunDFU = controller.auth.hasPermission(.runRestore)
        return GroupBox {
            DisclosureGroup(isExpanded: $showHostReadinessDetails) {
                VStack(alignment: .leading, spacing: 10) {
                    Divider().padding(.vertical, 2)
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 195), spacing: 8, alignment: .leading)],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        statusPill(
                            ok: r?.isCfgutilReady ?? false,
                            okText: r?.cfgutilVersion ?? "cfgutil Ready",
                            badText: "Apple Configurator (cfgutil) Missing"
                        )
                        statusPill(
                            ok: !(r?.appleConfiguratorAppRunning ?? false),
                            okText: "Configurator GUI Closed",
                            badText: mSeries.blockAppleConfiguratorGUI ? "Configurator GUI Open (Auto-Quit)" : "Configurator GUI Running (Conflict!)"
                        )
                        statusPill(
                            ok: r?.tssReachable ?? false,
                            okText: "Apple TSS (gs.apple.com) Reachable",
                            badText: "Apple TSS Offline / Blocked"
                        )
                        statusPill(
                            ok: r?.hasRecommendedHostFreeSpace ?? true,
                            okText: "Host SSD Free: \(r?.formattedHostFreeSpace ?? "…") (≥ 60 GB)",
                            badText: "Low Host SSD: \(r?.formattedHostFreeSpace ?? "…") (< 60 GB!)"
                        )
                        statusPill(
                            ok: r?.isNativeVDMReady ?? false,
                            okText: "1-Click VDM Engine Ready",
                            badText: (r?.isAppleSiliconHost ?? false) ? "VDM Helper Missing" : "Intel Host (Manual DFU Only)"
                        )
                    }

                    if r?.isCfgutilReady == false {
                        InlineNoticeBar(
                            icon: "exclamationmark.triangle.fill",
                            message: "Install Apple Configurator (free from Apple) to enable automated ECID-targeted DFU Restore & Revive.",
                            tint: .orange
                        ) {
                            if canManagePerms {
                                Button("Open Mac App Store") {
                                    mSeries.openAppleConfiguratorInAppStore()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                    }

                    if r?.appleConfiguratorAppRunning == true {
                        InlineNoticeBar(
                            icon: "bolt.slash.fill",
                            message: mSeries.blockAppleConfiguratorGUI
                                ? "Apple Configurator GUI is open — Host Conflict Guard will auto-quit it on DFU start, or quit it now."
                                : "Apple Configurator GUI is open and can lock USB DFU devices (Error 21 / 4042). Quit it before restoring.",
                            tint: .orange
                        ) {
                            Button("Quit Apple Configurator") {
                                Task { await mSeries.quitAppleConfiguratorGUIAndRefresh() }
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: .orange, compact: true))
                            .disabled(!canRunDFU)
                        }
                    }

                    if let r, (!r.hasRecommendedHostFreeSpace || (canManageLibrary && r.configuratorCache.hasCachedFiles)) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: r.hasRecommendedHostFreeSpace ? "externaldrive.badge.timemachine" : "internaldrive.trianglebadge.exclamationmark")
                                    .foregroundStyle(r.hasRecommendedHostFreeSpace ? .indigo : .orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    if !r.hasRecommendedHostFreeSpace {
                                        Text("Low Host SSD Space: \(r.formattedHostFreeSpace) free (< 60 GB recommended for IPSW extraction).")
                                            .font(.caption.bold())
                                        if !canManageLibrary {
                                            Text("Select an available IPSW from Restore Images or ask an operator with Backup & Image Library permission to free Host cache space / import IPSWs to the bench drive.")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    if canManageLibrary && r.configuratorCache.hasCachedFiles {
                                        Text("Apple Configurator cache holds \(r.configuratorCache.formattedTotalSize) on Host SSD (\(r.configuratorCache.macIPSWCount) Mac IPSW). Moving to \(controller.activeDrivePath)/ipsw speeds restores and frees space.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            if canManageLibrary || canManagePerms {
                                FlowLayout(spacing: 8, lineSpacing: 6) {
                                    if canManageLibrary && r.configuratorCache.hasMacIPSWs {
                                        Button {
                                            Task { await mSeries.moveConfiguratorMacIPSWsToDrive(drivePath: controller.activeDrivePath) }
                                        } label: {
                                            Label("Move Mac IPSW to Drive", systemImage: "arrow.right.doc.on.clipboard")
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(.indigo)
                                        .controlSize(.small)
                                        .disabled(mSeries.isManagingConfiguratorCache || mSeries.hasRunningJob)
                                    }
                                    if canManageLibrary && r.configuratorCache.hasCachedFiles {
                                        Button {
                                            activeAlert = .clearConfiguratorCache
                                        } label: {
                                            Label("Clear Cache (\(r.configuratorCache.formattedTotalSize))", systemImage: "trash")
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(.orange)
                                        .controlSize(.small)
                                        .disabled(mSeries.isManagingConfiguratorCache || mSeries.hasRunningJob)
                                    }
                                    if canManagePerms {
                                        Button {
                                            mSeries.openPrivacyAndSecuritySettings()
                                        } label: {
                                            Label("Allow Accessories → Always", systemImage: "lock.shield")
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                        .padding(10)
                        .background((r.hasRecommendedHostFreeSpace ? Color.indigo : Color.orange).opacity(0.09))
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: hostReadinessHasIssues ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .foregroundStyle(hostReadinessHasIssues ? .orange : .green)
                    Text("Host Pre-Flight")
                        .font(.subheadline.weight(.semibold))
                    if hostReadinessHasIssues {
                        StatusPill(text: "Attention Required", tint: .orange)
                    } else {
                        StatusPill(
                            text: "Ready • \(r?.formattedHostFreeSpace ?? "…") free • VDM \((r?.isNativeVDMReady ?? false) ? "OK" : "Manual")",
                            tint: .green
                        )
                    }
                    StatusPill(text: "M1 – M4 ONLY", tint: .indigo)
                    Spacer()
                }
            }
            .padding(4)
        }
    }

    // MARK: - Capability A: Host Conflict Guard Checkboxes & Passive Capture Card

    private func hostConflictGuardCard(scrollProxy: ScrollViewProxy) -> some View {
        let status = mSeries.hostConflictStatus
        let canRunDFU = controller.auth.hasPermission(.runRestore)
        let canViewConsole = controller.auth.hasPermission(.liveConsole)
        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                FlowLayout(spacing: 12, lineSpacing: 6) {
                    Toggle("Block Apple Configurator GUI during DFU", isOn: Bindable(mSeries).blockAppleConfiguratorGUI)
                        .toggleStyle(.checkbox)
                        .font(.caption.weight(.medium))

                    Toggle("Guard against Finder DFU takeover (AMPDevicesAgent / devicesui)", isOn: Bindable(mSeries).guardFinderDFUTakeover)
                        .toggleStyle(.checkbox)
                        .font(.caption.weight(.medium))
                }

                FlowLayout(spacing: 6, lineSpacing: 6) {
                    if status.finderActiveRestoreLogPath != nil {
                        StatusPill(text: "Finder Active Restore Detected!", icon: "exclamationmark.octagon.fill", tint: .red)
                    }
                    if status.configuratorGUIRunning {
                        StatusPill(
                            text: mSeries.blockAppleConfiguratorGUI ? "Configurator GUI Open (Auto-Quit on Start)" : "Configurator GUI Open (Conflict!)",
                            icon: "exclamationmark.triangle.fill",
                            tint: .orange
                        )
                    }
                    if status.finderDevicesUIRunning {
                        StatusPill(text: "Finder devicesui Active", icon: "macwindow", tint: .orange)
                    }
                    if status.isFinderDiscoverySuspended {
                        StatusPill(text: "Finder Discovery Suspended (Guarded)", icon: "shield.checkered", tint: .indigo)
                    }
                    if !status.hasAnyConflict && !status.isFinderDiscoverySuspended {
                        StatusPill(text: "No Host Conflicts", icon: "checkmark.shield.fill", tint: .green)
                    }

                    Spacer(minLength: 4)

                    Button {
                        mSeries.refreshHostConflictStatus()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))

                    if status.isFinderDiscoverySuspended || status.hasAnyConflict {
                        Button {
                            mSeries.releaseFinderAndConfiguratorGuards()
                        } label: {
                            Label("Release / Restore Finder Agent", systemImage: "arrow.uturn.backward.circle")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                        .help("Restore suspended Finder AMPDeviceDiscoveryAgent and clear Host DFU guards.")
                    }

                    if canViewConsole {
                        Toggle(isOn: Binding(
                            get: { mSeries.isPassiveForensicCaptureActive },
                            set: { active in
                                if active {
                                    mSeries.startPassiveForensicCapture(drivePath: controller.activeDrivePath)
                                    useForensicConsoleStream = true
                                    viewingPassiveForensicStream = true
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        scrollProxy.scrollTo("mSeriesLiveConsoleAnchor", anchor: .top)
                                    }
                                } else {
                                    mSeries.stopPassiveForensicCapture()
                                }
                            }
                        )) {
                            Label(
                                mSeries.isPassiveForensicCaptureActive
                                    ? "Passive Capture ON (\(mSeries.passiveForensicLines.count))"
                                    : "Passive Forensic Capture (Finder)",
                                systemImage: mSeries.isPassiveForensicCaptureActive ? "record.circle.fill" : "waveform.path.ecg"
                            )
                            .font(.caption.weight(.semibold))
                        }
                        .toggleStyle(.button)
                        .controlSize(.small)
                        .tint(mSeries.isPassiveForensicCaptureActive ? .red : .indigo)
                        .disabled(!canRunDFU)
                        .help(
                            canRunDFU
                                ? "Capture unredacted millisecond Apple unified/USB logs even when restoring a Mac via Finder."
                                : "Requires Restore Execution permission to start passive forensic capture."
                        )
                    }
                }
            }
            .padding(4)
        } label: {
            HStack(spacing: 8) {
                Label("Host Conflict Guard (USB DFU Protection)", systemImage: "shield.lefthalf.filled")
                    .font(.subheadline.weight(.semibold))
                StatusPill(
                    text: status.summaryLabel,
                    tint: status.finderActiveRestoreLogPath != nil ? .red : (status.hasAnyConflict ? .orange : .green)
                )
            }
        }
    }

    // MARK: - 1-Click Put Mac into DFU & Restart Target Mac (Native VDM)

    private var vdmHardwareControlCard: some View {
        let canUseVDM = mSeries.readiness?.isNativeVDMReady ?? false
        let hasVDMPermission = controller.auth.hasPermission(.appleSiliconVDM)
        let canVDM = canUseVDM && hasVDMPermission
        let vdmDisabled = !canVDM || mSeries.isRunningVDMAction || mSeries.hasRunningJob
        let vdmHelp: String = {
            if !hasVDMPermission { return "Requires Apple Silicon 1-Click VDM permission." }
            if !canUseVDM { return "Requires an Apple Silicon Host Mac with the built-in VDM helper." }
            if mSeries.hasRunningJob { return "Cannot send USB-PD VDM trigger while a DFU job or download is running." }
            return "Send native AppleHPM USB-PD VDM trigger over the direct USB-C cable."
        }()
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    if !mSeries.usbCPorts.isEmpty {
                        Picker("Host USB-C Port", selection: Binding(
                            get: { mSeries.selectedVDMPortRID },
                            set: { mSeries.selectedVDMPortRID = $0 }
                        )) {
                            ForEach(mSeries.usbCPorts) { port in
                                Text(port.displayLabel).tag(port.rid)
                            }
                        }
                        .frame(maxWidth: 330)
                        .disabled(!hasVDMPermission || mSeries.isRunningVDMAction || mSeries.hasRunningJob)
                    } else {
                        Text(canUseVDM ? "Host USB-C Port: RID 0 (Default)" : "Intel Host Mac detected — 1-Click USB-PD VDM requires an Apple Silicon Host")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        Task { await mSeries.runVDMAction(.enterDFU) }
                    } label: {
                        if mSeries.isRunningVDMAction {
                            Label("Sending Signal…", systemImage: "bolt.circle")
                        } else {
                            Label("Put Mac into DFU (1-Click)", systemImage: "bolt.circle.fill")
                        }
                    }
                    .buttonStyle(BenchPrimaryButtonStyle(tint: .indigo))
                    .disabled(vdmDisabled)
                    .help(vdmHelp)

                    Button {
                        Task { await mSeries.runVDMAction(.rebootTarget) }
                    } label: {
                        Label("Restart Target Mac", systemImage: "restart.circle.fill")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .orange))
                    .disabled(vdmDisabled)
                    .help(vdmHelp)
                }

                if let banner = mSeries.vdmStatusBanner {
                    HStack(spacing: 8) {
                        if mSeries.isPollingPostVDM {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: mSeries.vdmStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(mSeries.vdmStatusIsError ? .orange : .green)
                        }
                        Text(banner)
                            .font(.caption)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Dismiss") {
                            mSeries.vdmStatusBanner = nil
                        }
                        .buttonStyle(.borderless)
                        .font(.caption2)
                    }
                    .padding(8)
                    .background((mSeries.vdmStatusIsError ? Color.orange : Color.green).opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Text("Requires a direct USB-C to USB-C cable (no hubs/docks) plugged into the Target Mac's exact Apple 120694 DFU port. Works with SIP enabled — triggers DFU or Restart even from macOS, Login Screen, or ! iBoot Recovery.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(4)
        } label: {
            HStack(spacing: 8) {
                Label("1-Click Target Mac DFU & Restart Control (Built-In AppleHPM VDM)", systemImage: "cable.connector.horizontal")
                    .font(.headline)
                pill("ZERO 3RD-PARTY TOOLS", color: .indigo)
            }
        }
    }

    // MARK: - Connected Apple Silicon Macs Card

    private func connectedDevicesCard(scrollProxy: ScrollViewProxy) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if let err = mSeries.lastScanError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if mSeries.ignoredNonMSeriesCount > 0 {
                    Label(
                        "Safety Filter active: Ignored \(mSeries.ignoredNonMSeriesCount) non-M-Series device(s) (Intel T2 / iPhone / iPad / Watch / TV).",
                        systemImage: "shield.lefthalf.filled"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                if let pairMsg = barcodePairBanner {
                    InlineNoticeBar(icon: "barcode.viewfinder", message: pairMsg, tint: .green) {
                        Button("Dismiss") { barcodePairBanner = nil }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }

                if mSeries.devices.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: "laptopcomputer.slash")
                                .foregroundStyle(.secondary)
                            Text("No Apple Silicon (M-Series) Macs detected in DFU or Recovery mode.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }

                        if let r = mSeries.readiness, (r.nativeUSBDFUCount > 0 || r.nativeUSBRecoveryCount > 0) {
                            Label(
                                "macOS USB Bus detected \(r.nativeUSBDFUCount) DFU / \(r.nativeUSBRecoveryCount) Recovery Apple device(s), but cfgutil did not enumerate an M-Series Mac yet. Click 'Allow' on any macOS accessory prompt or install Apple Configurator.",
                                systemImage: "exclamationmark.circle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                        } else {
                            Text("Connect a direct USB-C cable to the target Mac's DFU port and click 'Put Mac into DFU (1-Click)' above — or expand the DFU & ! Recovery Rescue Assistant below.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(mSeries.devices) { device in
                        deviceRow(device, scrollProxy: scrollProxy)
                        if device.id != mSeries.devices.last?.id {
                            Divider()
                        }
                    }
                }
            }
            .padding(4)
        } label: {
            HStack {
                Label("Connected Apple Silicon Macs (\(mSeries.devices.count))", systemImage: "laptopcomputer")
                    .font(.headline)
                Spacer()
                Button {
                    controller.isBarcodeScannerPresented = true
                } label: {
                    Label("Scan Serial (⌘B)", systemImage: "barcode.viewfinder")
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                .help("Pair a scanned Mac Serial barcode (auto-strips Apple 'S' prefix) to the targeted DFU device slot.")
                if mSeries.devices.count > 1 {
                    Button("Select All") {
                        draft.selectedECIDs = Set(mSeries.devices.map(\.ecid))
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))
                }
                Button {
                    Task { await mSeries.refreshDevicesAndReadiness() }
                } label: {
                    Label("Scan USB", systemImage: "magnifyingglass")
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))
                .disabled(mSeries.isScanningDevices)
            }
        }
    }

    private func deviceRow(_ device: AppleSiliconDevice, scrollProxy: ScrollViewProxy) -> some View {
        let isRunning = mSeries.runningDeviceECIDs.contains(ECIDNormalizer.canonicalKey(device.ecid))
        let isSelected = draft.selectedECIDs.contains(device.ecid)
        let isBarcodeTarget = (activeBarcodeTargetECID == device.ecid)
        let modelID = device.deviceType.isEmpty ? device.matchedModel?.modelIdentifier : device.deviceType
        let compat = selectedLocalIPSW?.supports(
            deviceType: modelID,
            cpid: device.usbCPID.isEmpty ? nil : device.usbCPID,
            bdid: device.usbBDID.isEmpty ? nil : device.usbBDID
        )

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                Toggle("", isOn: Binding(
                    get: { isSelected },
                    set: { checked in
                        if checked { draft.selectedECIDs.insert(device.ecid) }
                        else { draft.selectedECIDs.remove(device.ecid) }
                    }
                ))
                .labelsHidden()
                .accessibilityLabel("Select \(device.displayName)")
                .disabled(isRunning)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(device.displayName)
                            .font(.subheadline.bold())

                        if device.bootState == .dfu {
                            pill("TRUE DFU READY", color: .green)
                        } else if device.isStuckInIBootRecovery {
                            pill("! iBoot Recovery (Not True DFU)", color: .orange)
                        } else {
                            pill(device.bootState.rawValue.uppercased(), color: .blue)
                        }

                        if let compat {
                            pill(compat ? "IPSW Compatible" : "IPSW Model Mismatch", color: compat ? .green : .red)
                        }
                        if isRunning {
                            pill("RUNNING", color: .indigo)
                        }
                    }

                    Text(device.displaySubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if device.isStuckInIBootRecovery {
                        Text("⚠️ Stuck at '!' (support.apple.com/mac/restore). Use the Smart (!) Recovery Rescue card below or 'Put Mac into DFU (1-Click)' to enter True DFU.")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                Spacer()

                if device.isStuckInIBootRecovery {
                    Button {
                        selectedExclamationTargetECID = device.ecid
                        isRescueGuideExpanded = true
                        if let matched = device.matchedModel {
                            draft.guideModelID = matched.id
                        }
                        withAnimation(.easeInOut(duration: 0.25)) {
                            scrollProxy.scrollTo("mSeriesSmartRescueAnchor", anchor: .top)
                        }
                        Task {
                            await mSeries.analyzeExclamationRecoveryDevice(device, drivePath: controller.activeDrivePath)
                        }
                    } label: {
                        Label("Fix ! Recovery", systemImage: "wrench.and.screwdriver.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Text("Serial (QC):")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                TextField("Scan or type Serial (strips SC02… prefix)…", text: Binding(
                    get: { draft.perECIDSerialInputs[device.ecid] ?? "" },
                    set: { newVal in
                        let normalized = SerialBarcodeNormalizer.normalize(newVal)
                        let rawUpper = newVal.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                        if rawUpper != normalized, SerialBarcodeNormalizer.isPlausibleAppleSerial(normalized) {
                            draft.perECIDSerialInputs[device.ecid] = normalized
                        } else {
                            draft.perECIDSerialInputs[device.ecid] = newVal
                        }
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.caption.monospaced())
                .frame(maxWidth: 230)

                Button {
                    focusedBarcodeECID = device.ecid
                } label: {
                    Label(
                        isBarcodeTarget ? "⌘B Scan Target" : "Target for ⌘B",
                        systemImage: isBarcodeTarget ? "barcode.viewfinder" : "scope"
                    )
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: isBarcodeTarget ? .indigo : .secondary, compact: true))
                .help("Route the next ⌘B barcode scan to this Apple Silicon Mac slot.")

                Spacer()
            }
            .padding(.leading, 28)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Capability B: Smart (!) Exclamation-Mark Recovery Rescue Card

    private var exclamationRescueTargetDevice: AppleSiliconDevice? {
        if mSeries.isRunningExclamationRescue, let active = mSeries.exclamationRescueDevice {
            return active
        }
        if let pickedECID = selectedExclamationTargetECID,
           let matched = mSeries.devices.first(where: { ECIDNormalizer.matches($0.ecid, pickedECID) }) {
            return matched
        }
        if let selectedRecovery = selectedDevices.first(where: \.isStuckInIBootRecovery) {
            return selectedRecovery
        }
        if let anyRecovery = mSeries.devices.first(where: \.isStuckInIBootRecovery) {
            return anyRecovery
        }
        if let analyzed = mSeries.exclamationRescueDevice,
           let stillConnected = mSeries.devices.first(where: { ECIDNormalizer.matches($0.ecid, analyzed.ecid) }) {
            return stillConnected
        }
        return selectedDevices.first ?? mSeries.devices.first
    }

    private func smartExclamationRescueCard(scrollProxy: ScrollViewProxy) -> some View {
        let hasRecovery = mSeries.hasAnyDeviceInIBootRecovery
        let targetDevice = exclamationRescueTargetDevice
        let isHighlighted = hasRecovery || mSeries.isRunningExclamationRescue || mSeries.exclamationRescueStage == .hardwareFaultSuspected
        let canRunDFU = controller.auth.hasPermission(.runRestore)
        let canManageLibrary = controller.auth.hasPermission(.backupAndImageLibrary)
        let accentTint: Color = {
            switch mSeries.exclamationRescueStage {
            case .recovered: return .green
            case .hardwareFaultSuspected, .failed: return .red
            default: return hasRecovery ? .orange : .indigo
            }
        }()

        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if hasRecovery && mSeries.devices.isEmpty,
                   let usbRecCount = mSeries.readiness?.nativeUSBRecoveryCount, usbRecCount > 0 {
                    InlineNoticeBar(
                        icon: "exclamationmark.triangle.fill",
                        message: "Detected \(usbRecCount) Apple device(s) in (!) iBoot Recovery on the native USB bus, waiting for cfgutil enumeration. Approve 'Allow accessory to connect?' if prompted, click Scan USB, or use 1-Click VDM DFU.",
                        tint: .orange
                    )
                }

                if mSeries.devices.count > 1 {
                    HStack(spacing: 8) {
                        Text("Rescue Target Mac:")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Picker("Rescue Target", selection: Binding(
                            get: { targetDevice?.ecid ?? "" },
                            set: { selectedExclamationTargetECID = $0 }
                        )) {
                            ForEach(mSeries.devices) { dev in
                                Text("\(dev.displayName) (\(dev.bootState.rawValue) • ECID \(dev.ecid))").tag(dev.ecid)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 380)
                        .disabled(mSeries.isRunningExclamationRescue)
                    }
                }

                if let dev = targetDevice {
                    exclamationRescueHardwareSummary(dev)
                } else {
                    Text("Connect an Apple Silicon Mac stuck at (!) (support.apple.com/mac/restore) or in True DFU to run automated Hardware Probe → Force True DFU → Matched IPSW → Guided Rescue → Post-Flash Verification.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let hostOSWarn = mSeries.exclamationRescueHostOSWarning, !hostOSWarn.isEmpty {
                    InlineNoticeBar(
                        icon: "laptopcomputer.trianglebadge.exclamationmark",
                        message: hostOSWarn,
                        tint: .orange
                    )
                }

                exclamationRescueIPSWMatchRow(canManageLibrary: canManageLibrary)

                FlowLayout(spacing: 10, lineSpacing: 8) {
                    Picker("Rescue Strategy", selection: Bindable(mSeries).exclamationRescueStrategy) {
                        ForEach(ExclamationRescueStrategy.allCases) { strategy in
                            Text(strategy.rawValue).tag(strategy)
                        }
                    }
                    .frame(minWidth: 260, maxWidth: 380)
                    .disabled(mSeries.isRunningExclamationRescue)

                    Button {
                        if let dev = targetDevice {
                            Task {
                                await mSeries.analyzeExclamationRecoveryDevice(dev, drivePath: controller.activeDrivePath)
                            }
                        }
                    } label: {
                        Label("Analyze Connected Mac", systemImage: "magnifyingglass.circle.fill")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                    .disabled(targetDevice == nil || mSeries.isRunningExclamationRescue)

                    if mSeries.isRunningExclamationRescue {
                        Button(role: .destructive) {
                            mSeries.cancelExclamationMarkRescue()
                        } label: {
                            Label("Cancel Rescue", systemImage: "stop.circle.fill")
                        }
                        .buttonStyle(BenchPrimaryButtonStyle(tint: .red, compact: true))
                    } else {
                        Button {
                            if let dev = targetDevice {
                                liveHeroScrollTrigger += 1
                                Task {
                                    await mSeries.startExclamationMarkRescue(
                                        device: dev,
                                        strategy: mSeries.exclamationRescueStrategy,
                                        drivePath: controller.activeDrivePath,
                                        dryRun: controller.dryRunMode,
                                        onAuditUpdated: { await controller.refreshAuditLogs() }
                                    )
                                }
                            }
                        } label: {
                            Label(
                                controller.dryRunMode ? "Dry-Run Guided (!) Rescue" : "Start Guided (!) Rescue",
                                systemImage: "wand.and.stars.inverse"
                            )
                        }
                        .buttonStyle(BenchPrimaryButtonStyle(tint: hasRecovery ? .orange : .indigo, compact: true))
                        .disabled(!canRunDFU || targetDevice == nil || mSeries.hasRunningJob || dfuExecutionBlockReason != nil)
                        .help(
                            !canRunDFU
                                ? "Restore execution permission is not enabled for your account."
                                : (dfuExecutionBlockReason ?? "Automatically probe CPID/BDID, force True DFU via VDM, match/download signed IPSW, flash, and verify post-flash exit from (!) Recovery.")
                        )
                    }
                }

                // Live stage status bar & final verdicts
                if mSeries.exclamationRescueStage != .idle || !mSeries.exclamationRescueMessage.isEmpty {
                    exclamationRescueStageAndVerdictView(targetDevice: targetDevice, scrollProxy: scrollProxy)
                }
            }
            .padding(6)
        } label: {
            FlowLayout(spacing: 8, lineSpacing: 4) {
                Label("Smart (!) Exclamation-Mark Recovery Rescue", systemImage: "exclamationmark.shield.fill")
                    .font(.headline)
                    .foregroundStyle(isHighlighted ? accentTint : .primary)
                if hasRecovery {
                    StatusPill(text: "(!) RECOVERY DETECTED", icon: "exclamationmark.triangle.fill", tint: .orange)
                }
                if mSeries.exclamationRescueStage != .idle {
                    exclamationRescueStagePill(mSeries.exclamationRescueStage)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .stroke(isHighlighted ? accentTint.opacity(0.60) : Color.clear, lineWidth: isHighlighted ? 1.5 : 0)
        )
        .background(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .fill(isHighlighted ? accentTint.opacity(0.05) : Color.clear)
        )
    }

    private func exclamationRescueHardwareSummary(_ dev: AppleSiliconDevice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 6, lineSpacing: 6) {
                StatusPill(
                    text: dev.displayName,
                    icon: "laptopcomputer",
                    tint: dev.isStuckInIBootRecovery ? .orange : .indigo
                )
                StatusPill(
                    text: dev.isStuckInIBootRecovery ? "! iBoot Recovery" : dev.bootState.rawValue,
                    icon: dev.isStuckInIBootRecovery ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                    tint: dev.isStuckInIBootRecovery ? .orange : .green
                )
                if !dev.deviceType.isEmpty {
                    StatusPill(text: "Model: \(dev.deviceType)", tint: .secondary)
                }
                StatusPill(text: "ECID: \(dev.ecid)", tint: .secondary)
                StatusPill(text: "CPID: \(dev.usbCPID.isEmpty ? "Probing…" : dev.usbCPID)", tint: .teal)
                if !dev.usbBDID.isEmpty {
                    StatusPill(text: "BDID: \(dev.usbBDID)", tint: .teal)
                }
                if !dev.usbProductID.isEmpty {
                    StatusPill(text: "USB PID: \(dev.usbProductID)", tint: .secondary)
                }
            }

            if let dfuPort = dev.matchedModel?.dfuPortLocation, !dfuPort.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "cable.connector.horizontal")
                        .font(.caption)
                        .foregroundStyle(.indigo)
                    Text("Exact Apple 120694 DFU Port: \(dfuPort)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
    }

    @ViewBuilder
    private func exclamationRescueIPSWMatchRow(canManageLibrary: Bool) -> some View {
        if let local = mSeries.exclamationRescueMatchedIPSW {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Matched Local IPSW Ready: \(local.displayLabel)")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                    Text("\(local.fileName) • \(local.formattedSize) • BuildManifest CPID/BDID Verified")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if mSeries.selectedIPSWID != local.id {
                    Button("Select IPSW") {
                        mSeries.selectedIPSWID = local.id
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .green, compact: true))
                }
            }
            .padding(8)
            .background(Color.green.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        } else if let remote = mSeries.exclamationRescueRecommendedRemoteIPSW {
            HStack(spacing: 8) {
                Image(systemName: "icloud.and.arrow.down.fill")
                    .foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Recommended Signed Apple IPSW: \(remote.displayLabel)")
                        .font(.caption.bold())
                        .foregroundStyle(.indigo)
                    Text("\(remote.fileName) • SHA-1 verified official Apple feed")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if canManageLibrary {
                    Button {
                        Task {
                            await mSeries.downloadOfficialIPSW(entry: remote, toDrive: controller.activeDrivePath)
                            if let dev = exclamationRescueTargetDevice {
                                await mSeries.analyzeExclamationRecoveryDevice(dev, drivePath: controller.activeDrivePath)
                            }
                        }
                    } label: {
                        Label(
                            mSeries.isDownloadingIPSW ? "Downloading…" : "Download Matched IPSW",
                            systemImage: "arrow.down.circle.fill"
                        )
                    }
                    .buttonStyle(BenchPrimaryButtonStyle(tint: .indigo, compact: true))
                    .disabled(mSeries.isDownloadingIPSW || mSeries.isRunningExclamationRescue)
                }
            }
            .padding(8)
            .background(Color.indigo.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        }
    }

    @ViewBuilder
    private func exclamationRescueStageAndVerdictView(
        targetDevice: AppleSiliconDevice?,
        scrollProxy: ScrollViewProxy
    ) -> some View {
        let stage = mSeries.exclamationRescueStage
        switch stage {
        case .recovered:
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text("RECOVERED — Target Exited (!) iBoot Recovery")
                        .font(.subheadline.bold())
                        .foregroundStyle(.green)
                    Text(mSeries.exclamationRescueMessage)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
                Spacer()
            }
            .padding(10)
            .background(Color.green.opacity(0.12))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                    .stroke(Color.green.opacity(0.45), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))

        case .hardwareFaultSuspected:
            let relatedJob: AppleSiliconJobState? = {
                if let dev = targetDevice ?? mSeries.exclamationRescueDevice {
                    return mSeries.jobs.first(where: { ECIDNormalizer.matches($0.ecid, dev.ecid) })
                }
                return mSeries.jobs.first
            }()
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "xmark.octagon.fill")
                        .font(.title3)
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        FlowLayout(spacing: 6, lineSpacing: 4) {
                            Text("HARDWARE FAULT SUSPECTED")
                                .font(.subheadline.bold())
                                .foregroundStyle(.red)
                            if let cat = relatedJob?.diagnosis?.category {
                                StatusPill(text: cat.rawValue, icon: faultCategoryIcon(cat), tint: .red)
                            }
                        }
                        Text(mSeries.exclamationRescueMessage)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                }

                if let diag = relatedJob?.diagnosis {
                    Text("\(diag.code) — \(diag.title)")
                        .font(.caption.bold())
                        .foregroundStyle(.red)
                    ForEach(Array(diag.recommendedSteps.enumerated()), id: \.offset) { idx, step in
                        Text("\(idx + 1). \(step)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !diag.matchedEvidenceLines.isEmpty {
                        DisclosureGroup(
                            "Forensic Millisecond Evidence (\(diag.matchedEvidenceLines.count) line\(diag.matchedEvidenceLines.count == 1 ? "" : "s"))",
                            isExpanded: $showRescueFaultEvidence
                        ) {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(diag.matchedEvidenceLines.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(ConsoleFormatting.lineColor(for: line, darkTheme: false))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .padding(8)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                            .padding(.top, 4)
                        }
                        .font(.caption.weight(.semibold))
                    }
                }

                FlowLayout(spacing: 8, lineSpacing: 6) {
                    if let logPath = relatedJob?.forensicLogPath, !logPath.isEmpty {
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
                        } label: {
                            Label("Open .forensic.log", systemImage: "doc.text.magnifyingglass")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .red, compact: true))
                    }
                    if controller.auth.hasPermission(.liveConsole), let job = relatedJob {
                        Button {
                            viewingPassiveForensicStream = false
                            mSeries.selectedJobID = job.id
                            useForensicConsoleStream = true
                            forensicFilterMode = .errorsAndFaults
                            withAnimation(.easeInOut(duration: 0.25)) {
                                scrollProxy.scrollTo("mSeriesLiveConsoleAnchor", anchor: .top)
                            }
                        } label: {
                            Label("Inspect Forensic Console", systemImage: "terminal")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                    }
                }
            }
            .padding(10)
            .background(Color.red.opacity(0.10))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                    .stroke(Color.red.opacity(0.50), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))

        case .failed:
            InlineNoticeBar(
                icon: "exclamationmark.triangle.fill",
                message: mSeries.exclamationRescueMessage.isEmpty ? "Smart (!) Rescue failed." : mSeries.exclamationRescueMessage,
                tone: .error
            )

        default:
            HStack(spacing: 8) {
                if mSeries.isRunningExclamationRescue {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.indigo)
                }
                Text(mSeries.exclamationRescueMessage.isEmpty ? stage.rawValue : mSeries.exclamationRescueMessage)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                Spacer()
            }
            .padding(8)
            .background(Color.indigo.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        }
    }

    private func exclamationRescueStagePill(_ stage: ExclamationRescueStage) -> some View {
        let (icon, tint): (String, Color) = {
            switch stage {
            case .idle: return ("circle", .secondary)
            case .probingHardware: return ("cpu", .indigo)
            case .forcingTrueDFU: return ("bolt.circle.fill", .orange)
            case .resolvingMatchedIPSW: return ("doc.zipper", .indigo)
            case .runningRevive: return ("wand.and.stars", .indigo)
            case .runningCleanRestore: return ("arrow.triangle.2.circlepath", .orange)
            case .verifyingPostFlash: return ("checkmark.shield", .teal)
            case .recovered: return ("checkmark.seal.fill", .green)
            case .hardwareFaultSuspected: return ("xmark.octagon.fill", .red)
            case .failed: return ("exclamationmark.triangle.fill", .red)
            }
        }()
        return StatusPill(text: stage.rawValue, icon: icon, tint: tint)
    }

    // MARK: - 4-Layer ! iBoot Recovery Rescue & Interactive 10s DFU Countdown Card

    private var iBootRecoveryAndDFURescueCard: some View {
        let hasRecovery = mSeries.hasAnyDeviceInIBootRecovery
        let hasVDMPermission = controller.auth.hasPermission(.appleSiliconVDM)
        let canUseVDM = (mSeries.readiness?.isNativeVDMReady ?? false) && hasVDMPermission
        return GroupBox {
            DisclosureGroup(isExpanded: $isRescueGuideExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                    if hasRecovery {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.title3)
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Mac Detected in ! iBoot Recovery Mode (Not True DFU)")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.orange)
                                Text("The exclamation mark (!) screen means macOS failed to boot or the DFU key combo was released too early. True DFU has a 100% BLACK screen.")
                                    .font(.caption)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    // Method A: Fastest 1-Click VDM Force DFU
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Method A (Fastest — Zero Keys): Force True DFU via USB-C Cable")
                                .font(.subheadline.bold())
                            Text("Sends Apple's hardware USB-PD DFU trigger straight over the cable to kick a ! Recovery Mac directly into True DFU.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await mSeries.runVDMAction(.enterDFU) }
                        } label: {
                            Label("Force True DFU via Cable", systemImage: "bolt.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.indigo)
                        .disabled(!canUseVDM || mSeries.isRunningVDMAction || mSeries.hasRunningJob)
                        .help(hasVDMPermission ? "Send USB-PD VDM Force-DFU signal over the direct USB-C cable." : "Requires Apple Silicon 1-Click VDM permission.")
                    }
                    .padding(10)
                    .background(Color.indigo.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    Divider()

                    // Method B: Exact Apple 120694 Port Finder + Interactive 10s Countdown Ring
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Method B (Keyboard Fallback): Exact Apple 120694 DFU Port + Interactive 10-Second Countdown")
                            .font(.subheadline.bold())

                        HStack(spacing: 10) {
                            TextField("Search M1–M4 model (e.g. M4 Air, Mac16,1, M1 Pro, Mac mini)...", text: $guideSearchText)
                                .textFieldStyle(.roundedBorder)

                            Picker("Model", selection: Binding(
                                get: { effectiveGuideModelID },
                                set: { draft.guideModelID = $0 }
                            )) {
                                ForEach(filteredGuideModels) { model in
                                    Text("\(model.marketingName) (\(model.modelIdentifier))").tag(model.id)
                                }
                            }
                            .frame(maxWidth: 340)
                        }

                        if let model = activeGuideModel {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    pill(model.chipFamily, color: .indigo)
                                    pill(model.modelIdentifier, color: .secondary)
                                    pill(model.isLaptop ? "Laptop" : "Desktop", color: .blue)
                                    pill("Apple 120694 Verified", color: .green)
                                }
                                HStack(alignment: .top, spacing: 6) {
                                    Text("Exact DFU Port:")
                                        .font(.caption.bold())
                                    Text(model.dfuPortLocation)
                                        .font(.caption.bold())
                                        .foregroundStyle(.indigo)
                                        .textSelection(.enabled)
                                }
                                Text("Step 0 (if stuck at !): Hold Power button for 10 seconds until the Mac is 100% powered off.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(model.dfuEntrySteps)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }

                        // Visual 10-Second Countdown Ring + Auto-Poll
                        HStack(spacing: 16) {
                            countdownBadge

                            VStack(alignment: .leading, spacing: 4) {
                                switch mSeries.dfuCountdownPhase {
                                case .idle:
                                    Text("Interactive 10-Second DFU Key Timer")
                                        .font(.subheadline.bold())
                                    Text("Tap Power once on the target Mac, click Start 10s Timer, and immediately hold Power + Left ⌃ + Left ⌥ + Right ⇧.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                case .holdAllFourKeys:
                                    Text("HOLD ALL 4 KEYS NOW (\(mSeries.dfuCountdownSeconds)s left)")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.indigo)
                                    Text("Keep holding: Power + Left Control (⌃) + Left Option (⌥) + Right Shift (⇧) — do NOT release yet!")
                                        .font(.caption)
                                case .releaseThreeKeepPower:
                                    Text("RELEASE THE 3 KEYBOARD KEYS NOW — KEEP HOLDING POWER!")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.orange)
                                    Text("Auto-scanning USB every 2 seconds until screen stays black & TRUE DFU READY appears...")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                case .detectedTrueDFU:
                                    Text("TRUE DFU READY — Release Power Button Now!")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.green)
                                    Text("Target Apple Silicon Mac is in True DFU mode and ready for IPSW Restore.")
                                        .font(.caption)
                                }
                            }

                            Spacer()

                            if mSeries.dfuCountdownPhase == .idle || mSeries.dfuCountdownPhase == .detectedTrueDFU {
                                Button {
                                    mSeries.startDFUCountdownRescue()
                                } label: {
                                    Label("Start 10s Timer", systemImage: "timer")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.indigo)
                            } else {
                                Button("Stop Timer") {
                                    mSeries.stopDFUCountdownRescue()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(10)
                        .background(Color.indigo.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 8) {
                    Label("DFU Entry & ! iBoot Recovery Rescue Assistant (47 M1–M4 Models — Apple 120694)", systemImage: "lifepreserver.fill")
                        .font(.headline)
                    if hasRecovery {
                        pill("ACTION RECOMMENDED", color: .orange)
                    }
                }
            }
            .padding(4)
        }
    }

    private var countdownBadge: some View {
        let ringProgress: Double = {
            switch mSeries.dfuCountdownPhase {
            case .idle: return 0
            case .holdAllFourKeys: return Double(10 - mSeries.dfuCountdownSeconds) / 10.0
            case .releaseThreeKeepPower, .detectedTrueDFU: return 1.0
            }
        }()
        let ringColor: Color = {
            switch mSeries.dfuCountdownPhase {
            case .idle: return .secondary
            case .holdAllFourKeys: return .indigo
            case .releaseThreeKeepPower: return .orange
            case .detectedTrueDFU: return .green
            }
        }()

        return ZStack {
            Circle()
                .stroke(ringColor.opacity(0.2), lineWidth: 5)
            Circle()
                .trim(from: 0, to: ringProgress)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.35), value: ringProgress)

            switch mSeries.dfuCountdownPhase {
            case .idle:
                Text("10s")
                    .font(.system(.caption, design: .monospaced).bold())
            case .holdAllFourKeys:
                Text("\(mSeries.dfuCountdownSeconds)")
                    .font(.system(.title3, design: .monospaced).bold())
                    .foregroundStyle(.indigo)
            case .releaseThreeKeepPower:
                Image(systemName: "power")
                    .font(.headline)
                    .foregroundStyle(.orange)
            case .detectedTrueDFU:
                Image(systemName: "checkmark")
                    .font(.headline.bold())
                    .foregroundStyle(.green)
            }
        }
        .frame(width: 48, height: 48)
    }

    // MARK: - IPSW Selection & Restore/Revive Action Bar

    private var ipswSelectionAndActionCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Restore Image (.ipsw):")
                        .font(.subheadline.bold())

                    Picker("IPSW Source", selection: Binding(
                        get: { mSeries.selectedIPSWID },
                        set: { mSeries.selectedIPSWID = $0 }
                    )) {
                        Text("Apple Latest Signed macOS (Auto-Download via cfgutil)").tag(AppleSiliconController.appleLatestIPSWToken)
                        ForEach(mSeries.localIPSWs) { ipsw in
                            Text("\(ipsw.displayLabel) — \(ipsw.formattedSize) [\(ipsw.fileName)]").tag(ipsw.id)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Apple Silicon IPSW Restore Image")

                    Text(selectedLocalIPSW != nil ? "~10–15 min • Local IPSW" : "~20–40 min • Apple Download")
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.indigo.opacity(0.14))
                        .foregroundStyle(.indigo)
                        .clipShape(Capsule())

                    Button {
                        Task { await mSeries.refreshLocalIPSWs(drivePath: controller.activeDrivePath) }
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
                    .disabled(mSeries.isScanningIPSWs || mSeries.isDownloadingIPSW)

                    if !controller.auth.hasPermission(.backupAndImageLibrary) && controller.auth.hasPermission(.restoreImages) {
                        Button {
                            controller.selectedSection = .restoreImages
                        } label: {
                            Label("All Restore Images", systemImage: "opticaldiscdrive.fill")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .teal, compact: true))
                    }
                }

                // H-27: Never expose "Download Official macOS IPSW" without `.backupAndImageLibrary` permission.
                if !controller.auth.hasPermission(.backupAndImageLibrary) && mSeries.localIPSWs.isEmpty {
                    InlineNoticeBar(
                        icon: "icloud.and.arrow.down",
                        message: "No local M-Series UniversalMac IPSW cached on the bench drive. You can restore via Apple Online Auto-Download above, or ask an operator with Backup & Image Library permission to cache the latest signed IPSW (~15 GB).",
                        tint: .indigo
                    )
                }

                if selectedHasIPSWMismatch {
                    Label(
                        "Selected local IPSW does not list one or more selected M-Series models in BuildManifest.plist. Pick a newer UniversalMac IPSW or switch to 'Apple Latest Signed macOS' before restoring.",
                        systemImage: "xmark.octagon.fill"
                    )
                    .font(.caption.bold())
                    .foregroundStyle(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                if let blockReason = dfuExecutionBlockReason {
                    InlineNoticeBar(
                        icon: "exclamationmark.triangle.fill",
                        message: blockReason,
                        tone: .warning,
                        trailing: {
                            if mSeries.readiness?.appleConfiguratorAppRunning == true || mSeries.hostConflictStatus.configuratorGUIRunning {
                                Button("Quit Configurator GUI") {
                                    Task { await mSeries.quitAppleConfiguratorGUIAndRefresh() }
                                }
                                .buttonStyle(BenchPrimaryButtonStyle(tint: .orange, compact: true))
                                .disabled(!controller.auth.hasPermission(.runRestore))
                            }
                        }
                    )
                }

                let canRunDFU = controller.auth.hasPermission(.runRestore)
                HStack(spacing: 10) {
                    Button {
                        activeAlert = .confirmRestore
                    } label: {
                        Label(
                            controller.dryRunMode ? "Dry-Run DFU Restore" : "DFU Restore (Erase Data + Clean OS → 'Hello')",
                            systemImage: "arrow.triangle.2.circlepath.circle.fill"
                        )
                    }
                    .buttonStyle(BenchPrimaryButtonStyle(tint: controller.dryRunMode ? .orange : .red))
                    .disabled(!canRunDFU || selectedDevices.isEmpty || selectedHasIPSWMismatch || dfuExecutionBlockReason != nil)
                    .help(!canRunDFU ? "Restore execution permission is not enabled for your account." : (dfuExecutionBlockReason ?? "Erase all data and install clean macOS to the 'Hello' screen."))

                    Button {
                        activeAlert = .confirmRevive
                    } label: {
                        Label(
                            controller.dryRunMode ? "Dry-Run DFU Revive" : "DFU Revive (Keep Data)",
                            systemImage: "wand.and.stars"
                        )
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo))
                    .disabled(!canRunDFU || selectedDevices.isEmpty || selectedHasIPSWMismatch || dfuExecutionBlockReason != nil)
                    .help(!canRunDFU ? "Restore execution permission is not enabled for your account." : (dfuExecutionBlockReason ?? "Repair Apple Silicon firmware and RecoveryOS without erasing user data."))

                    Spacer()

                    if !mSeries.runningJobs.isEmpty {
                        Button("Cancel All", role: .destructive) {
                            if mSeries.runningJobs.allSatisfy(\.isDryRun) {
                                mSeries.cancelAllActive()
                            } else {
                                activeAlert = .cancelAllJobs
                            }
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .red, compact: true))
                    }
                }

                Label(
                    "Panic Log Behavior: DFU Restore wipes the internal SSD and all kernel panic history. DFU Revive preserves existing macOS disk panic logs (run OOBE Reset or Erase Panic Logs after boot if needed).",
                    systemImage: "waveform.path.ecg"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(4)
        } label: {
            Label("Execute DFU Restore / Revive (Parallel Multi-Mac ECID Queue)", systemImage: "bolt.horizontal.circle.fill")
                .font(.headline)
        }
    }

    // MARK: - Active Jobs, Dual-Mode Millisecond Forensic Console & Deep Fault Diagnosis Card

    private var activeJobsAndConsoleCard: some View {
        let canViewConsole = controller.auth.hasPermission(.liveConsole)
        let canRunDFU = controller.auth.hasPermission(.runRestore)
        let activeJob = mSeries.selectedJob ?? mSeries.jobs.first(where: { $0.diagnosis != nil })
        let showPassiveOnly = canViewConsole && (viewingPassiveForensicStream || activeJob == nil) && (mSeries.isPassiveForensicCaptureActive || !mSeries.passiveForensicLines.isEmpty)

        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if canViewConsole {
                    if !mSeries.jobs.isEmpty {
                        ForEach(mSeries.jobs) { job in
                            let isSelected = !showPassiveOnly && (mSeries.selectedJobID == job.id || (mSeries.selectedJobID == nil && job.id == activeJob?.id))
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(job.deviceLabel)
                                            .font(.subheadline.bold())
                                        if let port = resolvedPortLabel(for: job), !port.isEmpty {
                                            pill(port, color: .teal)
                                        }
                                        pill(job.operation == .dfuRestore ? "RESTORE" : "REVIVE", color: job.operation == .dfuRestore ? .red : .indigo)
                                        if job.isDryRun { pill("DRY-RUN", color: .secondary) }
                                        if job.didFail {
                                            if job.diagnosis?.isLikelyPostFlashSuccess == true {
                                                pill("CHECK TARGET SCREEN", color: .orange)
                                            } else {
                                                pill("FAILED", color: .red)
                                            }
                                        } else if !job.isRunning {
                                            pill("SUCCESS", color: .green)
                                        }
                                    }
                                    Text("\(job.currentStep) • \(job.ipswName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    ProgressView(value: job.progress)
                                        .tint(job.didFail ? .red : (job.isRunning ? .indigo : .green))
                                }

                                Button(isSelected ? "Viewing Log" : "View Log") {
                                    viewingPassiveForensicStream = false
                                    mSeries.selectedJobID = job.id
                                }
                                .controlSize(.small)

                                if job.isRunning {
                                    Button("Cancel", role: .destructive) {
                                        if job.isDryRun {
                                            mSeries.cancelJob(id: job.id)
                                        } else {
                                            activeAlert = .cancelJob(job)
                                        }
                                    }
                                    .controlSize(.small)
                                }
                            }
                            .padding(8)
                            .background(isSelected ? Color.indigo.opacity(0.08) : Color.secondary.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }

                    if mSeries.isPassiveForensicCaptureActive || !mSeries.passiveForensicLines.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: mSeries.isPassiveForensicCaptureActive ? "record.circle.fill" : "waveform.path.ecg")
                                .foregroundStyle(mSeries.isPassiveForensicCaptureActive ? .red : .indigo)
                            Text("Passive Forensic Capture (Finder / Unified / USB): \(mSeries.passiveForensicLines.count) lines")
                                .font(.caption.bold())
                            Spacer()
                            if !mSeries.jobs.isEmpty {
                                Button(showPassiveOnly ? "Viewing Passive Stream" : "View Passive Stream") {
                                    viewingPassiveForensicStream = true
                                    useForensicConsoleStream = true
                                }
                                .controlSize(.small)
                                .disabled(showPassiveOnly)
                            }
                        }
                        .padding(8)
                        .background(showPassiveOnly ? Color.indigo.opacity(0.10) : Color.secondary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }

                if showPassiveOnly {
                    passiveForensicConsoleSection(canRunDFU: canRunDFU)
                } else if let activeJob {
                    VStack(alignment: .leading, spacing: 10) {
                        if canViewConsole {
                            dualModeForensicConsole(for: activeJob, canRunDFU: canRunDFU)
                        }

                        if let diag = activeJob.diagnosis {
                            deepFaultDiagnosisCard(diag: diag, job: activeJob)
                        }
                    }
                }
            }
            .padding(4)
        } label: {
            Label(
                canViewConsole ? "DFU Job Queue & Millisecond Forensic Console" : "DFU Recovery Guidance",
                systemImage: canViewConsole ? "terminal" : "stethoscope"
            )
            .font(.headline)
        }
    }

    @ViewBuilder
    private func dualModeForensicConsole(for activeJob: AppleSiliconJobState, canRunDFU: Bool) -> some View {
        let activePort = resolvedPortLabel(for: activeJob)
        let rawLines = activeJob.rawConsoleLines
        let displayedLines = useForensicConsoleStream
            ? filteredMSeriesForensicLines(rawLines)
            : activeJob.consoleLines

        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 8, lineSpacing: 6) {
                Picker("Console Mode", selection: $useForensicConsoleStream) {
                    Text("Clean Bench Milestones (\(activeJob.consoleLines.count))").tag(false)
                    Text("Forensic Millisecond Stream (\(rawLines.count))").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 390)

                forensicSourceStatusPill(activeJob.forensicSourceStatus)

                if let logPath = activeJob.forensicLogPath, !logPath.isEmpty {
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
                    } label: {
                        Label("Open .forensic.log", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                    .help("Open full unredacted millisecond forensic log: \(logPath)")

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: logPath)])
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
                }

                Toggle(isOn: Binding(
                    get: { mSeries.isPassiveForensicCaptureActive },
                    set: { active in
                        if active {
                            mSeries.startPassiveForensicCapture(drivePath: controller.activeDrivePath)
                            useForensicConsoleStream = true
                            viewingPassiveForensicStream = true
                        } else {
                            mSeries.stopPassiveForensicCapture()
                        }
                    }
                )) {
                    Label(
                        mSeries.isPassiveForensicCaptureActive ? "Stop Passive Capture" : "Passive Capture",
                        systemImage: mSeries.isPassiveForensicCaptureActive ? "stop.circle.fill" : "waveform.path.ecg"
                    )
                    .font(.caption.weight(.medium))
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .tint(mSeries.isPassiveForensicCaptureActive ? .red : .teal)
                .disabled(!canRunDFU)
            }

            if useForensicConsoleStream {
                forensicFilterBar(displayedCount: displayedLines.count, totalCount: rawLines.count)
            }

            ConsoleTerminalView(
                title: useForensicConsoleStream
                    ? "Forensic Millisecond Stream — \(activeJob.deviceLabel)"
                    : "Live DFU Console — \(activeJob.deviceLabel)",
                subtitle: "ECID \(activeJob.ecid)\(activePort.map { " • \($0)" } ?? "")",
                lines: displayedLines,
                rawLines: useForensicConsoleStream ? nil : (rawLines.isEmpty ? nil : rawLines),
                emptyPlaceholder: useForensicConsoleStream
                    ? "Waiting for unredacted millisecond forensic stream (host.log / unified / cfgutil)..."
                    : "Waiting for Apple cfgutil output...",
                isRunning: activeJob.isRunning,
                isDryRun: activeJob.isDryRun,
                didFail: activeJob.didFail,
                progress: activeJob.progress,
                currentStep: activeJob.currentStep,
                resultMessage: activeJob.lastResultMessage,
                startedAt: activeJob.startedAt,
                completedAt: activeJob.completedAt,
                accentColor: .indigo,
                showAwakeBadge: mSeries.hasRunningJob,
                showProgressHero: false,
                savedLogsCount: controller.savedJobLogs.count,
                onOpenSavedLogs: {
                    Task { await controller.refreshSavedJobLogs() }
                    showingSavedLogsSheet = true
                },
                onCancel: activeJob.isRunning ? {
                    if activeJob.isDryRun {
                        mSeries.cancelJob(id: activeJob.id)
                    } else {
                        activeAlert = .cancelJob(activeJob)
                    }
                } : nil,
                onClear: mSeries.runningJobs.isEmpty ? {
                    mSeries.clearFinishedJobs()
                } : nil
            )
        }
    }

    @ViewBuilder
    private func passiveForensicConsoleSection(canRunDFU: Bool) -> some View {
        let rawLines = mSeries.passiveForensicLines
        let displayedLines = filteredMSeriesForensicLines(rawLines)

        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 8, lineSpacing: 6) {
                StatusPill(
                    text: mSeries.isPassiveForensicCaptureActive ? "Passive Capture Recording" : "Passive Capture Stopped",
                    icon: mSeries.isPassiveForensicCaptureActive ? "record.circle.fill" : "waveform.path.ecg",
                    tint: mSeries.isPassiveForensicCaptureActive ? .red : .indigo
                )

                Toggle(isOn: Binding(
                    get: { mSeries.isPassiveForensicCaptureActive },
                    set: { active in
                        if active {
                            mSeries.startPassiveForensicCapture(drivePath: controller.activeDrivePath)
                        } else {
                            mSeries.stopPassiveForensicCapture()
                        }
                    }
                )) {
                    Label(
                        mSeries.isPassiveForensicCaptureActive ? "Stop Passive Capture" : "Resume Passive Capture",
                        systemImage: mSeries.isPassiveForensicCaptureActive ? "stop.circle.fill" : "record.circle"
                    )
                    .font(.caption.weight(.medium))
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .tint(mSeries.isPassiveForensicCaptureActive ? .red : .indigo)
                .disabled(!canRunDFU)

                if let logPath = mSeries.passiveForensicLogPath, !logPath.isEmpty {
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
                    } label: {
                        Label("Open .forensic.log", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: logPath)])
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
                }
            }

            forensicFilterBar(displayedCount: displayedLines.count, totalCount: rawLines.count)

            ConsoleTerminalView(
                title: "Passive Millisecond Forensic Stream (Finder / Unified / USB)",
                subtitle: mSeries.passiveForensicLogPath.map { URL(fileURLWithPath: $0).lastPathComponent },
                lines: displayedLines,
                emptyPlaceholder: "Passive Forensic Capture active — start a Finder or Configurator DFU restore to stream millisecond Apple MobileDevice & USB kernel logs here...",
                isRunning: mSeries.isPassiveForensicCaptureActive,
                didFail: false,
                progress: mSeries.isPassiveForensicCaptureActive ? 0.5 : 1.0,
                currentStep: mSeries.isPassiveForensicCaptureActive ? "Recording Apple unified & ANRI forensic logs..." : "Capture stopped",
                accentColor: .indigo,
                showAwakeBadge: mSeries.isPassiveForensicCaptureActive,
                showProgressHero: false,
                savedLogsCount: controller.savedJobLogs.count,
                onOpenSavedLogs: {
                    Task { await controller.refreshSavedJobLogs() }
                    showingSavedLogsSheet = true
                },
                onCancel: mSeries.isPassiveForensicCaptureActive ? {
                    mSeries.stopPassiveForensicCapture()
                } : nil,
                onClear: !mSeries.isPassiveForensicCaptureActive ? {
                    mSeries.passiveForensicLines.removeAll()
                    viewingPassiveForensicStream = false
                } : nil
            )
        }
    }

    private func forensicFilterBar(displayedCount: Int, totalCount: Int) -> some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(DFUConsoleFilterMode.allCases) { mode in
                Button {
                    forensicFilterMode = mode
                } label: {
                    Text(mode.rawValue)
                        .font(.caption2.weight(forensicFilterMode == mode ? .bold : .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(forensicFilterMode == mode ? Color.indigo.opacity(0.22) : Color.secondary.opacity(0.10))
                        .foregroundStyle(forensicFilterMode == mode ? Color.indigo : Color.primary)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            TextField("Filter millisecond forensic stream…", text: $forensicSearchText)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .frame(minWidth: 180, maxWidth: 260)

            StatusPill(
                text: "\(displayedCount) / \(totalCount) lines",
                icon: "line.3.horizontal.decrease.circle",
                tint: .secondary
            )
        }
    }

    private func deepFaultDiagnosisCard(diag: DFUErrorDiagnosis, job: AppleSiliconJobState) -> some View {
        let accentColor = faultCategoryTint(diag.category, isLikelyPostFlashSuccess: diag.isLikelyPostFlashSuccess)
        let hasVDMPermission = controller.auth.hasPermission(.appleSiliconVDM)
        let vdmDisabled = !(mSeries.readiness?.isNativeVDMReady ?? false) || !hasVDMPermission || mSeries.isRunningVDMAction || mSeries.hasRunningJob
        let vdmHelp = hasVDMPermission ? "Send USB-PD VDM trigger over direct USB-C cable." : "Requires Apple Silicon 1-Click VDM permission."

        return VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 6, lineSpacing: 4) {
                Image(systemName: diag.isLikelyPostFlashSuccess ? "checkmark.circle.trianglebadge.exclamationmark" : "stethoscope")
                    .foregroundStyle(accentColor)
                Text("\(diag.code) — \(diag.title)")
                    .font(.subheadline.bold())
                    .foregroundStyle(accentColor)
                StatusPill(text: diag.category.rawValue, icon: faultCategoryIcon(diag.category), tint: accentColor)
            }

            Text(diag.cause)
                .font(.caption)

            ForEach(Array(diag.recommendedSteps.enumerated()), id: \.offset) { idx, step in
                Text("\(idx + 1). \(step)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !diag.matchedEvidenceLines.isEmpty {
                DisclosureGroup(
                    "Matched Forensic Evidence (\(diag.matchedEvidenceLines.count) verbatim millisecond line\(diag.matchedEvidenceLines.count == 1 ? "" : "s"))",
                    isExpanded: $showDiagnosisEvidence
                ) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(diag.matchedEvidenceLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(ConsoleFormatting.lineColor(for: line, darkTheme: false))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                    .padding(.top, 4)
                }
                .font(.caption.weight(.semibold))
            }

            FlowLayout(spacing: 8, lineSpacing: 6) {
                if controller.auth.hasPermission(.permissionsAndUpdates) && diag.isLikelyPostFlashSuccess {
                    Button {
                        mSeries.openPrivacyAndSecuritySettings()
                    } label: {
                        Label("Allow Accessories → Always", systemImage: "lock.shield")
                    }
                    .buttonStyle(BenchPrimaryButtonStyle(tint: .orange, compact: true))
                }

                Button {
                    Task { await mSeries.runVDMAction(.enterDFU) }
                } label: {
                    Label("Put Mac into DFU (1-Click)", systemImage: "bolt.circle.fill")
                }
                .buttonStyle(BenchPrimaryButtonStyle(tint: .indigo, compact: true))
                .disabled(vdmDisabled)
                .help(vdmHelp)

                Button {
                    Task { await mSeries.runVDMAction(.rebootTarget) }
                } label: {
                    Label("Restart Target Mac", systemImage: "restart.circle")
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))
                .disabled(vdmDisabled)
                .help(vdmHelp)

                if let logPath = job.forensicLogPath, !logPath.isEmpty {
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
                    } label: {
                        Label("Open .forensic.log", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: accentColor, compact: true))
                }
            }
        }
        .padding(10)
        .background(accentColor.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .stroke(accentColor.opacity(0.35), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
    }

    private func filteredMSeriesForensicLines(_ lines: [ConsoleLine]) -> [ConsoleLine] {
        let query = forensicSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard forensicFilterMode != .all || !query.isEmpty else { return lines }
        return lines.filter { line in
            let lower = line.text.lowercased()
            let modeMatches: Bool = {
                switch forensicFilterMode {
                case .all:
                    return true
                case .errorsAndFaults:
                    return line.severity == .error
                        || line.severity == .warning
                        || lower.contains("error")
                        || lower.contains("fail")
                        || lower.contains("fault")
                        || lower.contains("panic")
                        || lower.contains("4013")
                        || lower.contains("4014")
                        || lower.contains("4042")
                        || lower.contains("4005")
                        || lower.contains("4010")
                        || lower.contains("nand")
                        || lower.contains("sep")
                        || lower.contains("conflict")
                        || lower.contains("timeout")
                case .amRestore:
                    return lower.contains("[amrestore]")
                        || lower.contains("amrestore")
                        || lower.contains("ramrod")
                        || lower.contains("restoreos")
                        || lower.contains("checkpoint")
                        || lower.contains("tss")
                        || lower.contains("personaliz")
                case .usbAndKernel:
                    return lower.contains("[usb-kernel]")
                        || lower.contains("[anri]")
                        || lower.contains("[guard]")
                        || lower.contains("usbmux")
                        || lower.contains("iokit")
                        || lower.contains("usb")
                        || lower.contains("anri")
                        || lower.contains("ampdevices")
                case .cfgutil:
                    return lower.contains("[cfgutil]") || lower.contains("cfgutil")
                }
            }()
            guard modeMatches else { return false }
            if !query.isEmpty {
                return line.text.localizedCaseInsensitiveContains(query)
            }
            return true
        }
    }

    private func forensicSourceStatusPill(_ status: DFUForensicLogSourceStatus) -> some View {
        let (icon, tint): (String, Color) = {
            switch status {
            case .hostLogUnredacted:
                return ("checkmark.seal.fill", .green)
            case .unifiedLogFallback:
                return ("waveform.path.ecg", .orange)
            case .cfgutilOnly:
                return ("terminal", .secondary)
            }
        }()
        return StatusPill(text: status.rawValue, icon: icon, tint: tint)
    }

    private func faultCategoryTint(_ category: DFUFaultCategory, isLikelyPostFlashSuccess: Bool) -> Color {
        if isLikelyPostFlashSuccess { return .orange }
        switch category {
        case .nandStorage, .sepSecureEnclave:
            return .red
        case .modelOrFirmwareMismatch, .hostOSVersionTooOld, .tssOrSigning:
            return .purple
        case .powerOrCable, .hostAppConflict, .postFlashTransition:
            return .orange
        case .unknown:
            return .red
        }
    }

    private func faultCategoryIcon(_ category: DFUFaultCategory) -> String {
        switch category {
        case .nandStorage: return "internaldrive.trianglebadge.exclamationmark"
        case .sepSecureEnclave: return "lock.trianglebadge.exclamationmark"
        case .powerOrCable: return "cable.connector.slash"
        case .modelOrFirmwareMismatch: return "doc.badge.ellipsis"
        case .hostOSVersionTooOld: return "laptopcomputer.trianglebadge.exclamationmark"
        case .tssOrSigning: return "network.slash"
        case .hostAppConflict: return "macwindow.badge.plus"
        case .postFlashTransition: return "clock.badge.exclamationmark"
        case .unknown: return "exclamationmark.triangle.fill"
        }
    }

    // MARK: - Local IPSW Library & Official Apple IPSW Downloader

    private var ipswLibraryAndDownloaderCard: some View {
        let canManageLibrary = controller.auth.hasPermission(.backupAndImageLibrary)
        return GroupBox {
            DisclosureGroup(isExpanded: $showIPSWLibrary) {
                VStack(alignment: .leading, spacing: 12) {
                    Divider().padding(.vertical, 2)
                HStack {
                    Text("Local Folder: \(controller.activeDrivePath)/ipsw")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        chooseLocalIPSWFiles()
                    } label: {
                        Label("Import .ipsw", systemImage: "plus.circle")
                    }
                    .controlSize(.small)
                    .disabled(!canManageLibrary)

                    Button {
                        Task { await mSeries.refreshLocalIPSWs(drivePath: controller.activeDrivePath) }
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(mSeries.isScanningIPSWs)
                }

                if mSeries.localIPSWs.isEmpty {
                    Text("Drop UniversalMac_*.ipsw files here, click 'Import .ipsw', or download an official signed Apple IPSW below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(14)
                        .background(isDropTargeted ? Color.indigo.opacity(0.14) : Color.secondary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    ForEach(mSeries.localIPSWs) { ipsw in
                        HStack(spacing: 10) {
                            Image(systemName: "doc.zipper")
                                .foregroundStyle(.indigo)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(ipsw.displayLabel)
                                        .font(.subheadline.bold())
                                    pill(ipsw.formattedSize, color: .secondary)
                                    pill(
                                        ipsw.isValidManifest ? "\(ipsw.supportedProductTypes.count) models" : "Manifest Unverified",
                                        color: ipsw.isValidManifest ? .green : .orange
                                    )
                                }
                                Text(ipsw.fileName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Use") {
                                mSeries.selectedIPSWID = ipsw.id
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            .disabled(mSeries.selectedIPSWID == ipsw.id)

                            // C-15: Block deleting local IPSW while any DFU job, (!) rescue, or IPSW download is active.
                            Button(role: .destructive) {
                                activeAlert = .deleteIPSW(ipsw)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .disabled(!canManageLibrary || mSeries.hasRunningJob || mSeries.isDownloadingIPSW)
                            .accessibilityLabel("Delete \(ipsw.fileName)")
                            .help(
                                (mSeries.hasRunningJob || mSeries.isDownloadingIPSW)
                                    ? "Cannot delete local IPSW while a DFU job, Smart (!) Rescue, or IPSW download is running."
                                    : (canManageLibrary ? "Delete local IPSW" : "Requires Backup & Image Library permission.")
                            )
                        }
                        .padding(.vertical, 3)
                    }
                }

                Divider()

                // Official Apple IPSW Catalog (mesu.apple.com)
                HStack {
                    Label("Official Apple UniversalMac IPSW Feed (mesu.apple.com)", systemImage: "arrow.down.circle")
                        .font(.subheadline.bold())
                    Spacer()
                    Button {
                        Task { await mSeries.fetchOfficialAppleIPSWs() }
                    } label: {
                        Label(mSeries.isFetchingOfficialFeed ? "Checking Apple…" : "Check Signed IPSWs", systemImage: "icloud.and.arrow.down")
                    }
                    .controlSize(.small)
                    .disabled(mSeries.isFetchingOfficialFeed)
                }

                if let feedErr = mSeries.officialFeedError {
                    Text(feedErr)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if mSeries.isDownloadingIPSW || !mSeries.ipswDownloadLog.isEmpty {
                    ConsoleTerminalView(
                        title: "Official Apple IPSW Download Console",
                        lines: mSeries.ipswDownloadLog,
                        emptyPlaceholder: "Preparing official Apple UniversalMac IPSW download...",
                        isRunning: mSeries.isDownloadingIPSW,
                        didFail: mSeries.ipswDownloadDidFail,
                        progress: mSeries.ipswDownloadProgress,
                        currentStep: mSeries.ipswDownloadStep,
                        resultMessage: mSeries.ipswDownloadResult,
                        startedAt: mSeries.ipswDownloadStartedAt,
                        completedAt: mSeries.ipswDownloadCompletedAt,
                        accentColor: .indigo,
                        showAwakeBadge: mSeries.isDownloadingIPSW,
                        showProgressHero: false,
                        savedLogsCount: controller.savedJobLogs.count,
                        onOpenSavedLogs: {
                            Task { await controller.refreshSavedJobLogs() }
                            showingSavedLogsSheet = true
                        },
                        onCancel: mSeries.isDownloadingIPSW ? {
                            mSeries.cancelIPSWDownload()
                        } : nil,
                        onClear: !mSeries.isDownloadingIPSW ? {
                            mSeries.ipswDownloadLog.removeAll()
                            mSeries.ipswDownloadResult = nil
                            mSeries.ipswDownloadProgress = 0
                        } : nil
                    )
                }

                if !mSeries.officialFeedEntries.isEmpty {
                    ForEach(mSeries.officialFeedEntries.prefix(6)) { entry in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.displayLabel)
                                    .font(.subheadline.weight(.medium))
                                Text("\(entry.fileName) • \(entry.supportedModels.count) Apple Silicon models • SHA-1 verified")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                Task {
                                    await mSeries.downloadOfficialIPSW(entry: entry, toDrive: controller.activeDrivePath)
                                }
                            } label: {
                                Label("Download to Drive", systemImage: "arrow.down.to.line")
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .tint(.indigo)
                            .disabled(!canManageLibrary || mSeries.isDownloadingIPSW)
                        }
                        .padding(.vertical, 2)
                    }
                }
                }
            } label: {
                HStack(spacing: 8) {
                    Label("Apple Silicon IPSW Library & Official Downloader", systemImage: "externaldrive.badge.icloud")
                        .font(.headline)
                    StatusPill(
                        text: "\(mSeries.localIPSWs.count) Local IPSW\(mSeries.localIPSWs.count == 1 ? "" : "s")",
                        tint: mSeries.localIPSWs.isEmpty ? .orange : .indigo
                    )
                    Spacer()
                }
            }
            .padding(4)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard controller.auth.hasPermission(.backupAndImageLibrary) else { return false }
            return handleDroppedIPSWs(providers)
        }
    }

    // MARK: - TAB 2: CLEAN USER DATA & OOBE ("HELLO" SCREEN) ON APPLE SILICON (M-SERIES)

    private func oobeDataClearSection(scrollProxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if mSeries.isRunningOOBE || mSeries.oobeLastResult != nil {
                mSeriesOOBELiveHero(scrollProxy: scrollProxy)
                    .id("mSeriesLiveHeroAnchor")
            }
            oobeHardwareSafetyBanner
            oobeMode1LocalAndBenchCard
            oobeMode2DFUZeroPasswordCard
            oobeMode3RemoteSSHAndRecoveryCard

            if let snapshot = mSeries.latestOOBEInspection {
                oobeInspectionSnapshotCard(snapshot)
            }

            if controller.auth.hasPermission(.liveConsole) {
                ConsoleTerminalView(
                    title: "Apple Silicon Clean User Data & OOBE Console",
                    lines: mSeries.oobeConsoleLines,
                    emptyPlaceholder: "Run Pre-Flight Check, Erase Assistant, Secondary User Cleanup, Drive Helper Deploy, or Remote SSH OOBE — live output streams here in clear large font.",
                    isRunning: mSeries.isRunningOOBE,
                    didFail: mSeries.oobeDidFail,
                    progress: mSeries.oobeProgress,
                    currentStep: mSeries.oobeCurrentStep,
                    resultMessage: mSeries.oobeLastResult,
                    startedAt: mSeries.oobeStartedAt,
                    completedAt: mSeries.oobeCompletedAt,
                    accentColor: .purple,
                    savedLogsCount: controller.savedJobLogs.count,
                    onOpenSavedLogs: {
                        Task { await controller.refreshSavedJobLogs() }
                        showingSavedLogsSheet = true
                    },
                    onCancel: mSeries.isRunningOOBE ? {
                        oobeSSHPassword = "" // L-13: Clear plaintext SSH password on cancel
                        mSeries.cancelOOBEOperation()
                    } : nil,
                    onClear: !mSeries.isRunningOOBE ? {
                        mSeries.clearOOBEConsole()
                    } : nil
                )
                .padding(12)
                .background(.quaternary.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .id("mSeriesOOBEConsoleAnchor")
            }
        }
        .onDisappear {
            oobeSSHPassword = "" // L-13: Clear plaintext SSH password on tab disappear
        }
    }

    private func mSeriesOOBELiveHero(scrollProxy: ScrollViewProxy) -> some View {
        let stepLine = mSeries.isRunningOOBE
            ? (mSeries.oobeCurrentStep.isEmpty ? "Running Apple Silicon OOBE cleanup..." : mSeries.oobeCurrentStep)
            : (mSeries.oobeLastResult ?? "Completed")
        let stageIdx = OperationStageMapper.mSeriesOOBEStageIndex(
            step: mSeries.oobeCurrentStep,
            progress: mSeries.oobeProgress,
            isRunning: mSeries.isRunningOOBE,
            didFail: mSeries.oobeDidFail
        )
        let item = OperationHeroItem(
            id: "mseries-oobe-job",
            title: "Apple Silicon Clean User Data (OOBE)",
            subtitle: stepLine,
            progress: mSeries.isRunningOOBE ? mSeries.oobeProgress : (mSeries.oobeDidFail ? mSeries.oobeProgress : 1.0),
            isRunning: mSeries.isRunningOOBE,
            isDryRun: false,
            didFail: mSeries.oobeDidFail,
            startedAt: mSeries.oobeStartedAt,
            completedAt: mSeries.oobeCompletedAt,
            accentColor: .purple,
            stages: OperationStageMapper.mSeriesOOBEStages,
            activeStageIndex: stageIdx,
            onCancel: mSeries.isRunningOOBE ? {
                oobeSSHPassword = "" // L-13: Clear plaintext SSH password on cancel
                mSeries.cancelOOBEOperation()
            } : nil
        )
        return LiveOperationProgressHeroSection(
            runningTitle: "Live M-Series OOBE Progress — Real-Time Status",
            completedTitle: "Latest M-Series OOBE Result",
            accentColor: .purple,
            items: [item],
            onViewConsole: controller.auth.hasPermission(.liveConsole) ? {
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("mSeriesOOBEConsoleAnchor", anchor: .bottom)
                }
            } : nil
        )
    }

    private var oobeHardwareSafetyBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark.shield.fill")
                .font(.title2)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Host MacBook Protected & Excluded — Target Macs Only")
                        .font(.headline)
                    pill("HOST SAFE", color: .green)
                }
                Text("This running Host MacBook is permanently protected and excluded from all erase, backup, and user-data clearing modes. To wipe a target Apple Silicon (M1–M4) Mac cleanly to the 'Hello' screen, use External Bench Drive Helper (Mode 1), USB-C DFU Restore (Mode 2), or Remote SSH Target Mac (Mode 3).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var oobeMode1LocalAndBenchCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text("Deploy our standalone M-Series OOBE helper to your external imaging drive, then plug that drive into ANY booted target M1–M4 Mac and double-click 'M-Series OOBE Reset.command' to launch Apple's ~2-minute Factory 'Hello' Reset safely on the target Mac (Host MacBook is never touched).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    if controller.auth.hasPermission(.deploySyncAndMasterDrive) {
                        Button {
                            Task { await mSeries.deployMOOBEHelpers(toDrive: controller.activeDrivePath) }
                        } label: {
                            Label("Deploy m-oobe Bench Helper to Drive", systemImage: "externaldrive.badge.plus")
                        }
                        .buttonStyle(BenchPrimaryButtonStyle(tint: .purple))
                        .disabled(mSeries.isRunningOOBE)
                    } else {
                        InlineNoticeBar(
                            icon: "lock.shield.fill",
                            message: "Deploying or updating the m-oobe bench helper on the drive requires Deploy/Sync permission. You can still run the pre-deployed 'M-Series OOBE Reset.command' directly on target Macs.",
                            tone: .info
                        )
                    }

                    Spacer()

                    pill("Target Library: \(URL(fileURLWithPath: controller.activeDrivePath).lastPathComponent)", color: .blue)
                }

                Text("How it works on the target Mac: Plug \(controller.activeDrivePath) into the target M-Series Mac → double-click 'M-Series OOBE Reset.command' → authenticates once and cryptographically shreds all user data in ~2 minutes while preserving macOS.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(4)
        } label: {
            HStack(spacing: 8) {
                Label("Mode 1 — External Drive Bench Helper (For Booted Target M-Series Macs)", systemImage: "sparkles")
                    .font(.headline)
                pill("2 MIN • KEEPS OS", color: .green)
            }
        }
    }

    private var oobeMode2DFUZeroPasswordCard: some View {
        GroupBox {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Target M-Series Mac is locked, has an unknown password, or won't boot?")
                        .font(.subheadline.bold())
                    Text("Apple Silicon hardware security requires USB-C DFU Restore (with a local cached .ipsw = ~5–8 min, zero internet download) to wipe all user data and flash a fresh factory 'Hello' screen with zero password required.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    if let firstIPSW = mSeries.localIPSWs.first {
                        mSeries.selectedIPSWID = firstIPSW.id
                    }
                    mSeries.selectedTab = .dfuRestore
                } label: {
                    Label("Open Zero-Password DFU Restore", systemImage: "bolt.horizontal.circle.fill")
                }
                .buttonStyle(BenchPrimaryButtonStyle(tint: .red))
            }
            .padding(4)
        } label: {
            HStack(spacing: 8) {
                Label("Mode 2 — Zero-Password Clean Wipe → 'Hello' Screen (USB-C DFU)", systemImage: "lock.open.trianglebadge.exclamationmark.fill")
                    .font(.headline)
                pill("NO PASSWORD NEEDED", color: .red)
            }
        }
    }

    private var oobeMode3RemoteSSHAndRecoveryCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text("Connect from this Host Mac to a booted target M-Series Mac over Thunderbolt Bridge or LAN (requires System Settings → General → Sharing → Remote Login ON on the target Mac).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    TextField("Target Hostname or IP (e.g. Target-MacBook.local)", text: Binding(
                        get: { draft.remoteSSHHost },
                        set: { draft.remoteSSHHost = $0 }
                    ))
                        .textFieldStyle(.roundedBorder)
                    TextField("Admin Username", text: Binding(
                        get: { draft.remoteSSHUser },
                        set: { draft.remoteSSHUser = $0 }
                    ))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 170)
                }

                if HostMachineProtection.isHostSelfTargetAddress(draft.remoteSSHHost) {
                    Label(
                        "Blocked by Host MacBook Protection: '\(draft.remoteSSHHost)' points to this Host MacBook. Enter an external target Mac's hostname or IP.",
                        systemImage: "hand.raised.fill"
                    )
                    .font(.caption.bold())
                    .foregroundStyle(.red)
                }

                let isSelfTarget = HostMachineProtection.isHostSelfTargetAddress(draft.remoteSSHHost)
                let sshDisabled = draft.remoteSSHHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSelfTarget
                let canClearData = controller.auth.hasPermission(.clearDataSysprep)
                let canErasePanics = controller.auth.hasPermission(.erasePanicLogs)

                HStack(spacing: 10) {
                    Button {
                        let host = draft.remoteSSHHost
                        let user = draft.remoteSSHUser
                        Task {
                            await mSeries.runRemoteSSHInspect(host: host, adminUser: user)
                        }
                    } label: {
                        Label("Inspect Target via SSH", systemImage: "network")
                    }
                    .buttonStyle(BenchPrimaryButtonStyle(tint: .indigo))
                    .disabled(sshDisabled || mSeries.isRunningOOBE || (!canClearData && !canErasePanics))

                    if canClearData {
                        Button {
                            let host = draft.remoteSSHHost
                            let user = draft.remoteSSHUser
                            Task {
                                await mSeries.runRemoteSSHLaunchEraseAssistant(
                                    host: host,
                                    adminUser: user,
                                    drivePath: controller.activeDrivePath
                                )
                                await controller.refreshSavedJobLogs()
                            }
                        } label: {
                            Label("Open Erase Assistant on Target", systemImage: "arrow.uturn.backward.circle.fill")
                        }
                        .buttonStyle(BenchPrimaryButtonStyle(tint: .orange))
                        .disabled(sshDisabled || mSeries.isRunningOOBE)
                    }

                    // H-29: Interactive SSH Terminal launches Erase Assistant.app, so gate on `.clearDataSysprep`.
                    if canClearData && controller.auth.hasPermission(.liveConsole) {
                        Button {
                            AppleSiliconOOBEService.openInteractiveSSHTerminal(
                                host: draft.remoteSSHHost,
                                adminUser: draft.remoteSSHUser,
                                launchEraseAssistant: true
                            )
                        } label: {
                            Label("Interactive SSH Terminal (Password)", systemImage: "terminal")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary))
                        .disabled(sshDisabled)
                    }

                    Spacer()

                    Button {
                        mSeries.selectedTab = .noDFUHostCache
                    } label: {
                        Label("Recovery + Host Cache Guide", systemImage: "bolt.shield")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .green))
                }

                // Kernel Panic Log Eraser over SSH — Strictly Admin-only by default (grantable per user in User Management)
                if canErasePanics {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Label("Kernel Panic Log Eraser (Remote SSH)", systemImage: "waveform.path.ecg")
                                .font(.subheadline.bold())
                            StatusPill(text: "Admin / Permitted Tool", tint: .orange)
                            Spacer()
                            if let count = mSeries.latestOOBEInspection?.panicLogCount {
                                StatusPill(
                                    text: count == 0 ? "0 Panics (Clean)" : "\(count) Panic Artifact(s)",
                                    icon: count == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                    tint: count == 0 ? .green : .orange
                                )
                            }
                        }
                        Text("Removes /Library/Logs/DiagnosticReports (*panic*, ResetCounter, bridge-*), Retired/, ProxiedDevice-Bridge/, PanicReporter staging, DumpPanic breadcrumb, and NVRAM panic info on the remote booted Mac.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 10) {
                            SecureField("Remote Admin Password (optional if SSH key works)", text: $oobeSSHPassword)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 310)

                            Toggle("Also clear Unified Logs", isOn: $oobeClearUnifiedLogs)
                                .toggleStyle(.checkbox)
                                .font(.caption)

                            Spacer()

                            Button {
                                activeAlert = .eraseOOBEPanics
                            } label: {
                                Label(
                                    mSeries.isErasingOOBEPanics ? "Erasing Panics…" : "Erase Panic Logs",
                                    systemImage: "trash.slash.fill"
                                )
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: .red, compact: true))
                            .disabled(sshDisabled || mSeries.isRunningOOBE || mSeries.isErasingOOBEPanics)
                        }
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                            .stroke(Color.orange.opacity(0.25), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                }

                Divider()
                Text("Locked Mac Without DFU (Recovery Mode): Power off → Hold Power until 'Loading startup options' → Options → Menu bar: Recovery Assistant → Erase Mac… → Reinstall macOS via Tab 3 Host OS Cache Accelerator.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(4)
        } label: {
            Label("Mode 3 — Remote Host → Target OOBE (Thunderbolt Bridge / LAN SSH) & Recovery", systemImage: "cable.connector.horizontal")
                .font(.headline)
        }
    }

    private func oobeInspectionSnapshotCard(_ snap: OOBEInspectionSnapshot) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    StatusPill(
                        text: snap.isCleanForHandoff ? "CLEAN FOR HANDOFF" : "LOCK / SECURITY ACTION NEEDED",
                        icon: snap.isCleanForHandoff ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                        tint: snap.isCleanForHandoff ? .green : .orange
                    )
                    StatusPill(text: snap.hostAddress, icon: "network", tint: .indigo)
                    Spacer()
                    Text("Captured \(snap.capturedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 185), spacing: 8, alignment: .leading)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    oobeInspectTile(title: "Model", value: snap.modelName, tint: .primary)
                    oobeInspectTile(title: "Serial Number", value: snap.serialNumber, tint: .teal)
                    oobeInspectTile(title: "macOS Version", value: snap.macOSVersion, tint: .blue)
                    oobeInspectTile(
                        title: "FileVault",
                        value: snap.fileVaultStatus,
                        tint: snap.fileVaultStatus.localizedCaseInsensitiveContains("on") ? .orange : .green
                    )
                    oobeInspectTile(
                        title: "Find My / Activation Lock",
                        value: snap.findMyStatus,
                        tint: snap.findMyStatus.localizedCaseInsensitiveContains("enabled") ? .red : .green
                    )
                    oobeInspectTile(
                        title: "MDM / DEP",
                        value: snap.mdmStatus,
                        tint: snap.mdmStatus.localizedCaseInsensitiveContains("enrolled") ? .orange : .green
                    )
                    oobeInspectTile(title: "Local Users", value: snap.usersSummary, tint: .primary)
                    oobeInspectTile(title: "Battery", value: snap.batterySummary, tint: .primary)
                    oobeInspectTile(
                        title: "Kernel Panic Logs",
                        value: snap.panicLogCount.map { $0 == 0 ? "0 (Clean)" : "\($0) found" } ?? "Not scanned",
                        tint: (snap.panicLogCount ?? 0) > 0 ? .orange : .green
                    )
                }
            }
            .padding(6)
        } label: {
            Label("Target Mac Pre-Flight Inspection Snapshot", systemImage: "checklist.checked")
                .font(.headline)
                .foregroundStyle(.purple)
        }
    }

    private func oobeInspectTile(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value)
                .font(.caption.bold())
                .foregroundStyle(tint)
                .textSelection(.enabled)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
    }

    // MARK: - TAB 3: WITHOUT DFU MODE (ZERO USB, ZERO .APP — HOST OS CACHE & RECOVERY)

    private var noDFUHostCacheSection: some View {
        let canControlCache = controller.auth.hasPermission(.hostContentCacheControl)
        return VStack(alignment: .leading, spacing: 16) {
            if !canControlCache {
                InlineNoticeBar(
                    icon: "lock.shield.fill",
                    message: "Read-Only Cache Telemetry — Live Content Caching status, Adaptive Network Mode, Active/Idle Bridge & Internet Sharing readiness, Served telemetry, and Guides A & B are visible below. Starting, configuring, warming, moving, or flushing the Host OS Cache requires Host Content Cache permission.",
                    tone: .info
                )
            }

            hostContentCacheCard
            withoutDFUWorkflowACard
            withoutDFUWorkflowBCard

            if controller.auth.hasPermission(.liveConsole) || canControlCache {
                ConsoleTerminalView(
                    title: "Host OS Content Cache & Thunderbolt Bridge Console",
                    lines: mSeries.cacheConsoleLines,
                    emptyPlaceholder: "Configure Bench Preset, Start Content Caching, Verify Reachability, Warm Cache, Fix Bridge NAT, or Move Cache — live output streams here in clear large font.",
                    isRunning: mSeries.isUpdatingContentCache || mSeries.isWarmingContentCache,
                    didFail: mSeries.cacheDidFail,
                    progress: (mSeries.isUpdatingContentCache || mSeries.isWarmingContentCache) ? 0.5 : (mSeries.cacheLastResult != nil ? 1.0 : 0),
                    currentStep: mSeries.cacheCurrentStep,
                    resultMessage: mSeries.cacheLastResult,
                    accentColor: .green,
                    savedLogsCount: controller.savedJobLogs.count,
                    onOpenSavedLogs: {
                        Task { await controller.refreshSavedJobLogs() }
                        showingSavedLogsSheet = true
                    },
                    onClear: (!mSeries.isUpdatingContentCache && !mSeries.isWarmingContentCache) ? {
                        mSeries.clearCacheConsole()
                    } : nil
                )
                .padding(12)
                .background(.quaternary.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .onAppear {
            mSeries.startContentCacheAutoPolling()
        }
        .onDisappear {
            // H-23: Do not cancel an armed Content Cache Auto-Activate watcher when navigating away.
            if !mSeries.isAutoActivateOnLinkArmed {
                mSeries.stopContentCacheAutoPolling(force: false)
            }
        }
    }

    private var hostContentCacheCard: some View {
        let cache = mSeries.contentCacheStatus
        let preflight = mSeries.contentCachePreflight
        let lifecycle = cache?.lifecycleState ?? .inactive
        let canControlCache = controller.auth.hasPermission(.hostContentCacheControl)
        let cannotActivate = (cache?.canActivate == false)
        let activeBridges = cache?.activeBridgeInterfaces ?? []
        let idleBridges = cache?.configuredIdleBridgeInterfaces ?? []
        let servedRateText: String = {
            let rate = mSeries.contentCacheServedRateMBps
            if rate >= 0.1 {
                return String(format: "%.1f MB/s", rate)
            }
            return "0.0 MB/s"
        }()

        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text("Turn this Host Mac into a local Apple macOS Recovery Cache Server (built-in Apple AssetCacheManagerUtil). When reinstalling macOS without DFU over Thunderbolt/USB-C or Ethernet, target Macs download the ~15 GB macOS OS directly from this Host at local Gigabit/Thunderbolt speed — zero USB installer and zero .app installer needed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                // Live Readiness Pills: Lifecycle, Adaptive Network Mode, Bridge NAT, Active vs Idle Bridge, Internet Sharing (com.apple.nat)
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 220), spacing: 8, alignment: .leading)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    contentCacheLifecyclePill(lifecycle: lifecycle, port: cache?.port ?? 0, code: cache?.registrationResponseCode)

                    contentCacheAdaptiveModePill(mode: preflight.adaptiveMode)

                    statusPill(
                        ok: cache?.localSubnetsOnly == false,
                        okText: "Thunderbolt Bridge NAT Fixed",
                        badText: "LocalSubnetsOnly = true (Blocks Bridge!)"
                    )

                    // Active Carrier Bridge (green) vs Configured Idle Bridge (amber/slate)
                    contentCacheBridgePill(activeBridges: activeBridges, idleBridges: idleBridges)

                    // Live Internet Sharing (com.apple.nat) readiness pill
                    contentCacheInternetSharingPill(cache: cache)
                }

                // Prominent diagnostic banner when !status.canActivate
                if cannotActivate {
                    InlineNoticeBar(
                        icon: "xmark.octagon.fill",
                        message: "Content Caching Cannot Activate on This Host: \(cache?.canActivateReason ?? "Host Mac prerequisites not met (check macOS Content Caching restrictions, disk space, or MDM profile).")",
                        tone: .error
                    )
                }

                // Storage DataPath Health Error callout + Admin Reset Storage Path button
                if let pathErr = cache?.dataPathHealthError, !pathErr.isEmpty {
                    InlineNoticeBar(
                        icon: "externaldrive.badge.exclamationmark",
                        message: "Cache Storage Path Issue: \(pathErr)",
                        tone: .error,
                        trailing: {
                            if canControlCache {
                                Button {
                                    Task { await mSeries.resetContentCacheDataPath() }
                                } label: {
                                    Label("Reset Storage Path", systemImage: "arrow.counterclockwise")
                                }
                                .buttonStyle(BenchPrimaryButtonStyle(tint: .orange, compact: true))
                                .disabled(mSeries.isUpdatingContentCache)
                            }
                        }
                    )
                }

                // Apple Content Caching Alerts (status.alerts)
                if let alerts = cache?.alerts, !alerts.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Apple Content Caching Alerts (\(alerts.count))", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                        ForEach(Array(alerts.enumerated()), id: \.offset) { _, alertText in
                            Text("• \(alertText)")
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                            .stroke(Color.orange.opacity(0.35), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                }

                // Live Registration / Network Preflight Diagnostic Callout + Admin 1-Click Recovery
                if let diag = cache?.humanReadableDiagnosis(preflight: preflight) ?? preflight.summaryWarning {
                    let isFailure = (lifecycle == .registrationFailed)
                    let isNeedsActiveLink: Bool = {
                        if case .needsActiveRFC1918Interface = preflight.adaptiveMode { return true }
                        return false
                    }()
                    let calloutColor: Color = isFailure ? .red : (mSeries.isAutoActivateOnLinkArmed ? .indigo : .orange)
                    let calloutTitle: String = {
                        if lifecycle == .registrationFailed {
                            return "Apple Content Caching Registration Failed (Fixes Code=60 Timeout)"
                        }
                        if mSeries.isAutoActivateOnLinkArmed {
                            return "Auto-Activate Armed — Waiting for Active RFC 1918 Link (USB-C / Thunderbolt or LAN)"
                        }
                        return "Network Preflight Notice (Apple Content Caching)"
                    }()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 8) {
                            if mSeries.isAutoActivateOnLinkArmed && !isFailure {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: isFailure ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(calloutColor)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(calloutTitle)
                                    .font(.caption.bold())
                                    .foregroundStyle(calloutColor)
                                Text(diag)
                                    .font(.caption)
                                    .textSelection(.enabled)
                                if let pub = cache?.publicAddress, !pub.isEmpty {
                                    let regIPs = (cache?.privateAddresses ?? []).joined(separator: ", ")
                                    Text("Detected Public IP: \(pub)\(regIPs.isEmpty ? "" : " • Registered IP: \(regIPs)")\(cache?.configuredInterface.map { " • Bound Interface: \($0)" } ?? "")")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if canControlCache {
                            FlowLayout(spacing: 8, lineSpacing: 6) {
                                if let activeIface = preflight.activeRFC1918BindCandidate {
                                    Button {
                                        Task { await mSeries.bindContentCacheToInterface(activeIface) }
                                    } label: {
                                        Label(
                                            "Bind to \(activeIface.interfaceName) (\(activeIface.ipAddress)) & Activate",
                                            systemImage: "link.circle.fill"
                                        )
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.green)
                                    .controlSize(.small)
                                    .disabled(mSeries.isUpdatingContentCache)
                                } else if isNeedsActiveLink {
                                    Button {
                                        if mSeries.isAutoActivateOnLinkArmed {
                                            mSeries.disarmAutoActivateOnRFC1918Link()
                                        } else {
                                            Task { await mSeries.armAutoActivateOnRFC1918Link() }
                                        }
                                    } label: {
                                        Label(
                                            mSeries.isAutoActivateOnLinkArmed
                                                ? "Cancel Auto-Activate Watch"
                                                : "Arm Auto-Activate on USB-C Link",
                                            systemImage: mSeries.isAutoActivateOnLinkArmed
                                                ? "xmark.circle.fill"
                                                : "bolt.badge.clock.fill"
                                        )
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(mSeries.isAutoActivateOnLinkArmed ? .orange : .indigo)
                                    .controlSize(.small)
                                    .disabled(mSeries.isUpdatingContentCache || cannotActivate)
                                }

                                Button {
                                    Task { await mSeries.resetContentCacheConfigAndRetry() }
                                } label: {
                                    Label(
                                        isNeedsActiveLink ? "Reset Stale Config" : "Reset Config & Retry",
                                        systemImage: "arrow.counterclockwise.circle"
                                    )
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(mSeries.isUpdatingContentCache)

                                if preflight.activeRFC1918BindCandidate == nil {
                                    if cache?.internetSharingEnabled == true {
                                        Button {
                                            mSeries.openNetworkSettings()
                                        } label: {
                                            Label("Open Network Settings…", systemImage: "network")
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    } else {
                                        Button {
                                            mSeries.openInternetSharingSettings()
                                        } label: {
                                            Label("Enable Internet Sharing (Creates bridge100)", systemImage: "network.badge.shield.half.filled")
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.indigo)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(calloutColor.opacity(0.09))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(calloutColor.opacity(0.3), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else if let err = cache?.errorMessage {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                // Reachability Result Callout (if checked)
                if let reachable = cache?.locatorReachable {
                    InlineNoticeBar(
                        icon: reachable ? "checkmark.seal.fill" : "wifi.exclamationmark",
                        message: "Cache Reachability Check: \(reachable ? "Reachable" : "Not Reachable")\(cache?.locatorDetail.map { " — \($0)" } ?? "")",
                        tone: reachable ? .success : .warning
                    )
                }

                // Live Telemetry Metrics Grid
                if let cache {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 130), spacing: 8, alignment: .leading)],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        metricTile(title: "Cache Used", value: cache.formattedCacheUsed)
                        metricTile(title: "Mac Software", value: cache.formattedMacSoftwareCached)
                        metricTile(title: "Cache Free", value: cache.formattedCacheFree)
                        metricTile(title: "Served to Macs", value: cache.formattedBytesReturned)
                        metricTile(title: "Downloaded Once", value: cache.formattedBytesFromOrigin)
                        metricTile(title: "Bandwidth Saved", value: "\(cache.bandwidthSavedPercent)%")
                        metricTile(title: "Live Served Rate", value: servedRateText)
                    }

                    FlowLayout(spacing: 8, lineSpacing: 6) {
                        Text("Cache Storage Path: \(cache.cachePath)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if cache.dataPathIsExternal {
                            pill("EXTERNAL DRIVE", color: .indigo)
                        }
                        if let iface = cache.configuredInterface, !iface.isEmpty {
                            pill("Interface: \(iface)", color: .blue)
                        }
                        if !cache.privateAddresses.isEmpty {
                            pill("Registered IP: \(cache.privateAddresses.joined(separator: ", "))", color: .teal)
                        }
                        if canControlCache && cache.dataPathIsExternal {
                            Button {
                                Task { await mSeries.moveContentCacheToInternalSSD() }
                            } label: {
                                Label("Move Cache Back to Internal SSD", systemImage: "internaldrive")
                            }
                            .buttonStyle(BenchSecondaryButtonStyle(tint: .teal, compact: true))
                            .disabled(mSeries.isUpdatingContentCache)
                        }
                    }
                }

                // Action Bar (Permitted full controls vs read-only refresh)
                if canControlCache {
                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        switch preflight.adaptiveMode {
                        case .needsActiveRFC1918Interface:
                            Button {
                                if mSeries.isAutoActivateOnLinkArmed {
                                    mSeries.disarmAutoActivateOnRFC1918Link()
                                } else {
                                    Task { await mSeries.armAutoActivateOnRFC1918Link() }
                                }
                            } label: {
                                Label(
                                    mSeries.isAutoActivateOnLinkArmed
                                        ? "Watching for USB-C Link… (Cancel)"
                                        : "Arm Auto-Activate on USB-C Link",
                                    systemImage: mSeries.isAutoActivateOnLinkArmed
                                        ? "xmark.circle.fill"
                                        : "bolt.badge.clock.fill"
                                )
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: mSeries.isAutoActivateOnLinkArmed ? .orange : .indigo, compact: true))
                            .disabled(mSeries.isUpdatingContentCache || cannotActivate)
                            .help("Watches every 4s and automatically binds & activates Host Content Caching the instant a target Mac connects via USB-C/Thunderbolt (bridge0/bridge100) or the Host switches to a 192.168.x / 10.x network.")

                        case .autoBindActiveRFC1918(let iface, _, _):
                            Button {
                                Task { await mSeries.configureBenchContentCache() }
                            } label: {
                                Label("Bind \(iface) Bench Preset & Activate", systemImage: "wand.and.stars")
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: .indigo, compact: true))
                            .disabled(mSeries.isUpdatingContentCache || cannotActivate)
                            .help(cannotActivate ? (cache?.canActivateReason ?? "Cannot activate Content Caching on this Host.") : "Bind active RFC 1918 interface \(iface) + multi-bridge ListenRanges and activate Apple Content Caching.")

                        case .autoDefaultHost:
                            Button {
                                Task { await mSeries.configureBenchContentCache() }
                            } label: {
                                Label("Configure Host LAN Preset & Activate", systemImage: "wand.and.stars")
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: .indigo, compact: true))
                            .disabled(mSeries.isUpdatingContentCache || cannotActivate)
                            .help(cannotActivate ? (cache?.canActivateReason ?? "Cannot activate Content Caching on this Host.") : "Configure LocalSubnetsOnly=false, shared caching, and activate Apple Content Caching for LAN + USB-C / Thunderbolt Bridge restores.")
                        }

                        Button {
                            Task { await mSeries.toggleContentCache() }
                        } label: {
                            Label(
                                (cache?.activated ?? false) ? "Stop Content Caching" : "Start Content Caching",
                                systemImage: (cache?.activated ?? false) ? "stop.circle.fill" : "play.circle.fill"
                            )
                        }
                        .buttonStyle(BenchPrimaryButtonStyle(tint: (cache?.activated ?? false) ? .orange : .green, compact: true))
                        .disabled(mSeries.isUpdatingContentCache || (!(cache?.activated ?? false) && cannotActivate))

                        Button {
                            Task { await mSeries.checkContentCacheReachability() }
                        } label: {
                            Label(
                                mSeries.isTestingCacheReachability ? "Checking…" : "Verify Reachability",
                                systemImage: "antenna.radiowaves.left.and.right"
                            )
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .teal, compact: true))
                        .disabled(mSeries.isTestingCacheReachability || mSeries.isUpdatingContentCache)

                        Button {
                            Task { await mSeries.warmContentCache() }
                        } label: {
                            Label(
                                mSeries.isWarmingContentCache ? "Warming Cache…" : "Warm Cache",
                                systemImage: "flame.fill"
                            )
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))
                        .disabled(mSeries.isWarmingContentCache || mSeries.isUpdatingContentCache || !(cache?.active ?? false))

                        Button {
                            Task { await mSeries.fixThunderboltBridgeCaching() }
                        } label: {
                            Label("Fix Bridge NAT", systemImage: "network")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))
                        .disabled(mSeries.isUpdatingContentCache)

                        Menu {
                            Button {
                                Task { await mSeries.moveContentCacheToDrive(controller.activeDrivePath) }
                            } label: {
                                Label("Move Cache to Drive (\(controller.activeDrivePath))", systemImage: "externaldrive.fill")
                            }
                            .disabled(mSeries.isUpdatingContentCache)

                            if cache?.dataPathIsExternal == true {
                                Button {
                                    Task { await mSeries.moveContentCacheToInternalSSD() }
                                } label: {
                                    Label("Move Cache Back to Internal SSD", systemImage: "internaldrive")
                                }
                                .disabled(mSeries.isUpdatingContentCache)
                            }

                            Button {
                                Task { await mSeries.resetContentCacheDataPath() }
                            } label: {
                                Label("Reset Storage Path", systemImage: "arrow.counterclockwise")
                            }
                            .disabled(mSeries.isUpdatingContentCache)

                            Button(role: .destructive) {
                                activeAlert = .flushSharedCache
                            } label: {
                                Label("Flush Shared Cache", systemImage: "trash")
                            }
                            .disabled(mSeries.isUpdatingContentCache)

                            Divider()

                            Button {
                                mSeries.openInternetSharingSettings()
                            } label: {
                                Label("Open Internet Sharing Settings…", systemImage: "gear")
                            }

                            Button {
                                mSeries.openNetworkSettings()
                            } label: {
                                Label("Open Network Settings…", systemImage: "network")
                            }
                        } label: {
                            Label("Cache Tools", systemImage: "ellipsis.circle")
                        }
                        .controlSize(.small)

                        Button {
                            Task { await mSeries.refreshContentCacheStatus() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .disabled(mSeries.isUpdatingContentCache)
                        .accessibilityLabel("Refresh Content Caching status")
                        .help("Refresh Content Caching status")
                    }
                } else {
                    HStack(spacing: 8) {
                        Text("Auto-refreshing live Host Content Cache telemetry every few seconds.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            Task { await mSeries.refreshContentCacheStatus() }
                        } label: {
                            Label("Refresh Status", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .teal, compact: true))
                        .disabled(mSeries.isUpdatingContentCache)
                    }
                }
            }
            .padding(4)
        } label: {
            HStack(spacing: 8) {
                Label("Host OS Cache Accelerator (Apple Built-In AssetCacheManagerUtil)", systemImage: "bolt.shield.fill")
                    .font(.headline)
                pill("ZERO USB • ZERO .APP", color: .green)
                if !canControlCache {
                    pill("READ-ONLY", color: .teal)
                }
            }
        }
    }

    private func contentCacheAdaptiveModePill(mode: ContentCacheAdaptiveMode) -> some View {
        let (icon, color): (String, Color) = {
            switch mode {
            case .autoDefaultHost:
                return ("checkmark.shield.fill", .green)
            case .autoBindActiveRFC1918:
                return ("link.circle.fill", .blue)
            case .needsActiveRFC1918Interface:
                return ("exclamationmark.triangle.fill", .orange)
            }
        }()
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(mode.badgeTitle)
                .font(.caption.bold())
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
        .help(mode.detailDescription)
    }

    private func contentCacheBridgePill(activeBridges: [String], idleBridges: [String]) -> some View {
        let (icon, label, color): (String, String, Color) = {
            if !activeBridges.isEmpty {
                return ("checkmark.circle.fill", "Active Bridge (\(activeBridges.joined(separator: ", ")))", .green)
            }
            if !idleBridges.isEmpty {
                return ("cable.connector.horizontal", "Idle (\(idleBridges.joined(separator: ", "))) — connect USB-C cable & enable Internet Sharing", .orange)
            }
            return ("cable.connector.slash", "No Active Bridge — connect USB-C & enable Internet Sharing", .secondary)
        }()
        return HStack(spacing: 5) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(label)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
    }

    private func contentCacheInternetSharingPill(cache: ContentCacheStatus?) -> some View {
        let enabled = cache?.internetSharingEnabled ?? false
        let primary = cache?.internetSharingPrimaryInterface
        let devices = cache?.internetSharingDevices ?? []
        let label: String = {
            if enabled {
                let via = primary.map { " via \($0)" } ?? ""
                let toDev = devices.isEmpty ? "" : " → \(devices.joined(separator: ", "))"
                return "Internet Sharing ON\(via)\(toDev)"
            }
            return "Internet Sharing OFF (com.apple.nat)"
        }()
        return statusPill(ok: enabled, okText: label, badText: label)
    }

    private func contentCacheLifecyclePill(lifecycle: ContentCacheLifecycleState, port: Int, code: Int?) -> some View {
        let (icon, label, color): (String, String, Color) = {
            switch lifecycle {
            case .active:
                return ("checkmark.circle.fill", "Cache Active (Port \(port))", .green)
            case .starting:
                return ("hourglass.circle.fill", "Cache Starting…", .orange)
            case .registrationFailed:
                let suffix = code.map { " (HTTP \($0))" } ?? ""
                return ("xmark.octagon.fill", "Registration Failed\(suffix)", .red)
            case .inactive:
                return ("pause.circle.fill", "Content Cache Inactive", .secondary)
            }
        }()
        return HStack(spacing: 5) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(label)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
    }

    private var withoutDFUWorkflowACard: some View {
        GroupBox {
            DisclosureGroup(isExpanded: $showWorkflowA) {
                VStack(alignment: .leading, spacing: 8) {
                    Divider().padding(.vertical, 2)
                    Text("Use when the M-Series Mac already boots into macOS and you want a clean factory 'Hello' screen in ~2 minutes without reinstalling macOS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    stepLine("1", "On the target M-Series Mac, open System Settings → General → Transfer or Reset.")
                    stepLine("2", "Click 'Erase All Content and Settings' and authenticate with the admin password.")
                    stepLine("3", "Secure Enclave destroys encryption keys, keeps the Sealed System Volume intact, and reboots cleanly to 'Hello'.")
                }
            } label: {
                Label("Guide A — Instant Clean Wipe to 'Hello' (Bootable M-Series Mac)", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(4)
        }
    }

    private var withoutDFUWorkflowBCard: some View {
        GroupBox {
            DisclosureGroup(isExpanded: $showWorkflowB) {
                VStack(alignment: .leading, spacing: 8) {
                    Divider().padding(.vertical, 2)
                    Text("Clean macOS reinstall without DFU, USB, or .app installer — accelerated by Host Content Caching above.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    stepLine("1", "Start Content Caching & Fix Bridge NAT above, then share your internet to 'Thunderbolt Bridge' in Internet Sharing Settings.")
                    stepLine("2", "Connect a USB-C / Thunderbolt cable between Host and Target M-Series Mac.")
                    stepLine("3", "Power off Target Mac, then press & HOLD Power until 'Loading startup options' → Options → Continue.")
                    stepLine("4", "Optional wipe: Menu bar → Recovery Assistant → Erase Mac… → Erase Mac.")
                    stepLine("5", "Click 'Reinstall macOS' — downloads locally over Thunderbolt Bridge at high speed and finishes at 'Hello'.")
                }
            } label: {
                Label("Guide B — Clean macOS Reinstall via Recovery + Host Cache (No DFU)", systemImage: "arrow.down.circle.fill")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(4)
        }
    }

    // MARK: - Helper Subviews & File Import

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func stepLine(_ num: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(num)
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Color.indigo)
                .clipShape(Circle())
            Text(text)
                .font(.caption)
                .textSelection(.enabled)
        }
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func statusPill(ok: Bool, okText: String, badText: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
            Text(ok ? okText : badText)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background((ok ? Color.green : Color.orange).opacity(0.1))
        .clipShape(Capsule())
    }

    private func chooseLocalIPSWFiles() {
        let panel = NSOpenPanel()
        panel.title = "Import Apple Silicon .ipsw Restore Images"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if let ipswType = UTType(filenameExtension: "ipsw") {
            panel.allowedContentTypes = [ipswType]
        }
        if panel.runModal() == .OK {
            let urls = panel.urls
            Task {
                await mSeries.importIPSWs(urls: urls, toDrive: controller.activeDrivePath)
            }
        }
    }

    private func handleDroppedIPSWs(_ providers: [NSItemProvider]) -> Bool {
        let urlProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !urlProviders.isEmpty else { return false }

        for provider in urlProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let droppedURL: URL?
                if let data = item as? Data {
                    droppedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    droppedURL = url
                } else {
                    droppedURL = nil
                }
                guard let url = droppedURL, url.pathExtension.lowercased() == "ipsw" else { return }
                Task { @MainActor in
                    await mSeries.importIPSWs(urls: [url], toDrive: controller.activeDrivePath)
                }
            }
        }
        return true
    }
}
