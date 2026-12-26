//
//  IntelT2DFURestoreView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum T2ConfirmDialog {
    case restoreDevice(IntelT2Device)
    case reviveDevice(IntelT2Device)
    case deleteIPSW(IPSWImageInfo)
    case batchRestore

    var title: String {
        switch self {
        case .restoreDevice:
            return "Confirm Intel T2 DFU Restore?"
        case .reviveDevice:
            return "Confirm Intel T2 DFU Revive?"
        case .deleteIPSW:
            return "Delete Local BridgeOS IPSW?"
        case .batchRestore:
            return "Batch Restore All Connected Intel T2 Macs?"
        }
    }
}

struct IntelT2DFURestoreView: View {
    @Bindable var controller: AppController

    @State private var showingImportSheet = false
    @State private var activeConfirmDialog: T2ConfirmDialog?
    @State private var showDFUKeyGuide = false
    @State private var showPortReference = false
    @State private var showLocalIPSWs = false
    @State private var portSearchText = ""
    @State private var liveHeroScrollTrigger = 0
    @State private var pendingCancelJob: IntelT2JobState?
    @State private var dismissedSafeToUnplugJobIDs: Set<UUID> = []
    @State private var focusedBarcodeECID: String?
    @State private var barcodeFeedbackBanner: String?
    @State private var useForensicConsoleStream: Bool = false
    @State private var forensicFilterMode: DFUConsoleFilterMode = .all
    @State private var forensicSearchText: String = ""
    @State private var showDiagnosisEvidence: Bool = false

    private var canRunInternetRecoveryRescue: Bool {
        controller.auth.hasPermission(.internetRecoveryRescue)
            && controller.auth.hasPermission(.runRestore)
    }

    private var t2DFUExecutionBlockReason: String? {
        guard !controller.dryRunMode else { return nil }
        if t2.readiness?.cfgutilPath == nil {
            return "Apple Configurator CLI (cfgutil) is not installed — install Apple Configurator to enable T2 DFU Restore & Revive."
        }
        if let activeLog = t2.hostConflictStatus.finderActiveRestoreLogPath {
            let name = URL(fileURLWithPath: activeLog).lastPathComponent
            return "Finder is actively restoring a Mac (\(name)) — wait for Finder to finish before starting T2 DFU."
        }
        if !t2.blockAppleConfiguratorGUI && (t2.readiness?.appleConfiguratorAppRunning == true || t2.hostConflictStatus.configuratorGUIRunning) {
            return "Apple Configurator GUI is open and locks USB DFU devices — click 'Quit Configurator GUI' or enable Host Conflict Guard above before flashing."
        }
        if t2.readiness?.tssReachable == false {
            return "Apple TSS signing server is unreachable — connect to the internet to sign BridgeOS firmware."
        }
        return nil
    }

    private var t2: IntelT2DFUController { controller.intelT2DFU }

    private var completedSafeToUnplugJobs: [IntelT2JobState] {
        t2.jobs.filter { !$0.isRunning && !$0.didFail && !dismissedSafeToUnplugJobIDs.contains($0.id) }
    }

    var body: some View {
        mainScrollContent
            .navigationTitle("Intel T2 DFU (BridgeOS)")
            .toolbar {
                ToolbarItemGroup {
                    Button {
                        controller.internetRecoveryRescue.openWizard(origin: .intelT2DFU, app: controller)
                    } label: {
                        Label(
                            controller.internetRecoveryRescue.isActive ? "Active Rescue…" : "Rescue Stuck Mac",
                            systemImage: "wand.and.stars.inverse"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.pink)
                    .disabled(!canRunInternetRecoveryRescue)
                    .help(
                        canRunInternetRecoveryRescue
                            ? "Automated T2 DFU → ECID Lock → TDM Rescue Wizard for Macs stuck on Internet Recovery globe / -2003F / -1008F."
                            : "Requires Internet Recovery Rescue and Restore Execution permissions."
                    )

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
                        Task { await t2.refreshAll(drivePath: controller.activeDrivePath, checkRemoteFeed: false) }
                    } label: {
                        Label(t2.isScanningDevices ? "Scanning…" : "Refresh T2", systemImage: "arrow.clockwise")
                    }
                    .disabled(t2.isScanningDevices)
                }
            }
            .onAppear {
                consumePendingT2BarcodeIfNeeded()
            }
            .onChange(of: controller.pendingBarcodeDispatch) { _, _ in
                consumePendingT2BarcodeIfNeeded()
            }
            .onChange(of: t2.devices) { _, newDevices in
                let validECIDs = Set(newDevices.map(\.ecid))
                if let focused = focusedBarcodeECID, !validECIDs.contains(focused) {
                    focusedBarcodeECID = nil
                }
            }
            .task {
                if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                    await t2.refreshAll(drivePath: controller.activeDrivePath, checkRemoteFeed: t2.lastFirmwareCheck == nil)
                }
            }
            .fileImporter(
                isPresented: $showingImportSheet,
                allowedContentTypes: [UTType(filenameExtension: "ipsw") ?? .data],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    Task { await t2.importLocalIPSW(from: first, drivePath: controller.activeDrivePath) }
                }
            }
            .confirmationDialog(
                activeConfirmDialog?.title ?? "",
                isPresented: Binding(
                    get: { activeConfirmDialog != nil },
                    set: { if !$0 { activeConfirmDialog = nil } }
                ),
                titleVisibility: .visible,
                presenting: activeConfirmDialog
            ) { dialog in
                switch dialog {
                case .restoreDevice(let dev):
                    Button("Erase SSD & Restore BridgeOS on \(dev.displayName)", role: .destructive) {
                        activeConfirmDialog = nil
                        liveHeroScrollTrigger += 1
                        t2.startT2Operation(
                            for: dev,
                            operation: .dfuRestore,
                            ipsw: t2.selectedIPSW,
                            drivePath: controller.activeDrivePath,
                            dryRun: controller.dryRunMode,
                            portLabel: controller.displayPortLabel(forDiskOrECID: dev.ecid)
                        ) {
                            await controller.refreshAuditLogs()
                        }
                    }
                    Button("Cancel", role: .cancel) { activeConfirmDialog = nil }
                case .reviveDevice(let dev):
                    Button("Revive BridgeOS on \(dev.displayName)") {
                        activeConfirmDialog = nil
                        liveHeroScrollTrigger += 1
                        t2.startT2Operation(
                            for: dev,
                            operation: .dfuRevive,
                            ipsw: t2.selectedIPSW,
                            drivePath: controller.activeDrivePath,
                            dryRun: controller.dryRunMode,
                            portLabel: controller.displayPortLabel(forDiskOrECID: dev.ecid)
                        ) {
                            await controller.refreshAuditLogs()
                        }
                    }
                    Button("Cancel", role: .cancel) { activeConfirmDialog = nil }
                case .deleteIPSW(let ipsw):
                    Button("Delete \(ipsw.fileName)", role: .destructive) {
                        activeConfirmDialog = nil
                        Task { await t2.deleteLocalIPSW(ipsw, drivePath: controller.activeDrivePath) }
                    }
                    Button("Cancel", role: .cancel) { activeConfirmDialog = nil }
                case .batchRestore:
                    Button("Erase & Restore All (\(t2.devices.count)) T2 Macs", role: .destructive) {
                        activeConfirmDialog = nil
                        liveHeroScrollTrigger += 1
                        t2.startBatchOperation(
                            operation: .dfuRestore,
                            ipsw: t2.selectedIPSW,
                            drivePath: controller.activeDrivePath,
                            dryRun: controller.dryRunMode
                        ) {
                            await controller.refreshAuditLogs()
                        }
                    }
                    Button("Cancel", role: .cancel) { activeConfirmDialog = nil }
                }
            } message: { dialog in
                switch dialog {
                case .restoreDevice:
                    Text("T2 DFU Restore flashes fresh Apple BridgeOS firmware and cryptographically wipes the internal SSD. Afterward, hold 'T' to enter Target Disk Mode and restore macOS — your exact Mac model will be auto-selected.")
                case .reviveDevice:
                    Text("Revive updates Apple BridgeOS firmware without wiping internal SSD data. Keep USB-C connected until completion.")
                case .deleteIPSW:
                    Text("This removes the cached BridgeOS IPSW from \(controller.activeDrivePath)/ipsw/intel-t2/.")
                case .batchRestore:
                    Text("Runs parallel ECID-targeted BridgeOS DFU Restore on all connected cfgutil-ready Intel T2 Macs simultaneously.")
                }
            }
            .alert(
                "Abort Active Intel T2 DFU Operation?",
                isPresented: Binding(
                    get: { pendingCancelJob != nil },
                    set: { if !$0 { pendingCancelJob = nil } }
                ),
                presenting: pendingCancelJob
            ) { job in
                Button("Keep Running (Recommended)", role: .cancel) { pendingCancelJob = nil }
                Button("Force Cancel T2 DFU", role: .destructive) {
                    let target = job
                    pendingCancelJob = nil
                    t2.cancelJob(target)
                }
            } message: { job in
                Text("BridgeOS \(job.operation.displayTitle) on \(job.deviceDisplayName) is running (\(Int(job.progress * 100))% • Elapsed: \(job.formattedElapsed)). Cancelling mid-flash will require re-running T2 DFU Restore.")
            }
    }

    private var mainScrollContent: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    compactReadinessStrip
                        .id("t2LiveHeroAnchor")
                    hostConflictGuardCard
                    if controller.internetRecoveryRescue.isActive {
                        InlineNoticeBar(
                            icon: "wand.and.stars.inverse",
                            message: "Internet Recovery Rescue Active — \(controller.internetRecoveryRescue.stage.title)",
                            tint: .pink
                        ) {
                            Button("Open Active Rescue") {
                                controller.internetRecoveryRescue.openWizard(origin: .intelT2DFU, app: controller)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.pink)
                            .controlSize(.small)
                            .disabled(!canRunInternetRecoveryRescue)
                        }
                    }
                    if !completedSafeToUnplugJobs.isEmpty {
                        ForEach(completedSafeToUnplugJobs.prefix(2)) { job in
                            t2SafeToUnplugBanner(for: job)
                        }
                    }
                    if let handoff = t2.lastCompletedT2ModelForTDMHandoff {
                        postDFUTDMHandoffCard(model: handoff)
                    }
                    if !t2.jobs.isEmpty || t2.isDownloadingFirmware || t2.firmwareDownloadResult != nil {
                        t2LiveProgressHero(scrollProxy: scrollProxy)
                    }
                    connectedDevicesCard
                    dfuEntryToolsCard
                    if controller.auth.hasPermission(.backupAndImageLibrary) {
                        autoFirmwareEngineCard
                    } else {
                        standardUserBridgeOSImageCard
                    }
                    if !t2.jobs.isEmpty {
                        liveJobsAndConsoleCard
                            .id("t2LiveConsoleAnchor")
                    }
                }
                .padding(18)
            }
            .onChange(of: liveHeroScrollTrigger) { _, _ in
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("t2LiveHeroAnchor", anchor: .top)
                }
            }
            .onChange(of: t2.isDownloadingFirmware) { _, isDownloading in
                if isDownloading {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        scrollProxy.scrollTo("t2LiveHeroAnchor", anchor: .top)
                    }
                }
            }
        }
    }

    // MARK: - High-Visibility SAFE TO UNPLUG Banner

    private func t2SafeToUnplugBanner(for job: IntelT2JobState) -> some View {
        let isRestore = job.operation == .dfuRestore
        let headline = isRestore
            ? "SAFE TO UNPLUG — BridgeOS Restored (Hold 'T' for TDM)"
            : "SAFE TO UNPLUG — BridgeOS Revive Complete"
        let resolvedPort = (job.portLabel?.isEmpty == false ? job.portLabel : controller.displayPortLabel(forDiskOrECID: job.ecid))
        let resolvedSerial = job.targetSerial?.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle: String = {
            var parts = [job.deviceDisplayName]
            if let port = resolvedPort, !port.isEmpty {
                parts.append(port)
            }
            if let serial = resolvedSerial, !serial.isEmpty {
                parts.append("S/N \(serial)")
            }
            if let m = job.matchedModel {
                parts.append("\(m.macModelIdentifier) (\(m.aNumber))")
            }
            parts.append(job.ipswLabel)
            parts.append("Elapsed \(job.formattedElapsed)")
            return parts.joined(separator: " • ")
        }()

        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    safeToUnplugBadgeAndDetails(job: job, headline: headline, subtitle: subtitle)
                    Spacer(minLength: 8)
                    safeToUnplugActions(job: job, isRestore: isRestore)
                }
                VStack(alignment: .leading, spacing: 10) {
                    safeToUnplugBadgeAndDetails(job: job, headline: headline, subtitle: subtitle)
                    HStack(spacing: 8) {
                        safeToUnplugActions(job: job, isRestore: isRestore)
                        Spacer()
                    }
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

    private func safeToUnplugBadgeAndDetails(job: IntelT2JobState, headline: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color.green)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(headline)
                        .font(.headline.bold())
                        .foregroundStyle(.green)
                    if let port = (job.portLabel?.isEmpty == false ? job.portLabel : controller.displayPortLabel(forDiskOrECID: job.ecid)), !port.isEmpty {
                        StatusPill(text: port, icon: "cable.connector.horizontal", tint: .teal)
                    }
                    if let serial = job.targetSerial, !serial.isEmpty {
                        StatusPill(text: "S/N \(serial)", icon: "barcode", tint: .indigo)
                    }
                    if job.isDryRun {
                        StatusPill(text: "DRY-RUN", tint: .orange)
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
        }
    }

    @ViewBuilder
    private func safeToUnplugActions(job: IntelT2JobState, isRestore: Bool) -> some View {
        let qrButtonTitle: String = {
            if let serial = job.targetSerial, !serial.isEmpty {
                return "Print QR (\(serial))"
            }
            return "Print QC QR Sticker"
        }()
        Button {
            printT2QCLabel(for: job)
        } label: {
            Label(qrButtonTitle, systemImage: "qrcode")
        }
        .buttonStyle(BenchSecondaryButtonStyle(tint: .green, compact: true))

        if isRestore {
            Button {
                controller.selectedSection = .tdmRestore
            } label: {
                Label("Open Intel TDM →", systemImage: "bolt.horizontal.circle.fill")
            }
            .buttonStyle(BenchPrimaryButtonStyle(tint: .green, compact: true))
        }

        Button {
            dismissedSafeToUnplugJobIDs.insert(job.id)
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss Safe to Unplug banner for \(job.deviceDisplayName)")
        .help("Dismiss banner")
    }

    private func printT2QCLabel(for job: IntelT2JobState) {
        let durationSec = max(1, Int((job.completedAt ?? Date()).timeIntervalSince(job.startedAt)))
        let opUser = controller.auth.currentUsername.isEmpty ? "tech" : controller.auth.currentUsername
        let pairedSerial = job.targetSerial?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSerial = (pairedSerial?.isEmpty == false) ? pairedSerial! : "ECID-\(job.ecid)"
        let resolvedPort = (job.portLabel?.isEmpty == false ? job.portLabel : controller.displayPortLabel(forDiskOrECID: job.ecid))
        var noteParts = ["ECID=\(job.ecid)"]
        if let port = resolvedPort, !port.isEmpty {
            noteParts.append("Port=\(port)")
        }
        noteParts.append("Operator=\(opUser)")

        let entry = AuditLogEntry(
            id: job.id,
            timestamp: ISO8601DateFormatter().string(from: job.completedAt ?? Date()),
            mode: job.operation.rawValue,
            serial: resolvedSerial,
            modelID: job.matchedModel?.macModelIdentifier ?? "Intel-T2",
            modelName: job.deviceDisplayName,
            cpu: "Intel T2",
            ramGB: "",
            ssd: "Internal SSD",
            smart: "Verified",
            batteryCycles: "",
            image: job.ipswLabel,
            osLabel: job.operation == .dfuRestore ? "BridgeOS DFU Restore" : "BridgeOS DFU Revive",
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

    private func t2LiveProgressHero(scrollProxy: ScrollViewProxy) -> some View {
        var items: [OperationHeroItem] = []

        if t2.isDownloadingFirmware || t2.firmwareDownloadResult != nil {
            let dlTitle = t2.firmwareDownloadTitle.isEmpty ? "BridgeOS IPSW Download" : t2.firmwareDownloadTitle
            let dlSub = t2.isDownloadingFirmware
                ? (t2.firmwareDownloadStep.isEmpty ? "Downloading signed BridgeOS IPSW..." : t2.firmwareDownloadStep)
                : (t2.firmwareDownloadResult ?? "Completed")
            let dlStage = OperationStageMapper.ipswDownloadStageIndex(
                step: t2.firmwareDownloadStep,
                progress: t2.firmwareDownloadProgress,
                isRunning: t2.isDownloadingFirmware,
                didFail: t2.firmwareDownloadDidFail
            )
            items.append(
                OperationHeroItem(
                    id: "t2-bridgeos-download",
                    title: dlTitle,
                    subtitle: dlSub,
                    progress: t2.isDownloadingFirmware ? t2.firmwareDownloadProgress : (t2.firmwareDownloadDidFail ? t2.firmwareDownloadProgress : 1.0),
                    isRunning: t2.isDownloadingFirmware,
                    isDryRun: false,
                    didFail: t2.firmwareDownloadDidFail,
                    startedAt: t2.firmwareDownloadStartedAt,
                    completedAt: t2.firmwareDownloadCompletedAt,
                    accentColor: .orange,
                    stages: OperationStageMapper.bridgeOSDownloadStages,
                    activeStageIndex: dlStage,
                    onCancel: t2.isDownloadingFirmware ? { t2.cancelFirmwareDownload() } : nil
                )
            )
        }

        let running = t2.jobs.filter(\.isRunning)
        let displayedJobs = running.isEmpty ? Array(t2.jobs.prefix(2)) : running
        for job in displayedJobs {
            let opTitle = job.operation == .dfuRestore ? "Intel T2 DFU Restore" : "Intel T2 DFU Revive"
            let stepLine = job.isRunning
                ? (job.currentStep.isEmpty ? "Working..." : job.currentStep)
                : (job.resultSummary ?? "Completed")
            let stages = OperationStageMapper.intelT2DFUStages(operation: job.operation)
            let stageIdx = OperationStageMapper.intelT2DFUStageIndex(
                operation: job.operation,
                step: job.currentStep,
                progress: job.progress,
                isRunning: job.isRunning,
                didFail: job.didFail
            )
            let resolvedPort = (job.portLabel?.isEmpty == false ? job.portLabel : controller.displayPortLabel(forDiskOrECID: job.ecid))
            let titleTags: String = {
                var tags: [String] = []
                if let port = resolvedPort, !port.isEmpty { tags.append(port) }
                if let serial = job.targetSerial, !serial.isEmpty { tags.append("S/N \(serial)") }
                return tags.isEmpty ? "" : " [\(tags.joined(separator: " • "))]"
            }()
            items.append(
                OperationHeroItem(
                    id: job.id.uuidString,
                    title: "\(opTitle) -> \(job.deviceDisplayName)\(titleTags)",
                    subtitle: stepLine,
                    progress: job.progress,
                    isRunning: job.isRunning,
                    isDryRun: job.isDryRun,
                    didFail: job.didFail,
                    isLikelyPostFlashSuccess: job.isLikelyPostFlashSuccess,
                    startedAt: job.startedAt,
                    completedAt: job.completedAt,
                    accentColor: .orange,
                    stages: stages,
                    activeStageIndex: stageIdx,
                    targetScreenHint: OperationStageMapper.intelT2TargetScreenHint(
                        operation: job.operation,
                        stageIndex: stageIdx,
                        isRunning: job.isRunning,
                        didFail: job.didFail
                    ),
                    onCancel: job.isRunning ? {
                        if job.isDryRun {
                            t2.cancelJob(job)
                        } else {
                            pendingCancelJob = job
                        }
                    } : nil,
                    onSelect: { t2.selectedJobID = job.id },
                    onPrintQRSticker: (!job.isRunning && !job.didFail && !job.isDryRun) ? {
                        printT2QCLabel(for: job)
                    } : nil
                )
            )
        }

        return LiveOperationProgressHeroSection(
            runningTitle: "Live Intel T2 DFU Progress — Real-Time BridgeOS Telemetry",
            completedTitle: "Latest Intel T2 DFU Result",
            accentColor: .orange,
            items: items,
            onViewConsole: (controller.auth.hasPermission(.liveConsole) && !t2.jobs.isEmpty) ? {
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("t2LiveConsoleAnchor", anchor: .top)
                }
            } : nil
        )
    }

    // MARK: - Compact Readiness Strip (Responsive at 980–1100px)

    private var compactReadinessStrip: some View {
        let r = t2.readiness
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    readinessPillsContent(r: r)
                    Spacer(minLength: 6)
                    quitConfiguratorButtonIfNeeded(r: r)
                }
                VStack(alignment: .leading, spacing: 6) {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 165), spacing: 8, alignment: .leading)],
                        alignment: .leading,
                        spacing: 6
                    ) {
                        readinessPillsContent(r: r)
                    }
                    quitConfiguratorButtonIfNeeded(r: r)
                }
            }

            if let msg = t2.statusMessage, !msg.isEmpty {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func readinessPillsContent(r: AppleSiliconReadinessStatus?) -> some View {
        StatusPill(
            text: (r?.cfgutilPath != nil) ? "cfgutil Ready" : "Install Apple Configurator",
            icon: (r?.cfgutilPath != nil) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            tint: (r?.cfgutilPath != nil) ? .green : .orange
        )
        StatusPill(
            text: (r?.tssReachable == true) ? "TSS Online" : "TSS Offline",
            icon: (r?.tssReachable == true) ? "network" : "wifi.slash",
            tint: (r?.tssReachable == true) ? .green : .red
        )
        StatusPill(
            text: controller.isZeroPromptAccessActive ? "Zero-Prompt ON" : "Standard Auth",
            icon: controller.isZeroPromptAccessActive ? "bolt.shield.fill" : "lock.shield",
            tint: controller.isZeroPromptAccessActive ? .green : .secondary
        )
        StatusPill(text: "16 T2 Models • CPID 0x8012", icon: "cpu.fill", tint: .orange)
    }

    @ViewBuilder
    private func quitConfiguratorButtonIfNeeded(r: AppleSiliconReadinessStatus?) -> some View {
        if r?.appleConfiguratorAppRunning == true {
            Button {
                Task { await t2.quitAppleConfiguratorApp() }
            } label: {
                Label("Quit Configurator GUI", systemImage: "xmark.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
        }
    }

    // MARK: - Capability A: Host Conflict Guard Checkboxes Card

    private var hostConflictGuardCard: some View {
        let status = t2.hostConflictStatus
        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                FlowLayout(spacing: 12, lineSpacing: 6) {
                    Toggle("Block Apple Configurator GUI during DFU", isOn: Bindable(t2).blockAppleConfiguratorGUI)
                        .toggleStyle(.checkbox)
                        .font(.caption.weight(.medium))

                    Toggle("Guard against Finder DFU takeover (AMPDevicesAgent / devicesui)", isOn: Bindable(t2).guardFinderDFUTakeover)
                        .toggleStyle(.checkbox)
                        .font(.caption.weight(.medium))
                }

                FlowLayout(spacing: 6, lineSpacing: 6) {
                    if status.finderActiveRestoreLogPath != nil {
                        StatusPill(text: "Finder Active Restore Detected!", icon: "exclamationmark.octagon.fill", tint: .red)
                    }
                    if status.configuratorGUIRunning {
                        StatusPill(
                            text: t2.blockAppleConfiguratorGUI ? "Configurator GUI Open (Auto-Quit on Start)" : "Configurator GUI Open (Conflict!)",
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
                        t2.refreshHostConflictStatus()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))

                    if status.isFinderDiscoverySuspended || status.hasAnyConflict {
                        Button {
                            t2.releaseFinderAndConfiguratorGuards()
                        } label: {
                            Label("Release / Restore Finder Agent", systemImage: "arrow.uturn.backward.circle")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                        .help("Restore suspended Finder AMPDeviceDiscoveryAgent and clear Host DFU guards.")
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

    // MARK: - Built-In Auto-Firmware Engine Card (BridgeOS)

    private var autoFirmwareEngineCard: some View {
        let needsDownload = t2.lastFirmwareCheck?.updateAvailable == true || t2.localIPSWs.isEmpty
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 10) {
                        autoFirmwareHeaderInfo
                        Spacer(minLength: 8)
                        autoFirmwareActionButtons(needsDownload: needsDownload)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        autoFirmwareHeaderInfo
                        autoFirmwareActionButtons(needsDownload: needsDownload)
                    }
                }

                if !t2.localIPSWs.isEmpty {
                    DisclosureGroup("Manage Local BridgeOS IPSWs (\(t2.localIPSWs.count))", isExpanded: $showLocalIPSWs) {
                        VStack(alignment: .leading, spacing: 6) {
                            Divider().padding(.vertical, 2)
                            ForEach(t2.localIPSWs) { ipsw in
                                let isSelected = (t2.selectedIPSW?.id == ipsw.id)
                                HStack(spacing: 10) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isSelected ? .green : .secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ipsw.displayLabel)
                                            .font(.callout.weight(isSelected ? .semibold : .regular))
                                        Text("\(ipsw.fileName) • \(ipsw.formattedSize)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    if !isSelected {
                                        Button("Select") {
                                            t2.selectedIPSWID = ipsw.id
                                        }
                                        .controlSize(.small)
                                    } else {
                                        StatusPill(text: "ACTIVE", tint: .green)
                                    }
                                    Button(role: .destructive) {
                                        activeConfirmDialog = .deleteIPSW(ipsw)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .disabled(t2.hasRunningJob || t2.isDownloadingFirmware)
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Delete \(ipsw.fileName)")
                                    .help(
                                        (t2.hasRunningJob || t2.isDownloadingFirmware)
                                            ? "Cannot delete BridgeOS IPSW while a T2 DFU job or firmware download is running."
                                            : "Delete BridgeOS IPSW"
                                    )
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            .padding(6)
        }
    }

    private var autoFirmwareHeaderInfo: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text("BridgeOS Firmware")
                    .font(.headline)
                if let sel = t2.selectedIPSW {
                    StatusPill(text: "\(sel.displayLabel) • Ready", icon: "checkmark.seal.fill", tint: .green)
                } else {
                    StatusPill(text: "Download Required", icon: "arrow.down.circle", tint: .orange)
                }
            }

            if let check = t2.lastFirmwareCheck {
                Text("\(check.statusSummary) • \(check.feedSourceLabel)")
                    .font(.caption)
                    .foregroundStyle(check.updateAvailable ? .orange : .secondary)
            } else {
                Text("Auto-selects the newest verified BridgeOS IPSW (~740 MB) in \(controller.activeDrivePath)/ipsw/intel-t2/.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func autoFirmwareActionButtons(needsDownload: Bool) -> some View {
        let canModifyLibrary = controller.auth.hasPermission(.backupAndImageLibrary)
        return HStack(spacing: 6) {
            Button {
                Task { await t2.checkForLatestBridgeOSFirmware(drivePath: controller.activeDrivePath) }
            } label: {
                Label(t2.isCheckingFirmware ? "Checking…" : "Check", systemImage: "arrow.triangle.2.circlepath")
            }
            .controlSize(.small)
            .disabled(t2.isCheckingFirmware || t2.isDownloadingFirmware)

            if needsDownload {
                Button {
                    Task { await t2.downloadLatestAndAutoSelect(drivePath: controller.activeDrivePath) }
                } label: {
                    Label(t2.isDownloadingFirmware ? "Downloading…" : "Download Latest", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .disabled(!canModifyLibrary || t2.isDownloadingFirmware || t2.isCheckingFirmware)
                .help(canModifyLibrary ? "Download latest officially signed BridgeOS IPSW" : "Requires Backup & Image Library permission.")
            } else {
                Button {
                    Task { await t2.downloadLatestAndAutoSelect(drivePath: controller.activeDrivePath) }
                } label: {
                    Label("Re-Verify", systemImage: "arrow.clockwise.circle")
                }
                .controlSize(.small)
                .disabled(!canModifyLibrary || t2.isDownloadingFirmware || t2.isCheckingFirmware)
                .help(canModifyLibrary ? "Re-verify and download latest BridgeOS IPSW if updated" : "Requires Backup & Image Library permission.")
            }

            Button {
                showingImportSheet = true
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .controlSize(.small)
            .disabled(!canModifyLibrary || t2.isDownloadingFirmware)
        }
    }

    // MARK: - Standard User Read-Only BridgeOS Restore Image Card

    private var standardUserBridgeOSImageCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 10) {
                        standardUserBridgeOSInfo
                        Spacer(minLength: 8)
                        standardUserBridgeOSButtons
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        standardUserBridgeOSInfo
                        standardUserBridgeOSButtons
                    }
                }

                if t2.localIPSWs.count > 1 {
                    HStack(spacing: 8) {
                        Text("Active BridgeOS IPSW:")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Picker("Active BridgeOS IPSW", selection: Binding(
                            get: { t2.selectedIPSW?.id ?? "" },
                            set: { newID in
                                if !newID.isEmpty {
                                    t2.selectedIPSWID = newID
                                }
                            }
                        )) {
                            ForEach(t2.localIPSWs) { ipsw in
                                Text("\(ipsw.displayLabel) — \(ipsw.fileName) (\(ipsw.formattedSize))")
                                    .tag(ipsw.id)
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel("Active BridgeOS IPSW")
                        .controlSize(.small)
                        .frame(maxWidth: 460)
                    }
                }
            }
            .padding(6)
        }
    }

    private var standardUserBridgeOSInfo: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text("BridgeOS Restore Image (.ipsw)")
                    .font(.headline)
                if let sel = t2.selectedIPSW {
                    StatusPill(text: "\(sel.displayLabel) • \(sel.formattedSize)", icon: "checkmark.seal.fill", tint: .green)
                } else {
                    StatusPill(text: "No Local BridgeOS IPSW", icon: "arrow.down.circle", tint: .orange)
                }
            }

            if let sel = t2.selectedIPSW {
                Text("Active firmware for Intel T2 DFU Revive & Erase/Restore: \(sel.fileName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("No cached BridgeOS IPSW found on the bench drive. Download the latest signed official Apple BridgeOS IPSW (~740 MB) or rescan.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var standardUserBridgeOSButtons: some View {
        HStack(spacing: 8) {
            Button {
                Task { await t2.refreshAll(drivePath: controller.activeDrivePath, checkRemoteFeed: false) }
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
            .disabled(t2.isDownloadingFirmware)

            if t2.localIPSWs.isEmpty && controller.auth.hasPermission(.backupAndImageLibrary) {
                Button {
                    Task { await t2.downloadLatestAndAutoSelect(drivePath: controller.activeDrivePath) }
                } label: {
                    Label(
                        t2.isDownloadingFirmware ? "Downloading…" : "Download Official BridgeOS IPSW",
                        systemImage: "arrow.down.circle.fill"
                    )
                }
                .buttonStyle(BenchPrimaryButtonStyle(tint: .orange, compact: true))
                .disabled(t2.isDownloadingFirmware || t2.isCheckingFirmware)
            }

            Button {
                controller.selectedSection = .restoreImages
            } label: {
                Label("All Restore Images", systemImage: "opticaldiscdrive.fill")
            }
            .buttonStyle(BenchSecondaryButtonStyle(tint: .teal, compact: true))
        }
    }

    // MARK: - 1-Click VDM + T2 DFU Entry Tools (Responsive Wrapping at 980–1100px)

    private var dfuEntryToolsCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        vdmPrimaryControls
                        dfuCountdownControl
                        Spacer(minLength: 6)
                        dfuSecondaryGuideControls
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            vdmPrimaryControls
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 8) {
                            dfuCountdownControl
                            Spacer(minLength: 6)
                            dfuSecondaryGuideControls
                        }
                    }
                }

                if let banner = t2.vdmStatusBanner {
                    HStack(spacing: 8) {
                        if t2.isPollingPostVDM {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: t2.vdmStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(t2.vdmStatusIsError ? .orange : .green)
                        }
                        Text(banner)
                            .font(.caption)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background((t2.vdmStatusIsError ? Color.orange : Color.green).opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                }

                if showDFUKeyGuide {
                    Divider()

                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("T2 Laptops (MacBook Pro / Air 2018–2020)", systemImage: "laptopcomputer")
                                .font(.caption.bold())
                            Text("1. Plug USB-C data cable into left front-most port (closest to palm rest).\n2. Shut down → Press Power once → Immediately hold Left Control + Left Option + Right Shift + Power for 3s, then release Power and keep holding the 3 keys for 7s (screen stays black).")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 4) {
                            Label("T2 Desktops (iMac 2020, iMac Pro, Mac mini 2018, Mac Pro 2019)", systemImage: "desktopcomputer")
                                .font(.caption.bold())
                            Text("1. Plug USB-C data cable into rightmost rear port (or top port farthest from Power on Mac Pro).\n2. Unplug power → Hold Power button → Plug power back in while holding Power 3–10 seconds.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    DisclosureGroup("16-Model T2 DFU Port Reference", isExpanded: $showPortReference) {
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Filter by model ID, A-Number (e.g. A2179), iBridge2, or BDID…", text: $portSearchText)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                            let filtered = t2.models.filter { m in
                                portSearchText.isEmpty
                                    || m.macModelIdentifier.localizedCaseInsensitiveContains(portSearchText)
                                    || m.iBridgeIdentifier.localizedCaseInsensitiveContains(portSearchText)
                                    || m.marketingName.localizedCaseInsensitiveContains(portSearchText)
                                    || m.aNumber.localizedCaseInsensitiveContains(portSearchText)
                                    || m.bdidHex.localizedCaseInsensitiveContains(portSearchText)
                            }
                            ForEach(filtered) { m in
                                HStack {
                                    Text(m.macModelIdentifier)
                                        .font(.caption.monospaced().bold())
                                        .frame(width: 115, alignment: .leading)
                                    Text(m.aNumber)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.orange)
                                        .frame(width: 55, alignment: .leading)
                                    Text("\(m.iBridgeIdentifier) (\(m.bdidHex))")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 120, alignment: .leading)
                                    Text(m.dfuPortLocation)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            .padding(6)
        } label: {
            Label("Enter Intel T2 DFU Mode (USB-PD VDM & Hardware Guide)", systemImage: "cable.connector.horizontal")
                .font(.headline)
        }
    }

    @ViewBuilder
    private var vdmPrimaryControls: some View {
        if !t2.usbCPorts.isEmpty {
            Picker("Host USB-C Port", selection: Bindable(t2).selectedVDMPortRID) {
                ForEach(t2.usbCPorts) { port in
                    Text(port.displayLabel).tag(port.rid)
                }
            }
            .labelsHidden()
            .accessibilityLabel("Host USB-C Port")
            .frame(maxWidth: 240)
        }

        let canVDM = controller.auth.hasPermission(.appleSiliconVDM)

        Button {
            Task { await t2.runVDMAction(.enterDFU) }
        } label: {
            Label(
                t2.isRunningVDMAction ? "Triggering…" : "Put T2 into DFU (1-Click)",
                systemImage: "bolt.circle.fill"
            )
        }
        .buttonStyle(BenchPrimaryButtonStyle(tint: .indigo, compact: true))
        .disabled(!canVDM || t2.isRunningVDMAction || t2.readiness?.vdmHelperPath == nil)

        Button {
            Task { await t2.runVDMAction(.rebootTarget) }
        } label: {
            Label("Restart", systemImage: "restart.circle")
        }
        .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))
        .disabled(!canVDM || t2.isRunningVDMAction || t2.readiness?.vdmHelperPath == nil)
    }

    @ViewBuilder
    private var dfuCountdownControl: some View {
        if t2.dfuCountdownActive {
            Text("HOLD 3s: \(t2.dfuCountdownSeconds)")
                .font(.subheadline.monospacedDigit().bold())
                .foregroundStyle(.orange)
            Button("Stop") { t2.stopT2Countdown() }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .red, compact: true))
        } else if t2.dfuCountdownDetected {
            StatusPill(text: "T2 DFU Detected!", icon: "checkmark.circle.fill", tint: .green)
        } else {
            Button {
                t2.startT2LaptopDFUCountdown()
            } label: {
                Label("3s Timer", systemImage: "timer")
            }
            .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))
            .help("Start 3-second T2 keyboard combo countdown timer")
        }
    }

    @ViewBuilder
    private var dfuSecondaryGuideControls: some View {
        Button {
            controller.internetRecoveryRescue.openWizard(origin: .intelT2DFU, app: controller)
        } label: {
            Label(
                controller.internetRecoveryRescue.isActive ? "Active Rescue…" : "Rescue Stuck Mac",
                systemImage: "wand.and.stars.inverse"
            )
        }
        .buttonStyle(BenchPrimaryButtonStyle(tint: .pink, compact: true))
        .disabled(!canRunInternetRecoveryRescue)
        .help(
            canRunInternetRecoveryRescue
                ? "Automated Internet Recovery Rescue Wizard (DFU → ECID Lock → TDM Restore)"
                : "Requires Internet Recovery Rescue and Restore Execution permissions."
        )

        Button {
            withAnimation(.easeInOut(duration: 0.16)) { showDFUKeyGuide.toggle() }
        } label: {
            Label(showDFUKeyGuide ? "Hide Guide" : "Key & Port Guide", systemImage: "cable.connector.horizontal")
        }
        .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
    }

    // MARK: - Connected Intel T2 Macs

    private var connectedDevicesCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if t2.devices.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "laptopcomputer.and.iphone")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No Intel T2 Macs Detected in DFU / Recovery")
                            .font(.headline)
                        Text("Connect a T2 Mac (2017–2020) via standard USB-C data cable to the DFU port, use 'Put T2 Mac into DFU (1-Click)' or the 3-second T2 key combo, then click Refresh.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 520)
                        if t2.ignoredNonT2Count > 0 {
                            Text("Safely ignored \(t2.ignoredNonT2Count) non-T2 device(s) (M-Series Macs / iOS / Host MacBook).")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                } else {
                    if let blockReason = t2DFUExecutionBlockReason {
                        InlineNoticeBar(
                            icon: "exclamationmark.triangle.fill",
                            message: blockReason,
                            tone: .warning
                        )
                    }

                    if let feedback = barcodeFeedbackBanner {
                        InlineNoticeBar(
                            icon: "barcode.viewfinder",
                            message: feedback,
                            tone: .success
                        ) {
                            Button {
                                barcodeFeedbackBanner = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 8) {
                        Text("\(t2.devices.count) Intel T2 Mac\(t2.devices.count == 1 ? "" : "s") Ready")
                            .font(.subheadline.bold())
                        Spacer()
                        Button {
                            controller.isBarcodeScannerPresented = true
                        } label: {
                            Label("Scan Serial (⌘B)", systemImage: "barcode.viewfinder")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                        .help("Scan or enter a Mac serial/box barcode to pair with the active T2 DFU device (⌘B)")

                        if t2.devices.filter({ !$0.detectedViaNativeUSBOnly }).count >= 2 {
                            let canRunBatch = controller.auth.hasPermission(.runRestore)
                            Button {
                                activeConfirmDialog = .batchRestore
                            } label: {
                                Label("Batch Erase & Restore All T2 Macs", systemImage: "square.stack.3d.up.fill")
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: .red, compact: true))
                            .disabled(!canRunBatch || t2DFUExecutionBlockReason != nil || t2.hasRunningJob)
                            .help(
                                !canRunBatch
                                    ? "Restore execution permission is not enabled for your account."
                                    : (t2DFUExecutionBlockReason ?? "Erase & Restore BridgeOS on all cfgutil-ready connected Intel T2 Macs simultaneously.")
                            )
                        }
                    }

                    ForEach(t2.devices) { device in
                        let isBusy = t2.runningDeviceECIDs.contains(device.ecid)
                        VStack(alignment: .leading, spacing: 8) {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) {
                                    t2DeviceMetadata(device)
                                    Spacer(minLength: 8)
                                    t2DeviceActions(device, isBusy: isBusy)
                                }
                                VStack(alignment: .leading, spacing: 10) {
                                    t2DeviceMetadata(device)
                                    HStack(spacing: 8) {
                                        t2DeviceActions(device, isBusy: isBusy)
                                        Spacer()
                                    }
                                    .padding(.leading, 48)
                                }
                            }
                            t2DeviceSerialPairingRow(device, isBusy: isBusy)
                        }
                        .padding(10)
                        .background(
                            focusedBarcodeECID == device.ecid
                                ? Color.indigo.opacity(0.08)
                                : Color.secondary.opacity(0.06)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(
                                    focusedBarcodeECID == device.ecid ? Color.indigo.opacity(0.4) : Color.clear,
                                    lineWidth: 1
                                )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(6)
        } label: {
            HStack(spacing: 8) {
                Label("Connected Intel T2 Macs (iBridge2 / CPID 0x8012)", systemImage: "externaldrive.connected.to.line.below")
                    .font(.headline)
                Text("~2–5 min • BridgeOS DFU")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14))
                    .foregroundStyle(.orange)
                    .clipShape(Capsule())
            }
        }
    }

    private func t2DeviceMetadata(_ device: IntelT2Device) -> some View {
        HStack(spacing: 12) {
            Image(systemName: (device.matchedModel?.isLaptop ?? true) ? "laptopcomputer" : "desktopcomputer")
                .font(.title2)
                .foregroundStyle(device.bootState == .dfu ? .green : .orange)
                .frame(width: 36)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(device.displayName)
                        .font(.headline)
                    Text(device.bootState.rawValue.uppercased())
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((device.bootState == .dfu ? Color.green : Color.orange).opacity(0.18))
                        .foregroundStyle(device.bootState == .dfu ? .green : .orange)
                        .clipShape(Capsule())
                    if device.detectedViaNativeUSBOnly {
                        Text("USB CPID:8012 Probe")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.16))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())
                    }
                    if let portLabel = controller.displayPortLabel(forDiskOrECID: device.ecid)
                        ?? (!device.locationID.isEmpty ? controller.displayPortLabel(forDiskOrECID: device.locationID) : nil),
                       !portLabel.isEmpty {
                        StatusPill(text: portLabel, icon: "cable.connector.horizontal", tint: .teal)
                    }
                }
                Text(device.displaySubtitle)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if let m = device.matchedModel {
                    Text("Latest Compatible macOS for TDM Restore: macOS \(m.latestMacOSName) (\(m.latestMacOSMajor))")
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }
            }
        }
    }

    private func t2DeviceSerialPairingRow(_ device: IntelT2Device, isBusy: Bool) -> some View {
        let currentValue = t2.perECIDSerialInputs[device.ecid] ?? device.serialNumber
        let normalizedCurrent = SerialBarcodeNormalizer.normalize(currentValue)
        let isTargeted = (focusedBarcodeECID == device.ecid) || (focusedBarcodeECID == nil && t2.devices.first?.ecid == device.ecid)

        return HStack(spacing: 8) {
            Image(systemName: "barcode")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)

            TextField(
                "Pair Serial / Box Barcode (⌘B)…",
                text: Binding(
                    get: { t2.perECIDSerialInputs[device.ecid] ?? device.serialNumber },
                    set: { rawVal in
                        let normalized = SerialBarcodeNormalizer.normalize(rawVal)
                        if SerialBarcodeNormalizer.isPlausibleAppleSerial(normalized) {
                            _ = t2.pairSerial(normalized, for: device)
                        } else {
                            t2.perECIDSerialInputs[device.ecid] = rawVal.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                        }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .font(.caption.monospaced())
            .frame(maxWidth: 260)
            .disabled(isBusy)
            .onSubmit {
                let raw = t2.perECIDSerialInputs[device.ecid] ?? ""
                let paired = t2.pairSerial(raw, for: device)
                if !paired.isEmpty {
                    barcodeFeedbackBanner = "Paired Serial \(paired) → \(device.displayName)"
                }
            }

            if !normalizedCurrent.isEmpty && SerialBarcodeNormalizer.isPlausibleAppleSerial(normalizedCurrent) {
                StatusPill(text: "Paired: \(normalizedCurrent)", icon: "checkmark.circle.fill", tint: .green)
            }

            if t2.devices.count > 1 {
                Button {
                    focusedBarcodeECID = device.ecid
                } label: {
                    Text(isTargeted ? "⌘B Target" : "Target ⌘B")
                        .font(.caption2.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(isTargeted ? .indigo : .secondary)
                .help("Route next ⌘B barcode scan directly to this T2 Mac")
            }

            Spacer(minLength: 0)
        }
        .padding(.leading, 24)
    }

    private func consumePendingT2BarcodeIfNeeded() {
        guard let serial = controller.consumePendingBarcode(for: .intelT2DFU) else { return }
        let normalized = SerialBarcodeNormalizer.normalize(serial)
        guard !normalized.isEmpty else { return }

        let targetDevice: IntelT2Device? = {
            if let focused = focusedBarcodeECID,
               let match = t2.devices.first(where: { $0.ecid == focused }) {
                return match
            }
            return t2.devices.first
        }()

        if let target = targetDevice {
            let paired = t2.pairSerial(normalized, for: target)
            focusedBarcodeECID = target.ecid
            barcodeFeedbackBanner = "Paired Serial \(paired) → \(target.displayName) (ECID \(target.ecid))"
        } else {
            barcodeFeedbackBanner = "Scanned Serial \(normalized) — connect a T2 Mac in DFU mode, then rescan or paste to pair."
        }
    }

    @ViewBuilder
    private func t2DeviceActions(_ device: IntelT2Device, isBusy: Bool) -> some View {
        if isBusy {
            ProgressView().controlSize(.small)
            Text("Running...").font(.caption).foregroundStyle(.secondary)
        } else {
            let canRunDFU = controller.auth.hasPermission(.runRestore)
            let canExecuteDFU = canRunDFU && (controller.dryRunMode || (
                t2DFUExecutionBlockReason == nil
                && !device.detectedViaNativeUSBOnly
            ))
            Button {
                activeConfirmDialog = .reviveDevice(device)
            } label: {
                Label("Revive BridgeOS (Keep Data)", systemImage: "wrench.and.screwdriver.fill")
            }
            .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))
            .disabled(!canExecuteDFU)

            let disableHint: String = {
                if !canRunDFU { return "Restore execution permission is not enabled for your account." }
                if let block = t2DFUExecutionBlockReason { return block }
                if device.detectedViaNativeUSBOnly { return "Waiting for cfgutil USB enumeration — click Refresh T2 or reconnect cable." }
                return "Flash fresh Apple BridgeOS firmware & cryptographically erase internal SSD data."
            }()
            Button {
                activeConfirmDialog = .restoreDevice(device)
            } label: {
                Label("Erase Data & Restore BridgeOS", systemImage: "arrow.counterclockwise.circle.fill")
            }
            .buttonStyle(BenchPrimaryButtonStyle(tint: .red, compact: true))
            .disabled(!canExecuteDFU)
            .help(disableHint)
        }
    }

    // MARK: - Post-DFU TDM Handoff Banner

    private func postDFUTDMHandoffCard(model: IntelT2MacModel) -> some View {
        GroupBox {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    handoffInfo(model: model)
                    Spacer(minLength: 8)
                    handoffButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    handoffInfo(model: model)
                    HStack(spacing: 8) {
                        handoffButtons
                        Spacer()
                    }
                }
            }
            .padding(6)
        }
    }

    private func handoffInfo(model: IntelT2MacModel) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.title2)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 3) {
                Text("BridgeOS Restored for \(model.marketingName) (\(model.macModelIdentifier) • \(model.aNumber))")
                    .font(.subheadline.bold())
                Text("Next step: Hold 'T' while powering on this T2 Mac to enter Target Disk Mode. Its exact model & macOS \(model.latestMacOSName) DMG are already queued in Intel TDM Restore! (2-Step Panic Wipe: T2 DFU Restore cleared bridgeOS panic state; TDM Restore or TDM Panic Eraser clears Intel SSD panic logs.)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var handoffButtons: some View {
        Button("Dismiss") {
            t2.dismissHandoffBanner()
        }
        .buttonStyle(.borderless)
        .font(.caption)

        Button {
            controller.selectedSection = .tdmRestore
        } label: {
            Label("Open Intel TDM Restore →", systemImage: "arrow.right.circle.fill")
        }
        .buttonStyle(.borderedProminent)
        .tint(.green)
    }

    // MARK: - Live Jobs & Console

    private var liveJobsAndConsoleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if t2.jobs.contains(where: { !$0.isRunning }) {
                HStack {
                    Spacer()
                    Button {
                        t2.clearFinishedJobs()
                    } label: {
                        Label("Clear Finished Jobs", systemImage: "trash")
                    }
                    .controlSize(.small)
                }
            }

            if t2.jobs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(t2.jobs) { job in
                            let selected = (t2.selectedJob?.id == job.id)
                            Button {
                                t2.selectedJobID = job.id
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(job.isRunning ? Color.orange : (job.didFail ? Color.red : Color.green))
                                        .frame(width: 8, height: 8)
                                    let pillPort = (job.portLabel?.isEmpty == false ? job.portLabel : controller.displayPortLabel(forDiskOrECID: job.ecid))
                                    Text("\(job.deviceDisplayName)\(pillPort.map { " • \($0)" } ?? "")\(job.targetSerial.map { $0.isEmpty ? "" : " • \($0)" } ?? "") (\(Int(job.progress * 100))%)")
                                        .font(.caption.bold())
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(selected ? Color.orange.opacity(0.20) : Color.secondary.opacity(0.10))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if let job = t2.selectedJob {
                let jobPort = (job.portLabel?.isEmpty == false ? job.portLabel : controller.displayPortLabel(forDiskOrECID: job.ecid))
                let jobSerial = job.targetSerial?.trimmingCharacters(in: .whitespacesAndNewlines)
                let jobMetaSubtitle: String = {
                    var parts = [job.operation.displayTitle, job.ipswLabel]
                    if let port = jobPort, !port.isEmpty { parts.append(port) }
                    if let sn = jobSerial, !sn.isEmpty { parts.append("S/N \(sn)") }
                    return parts.joined(separator: " • ")
                }()

                HStack(spacing: 8) {
                    Text(job.deviceDisplayName)
                        .font(.subheadline.bold())
                    if let port = jobPort, !port.isEmpty {
                        StatusPill(text: port, icon: "cable.connector.horizontal", tint: .teal)
                    }
                    if let sn = jobSerial, !sn.isEmpty {
                        StatusPill(text: "S/N \(sn)", icon: "barcode", tint: .indigo)
                    }
                    Spacer()
                    if !job.isRunning && !job.didFail && !job.isDryRun {
                        Button {
                            printT2QCLabel(for: job)
                        } label: {
                            Label(
                                (jobSerial?.isEmpty == false) ? "Print QR (\(jobSerial!))" : "Print QC QR Sticker",
                                systemImage: "qrcode"
                            )
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .green, compact: true))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))

                if controller.auth.hasPermission(.liveConsole) {
                    let rawLines = t2.rawConsoleLines(for: job.id)
                    let displayedLines = useForensicConsoleStream
                        ? filteredT2ForensicLines(rawLines)
                        : job.consoleLines

                    VStack(alignment: .leading, spacing: 8) {
                        FlowLayout(spacing: 8, lineSpacing: 6) {
                            Picker("Console Mode", selection: $useForensicConsoleStream) {
                                Text("Clean Milestones (\(job.consoleLines.count))").tag(false)
                                Text("Forensic Millisecond Stream (\(rawLines.count))").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 370)

                            forensicSourceStatusPill(job.forensicSourceStatus)

                            if let logPath = job.forensicLogPath, !logPath.isEmpty {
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
                        }

                        if useForensicConsoleStream {
                            FlowLayout(spacing: 6, lineSpacing: 6) {
                                ForEach(DFUConsoleFilterMode.allCases) { mode in
                                    Button {
                                        forensicFilterMode = mode
                                    } label: {
                                        Text(mode.rawValue)
                                            .font(.caption2.weight(forensicFilterMode == mode ? .bold : .medium))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(forensicFilterMode == mode ? Color.orange.opacity(0.22) : Color.secondary.opacity(0.10))
                                            .foregroundStyle(forensicFilterMode == mode ? Color.orange : Color.primary)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }

                                TextField("Filter millisecond forensic stream…", text: $forensicSearchText)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .frame(minWidth: 180, maxWidth: 260)

                                StatusPill(
                                    text: "\(displayedLines.count) / \(rawLines.count) lines",
                                    icon: "line.3.horizontal.decrease.circle",
                                    tint: .secondary
                                )
                            }
                        }

                        ConsoleTerminalView(
                            title: useForensicConsoleStream
                                ? "Forensic Millisecond Stream — \(job.deviceDisplayName)"
                                : "Intel T2 DFU Console — \(job.deviceDisplayName)",
                            subtitle: jobMetaSubtitle,
                            lines: displayedLines,
                            rawLines: useForensicConsoleStream ? nil : (rawLines.isEmpty ? nil : rawLines),
                            emptyPlaceholder: useForensicConsoleStream
                                ? "Waiting for unredacted millisecond forensic stream (host.log / unified / cfgutil)..."
                                : "Waiting for Intel T2 BridgeOS output...",
                            isRunning: job.isRunning,
                            isDryRun: job.isDryRun,
                            didFail: job.didFail,
                            progress: job.progress,
                            currentStep: job.currentStep,
                            resultMessage: job.resultSummary,
                            startedAt: job.startedAt,
                            completedAt: job.completedAt,
                            accentColor: .orange,
                            showAwakeBadge: job.isRunning,
                            showProgressHero: false,
                            onCancel: job.isRunning ? {
                                if job.isDryRun {
                                    t2.cancelJob(job)
                                } else {
                                    pendingCancelJob = job
                                }
                            } : nil
                        )
                    }
                }

                if let diag = job.diagnosis {
                    let diagColor = faultCategoryTint(diag.category, isLikelyPostFlashSuccess: diag.isLikelyPostFlashSuccess)
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            FlowLayout(spacing: 6, lineSpacing: 4) {
                                Image(systemName: diag.isLikelyPostFlashSuccess ? "checkmark.circle.trianglebadge.exclamationmark" : "stethoscope")
                                    .foregroundStyle(diagColor)
                                Text("\(diag.code): \(diag.title)")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(diagColor)
                                StatusPill(text: diag.category.rawValue, icon: faultCategoryIcon(diag.category), tint: diagColor)
                            }
                            Text(diag.cause)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(Array(diag.recommendedSteps.enumerated()), id: \.offset) { idx, step in
                                Text("\(idx + 1). \(step)")
                                    .font(.caption)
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
                        }
                        .padding(6)
                    } label: {
                        Label("T2 DFU Deep Hardware vs. Firmware Diagnosis", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(diagColor)
                    }
                }
            }
        }
    }

    private func filteredT2ForensicLines(_ lines: [ConsoleLine]) -> [ConsoleLine] {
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

    private func statusPill(icon: String, label: String, color: Color) -> some View {
        Label(label, systemImage: icon)
            .font(.caption.bold())
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
