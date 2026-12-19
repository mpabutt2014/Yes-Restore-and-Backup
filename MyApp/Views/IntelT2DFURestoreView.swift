//
//  IntelT2DFURestoreView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct IntelT2DFURestoreView: View {
    @Bindable var controller: AppController

    @State private var showingImportSheet = false
    @State private var confirmRestoreDevice: IntelT2Device?
    @State private var confirmReviveDevice: IntelT2Device?
    @State private var pendingDeleteIPSW: IPSWImageInfo?
    @State private var confirmBatchRestore = false
    @State private var showPortReference = false
    @State private var portSearchText = ""
    @State private var liveHeroScrollTrigger = 0
    @State private var pendingCancelJob: IntelT2JobState?

    private var t2: IntelT2DFUController { controller.intelT2DFU }

    var body: some View {
        bodyWithPrimaryDialogs
        .confirmationDialog(
            "Confirm Intel T2 DFU Revive?",
            isPresented: Binding(
                get: { confirmReviveDevice != nil },
                set: { if !$0 { confirmReviveDevice = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let dev = confirmReviveDevice {
                Button("Revive BridgeOS on \(dev.displayName)") {
                    confirmReviveDevice = nil
                    liveHeroScrollTrigger += 1
                    t2.startT2Operation(
                        for: dev,
                        operation: .dfuRevive,
                        ipsw: t2.selectedIPSW,
                        drivePath: controller.activeDrivePath,
                        dryRun: controller.dryRunMode
                    ) {
                        await controller.refreshAuditLogs()
                    }
                }
            }
            Button("Cancel", role: .cancel) { confirmReviveDevice = nil }
        } message: {
            Text("Revive updates Apple BridgeOS firmware without wiping internal SSD data. Keep USB-C connected until completion.")
        }
        .confirmationDialog(
            "Delete Local BridgeOS IPSW?",
            isPresented: Binding(
                get: { pendingDeleteIPSW != nil },
                set: { if !$0 { pendingDeleteIPSW = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let ipsw = pendingDeleteIPSW {
                Button("Delete \(ipsw.fileName)", role: .destructive) {
                    let target = ipsw
                    pendingDeleteIPSW = nil
                    Task { await t2.deleteLocalIPSW(target, drivePath: controller.activeDrivePath) }
                }
            }
            Button("Cancel", role: .cancel) { pendingDeleteIPSW = nil }
        } message: {
            Text("This removes the cached BridgeOS IPSW from \(controller.activeDrivePath)/ipsw/intel-t2/.")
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

    private var bodyWithPrimaryDialogs: some View {
        mainScrollContent
        .navigationTitle("Intel T2 DFU (BridgeOS)")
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
            "Confirm Intel T2 DFU Restore?",
            isPresented: Binding(
                get: { confirmRestoreDevice != nil },
                set: { if !$0 { confirmRestoreDevice = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let dev = confirmRestoreDevice {
                Button("Erase SSD & Restore BridgeOS on \(dev.displayName)", role: .destructive) {
                    confirmRestoreDevice = nil
                    liveHeroScrollTrigger += 1
                    t2.startT2Operation(
                        for: dev,
                        operation: .dfuRestore,
                        ipsw: t2.selectedIPSW,
                        drivePath: controller.activeDrivePath,
                        dryRun: controller.dryRunMode
                    ) {
                        await controller.refreshAuditLogs()
                    }
                }
            }
            Button("Cancel", role: .cancel) { confirmRestoreDevice = nil }
        } message: {
            Text("T2 DFU Restore flashes fresh Apple BridgeOS firmware and cryptographically wipes the internal SSD. Afterward, hold 'T' to enter Target Disk Mode and restore macOS — your exact Mac model will be auto-selected.")
        }
        .confirmationDialog(
            "Batch Restore All Connected Intel T2 Macs?",
            isPresented: $confirmBatchRestore,
            titleVisibility: .visible
        ) {
            Button("Erase & Restore All (\(t2.devices.count)) T2 Macs", role: .destructive) {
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
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Runs parallel ECID-targeted BridgeOS DFU Restore on all connected cfgutil-ready Intel T2 Macs simultaneously.")
        }
    }

    private var mainScrollContent: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerSection
                    internetRecoveryRescueBanner
                    if !t2.jobs.isEmpty || t2.isDownloadingFirmware || t2.firmwareDownloadResult != nil {
                        t2LiveProgressHero(scrollProxy: scrollProxy)
                            .id("t2LiveHeroAnchor")
                    }
                    readinessBarCard
                    autoFirmwareEngineCard
                    dfuEntryToolsCard
                    connectedDevicesCard
                    if let handoff = t2.lastCompletedT2ModelForTDMHandoff {
                        postDFUTDMHandoffCard(model: handoff)
                    }
                    if !t2.jobs.isEmpty {
                        liveJobsAndConsoleCard
                            .id("t2LiveConsoleAnchor")
                    }
                }
                .padding(20)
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
            items.append(
                OperationHeroItem(
                    id: job.id.uuidString,
                    title: "\(opTitle) -> \(job.deviceDisplayName)",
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
                    onSelect: { t2.selectedJobID = job.id }
                )
            )
        }

        return LiveOperationProgressHeroSection(
            runningTitle: "Live Intel T2 DFU Progress — Real-Time BridgeOS Telemetry",
            completedTitle: "Latest Intel T2 DFU Result",
            accentColor: .orange,
            items: items,
            onViewConsole: !t2.jobs.isEmpty ? {
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("t2LiveConsoleAnchor", anchor: .top)
                }
            } : nil
        )
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "cpu.fill")
                .font(.system(size: 30))
                .foregroundStyle(.orange)
                .frame(width: 48, height: 48)
                .background(Color.orange.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("Intel T2 DFU Restore & Revive (BridgeOS)")
                        .font(.title3.bold())
                    Text("16 T2 Models • CPID 0x8012")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.16))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }
                Text("Strictly isolated to Intel Macs with Apple T2 Security Chip (iBridge2,1–2,22). Auto-checks, downloads & selects latest Apple BridgeOS IPSW, and hands off blank SSDs directly to Intel TDM Restore.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                Toggle("Dry-Run", isOn: $controller.dryRunMode)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Button {
                    Task { await t2.refreshAll(drivePath: controller.activeDrivePath, checkRemoteFeed: false) }
                } label: {
                    Label(t2.isScanningDevices ? "Scanning..." : "Refresh T2", systemImage: "arrow.clockwise")
                }
                .disabled(t2.isScanningDevices)
            }
        }
    }

    // MARK: - Automated Internet Recovery Stuck Mac Rescue CTA

    private var internetRecoveryRescueBanner: some View {
        let rescueActive = controller.internetRecoveryRescue.isActive
        return GroupBox {
            HStack(spacing: 14) {
                Image(systemName: "wand.and.stars.inverse")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(
                        LinearGradient(
                            colors: [Color.orange, Color.pink],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(rescueActive
                         ? "Internet Recovery Rescue Active — \(controller.internetRecoveryRescue.stage.title)"
                         : "Internet Recovery Stuck Devices (Automated DFU → TDM)")
                        .font(.subheadline.bold())
                    Text("Stuck on Globe / -2003F / -1008F? Auto-enters T2 DFU, locks exact model from ECID, restores BridgeOS, guides Hold-T TDM, and opens a single Confirmation Popup for model, macOS DMG & restore options.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    controller.internetRecoveryRescue.openWizard(origin: .intelT2DFU, app: controller)
                } label: {
                    Label(
                        rescueActive ? "Open Active Rescue" : "Internet Recovery Stuck Devices",
                        systemImage: rescueActive ? "arrow.up.forward.app.fill" : "wand.and.stars"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
                .controlSize(.regular)
            }
            .padding(6)
        }
    }

    // MARK: - Readiness Bar

    private var readinessBarCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    let r = t2.readiness
                    statusPill(
                        icon: (r?.cfgutilPath != nil) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                        label: (r?.cfgutilPath != nil) ? "cfgutil Ready" : "Install Apple Configurator",
                        color: (r?.cfgutilPath != nil) ? .green : .orange
                    )
                    statusPill(
                        icon: (r?.tssReachable == true) ? "network" : "wifi.slash",
                        label: (r?.tssReachable == true) ? "Apple TSS Online" : "TSS Offline",
                        color: (r?.tssReachable == true) ? .green : .red
                    )
                    statusPill(
                        icon: controller.isZeroPromptAccessActive ? "bolt.shield.fill" : "lock.shield",
                        label: controller.isZeroPromptAccessActive ? "Zero-Prompt Active" : "Standard Auth",
                        color: controller.isZeroPromptAccessActive ? .green : .secondary
                    )
                    statusPill(
                        icon: "shield.checkered",
                        label: "Host MacBook Protected",
                        color: .green
                    )
                    Spacer()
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
                if let msg = t2.statusMessage, !msg.isEmpty {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(6)
        } label: {
            Label("Bench Readiness (Intel T2 Isolated)", systemImage: "checklist")
                .font(.headline)
        }
    }

    // MARK: - Built-In Auto-Firmware Engine Card (BridgeOS)

    private var autoFirmwareEngineCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Selected BridgeOS Firmware:")
                                .font(.subheadline.bold())
                            if let sel = t2.selectedIPSW {
                                Label("\(sel.displayLabel) (Auto-Selected)", systemImage: "checkmark.seal.fill")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.16))
                                    .foregroundStyle(.green)
                                    .clipShape(Capsule())
                            } else {
                                Label("No Local BridgeOS IPSW Yet", systemImage: "arrow.down.circle")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.orange.opacity(0.16))
                                    .foregroundStyle(.orange)
                                    .clipShape(Capsule())
                            }
                        }

                        if let check = t2.lastFirmwareCheck {
                            HStack(spacing: 8) {
                                Text(check.statusSummary)
                                    .font(.caption)
                                    .foregroundStyle(check.updateAvailable ? .orange : .secondary)
                                Text("• Source: \(check.feedSourceLabel)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Stores verified Universal T2 BridgeOS IPSWs (~740 MB) in \(controller.activeDrivePath)/ipsw/intel-t2/ and auto-selects the newest release.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        Button {
                            Task { await t2.checkForLatestBridgeOSFirmware(drivePath: controller.activeDrivePath) }
                        } label: {
                            Label(t2.isCheckingFirmware ? "Checking..." : "Check Latest", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(t2.isCheckingFirmware || t2.isDownloadingFirmware)

                        Button {
                            Task { await t2.downloadLatestAndAutoSelect(drivePath: controller.activeDrivePath) }
                        } label: {
                            Label(
                                t2.isDownloadingFirmware
                                    ? "Downloading..."
                                    : (t2.lastFirmwareCheck?.updateAvailable == true || t2.localIPSWs.isEmpty
                                        ? "Download Latest & Auto-Select"
                                        : "Re-Verify Latest"),
                                systemImage: "arrow.down.circle.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(t2.isDownloadingFirmware || t2.isCheckingFirmware)

                        Button {
                            showingImportSheet = true
                        } label: {
                            Label("Import .ipsw", systemImage: "square.and.arrow.down")
                        }
                        .disabled(t2.isDownloadingFirmware)
                    }
                }

                if t2.isDownloadingFirmware {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(t2.firmwareDownloadStep)
                                .font(.caption.bold())
                            Spacer()
                            Text("\(Int(t2.firmwareDownloadProgress * 100))%")
                                .font(.caption.monospacedDigit())
                            Button("Cancel", role: .destructive) {
                                t2.cancelFirmwareDownload()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                        ProgressView(value: t2.firmwareDownloadProgress)
                            .tint(.orange)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else if let dlResult = t2.firmwareDownloadResult {
                    HStack(spacing: 6) {
                        Image(systemName: t2.firmwareDownloadDidFail ? "xmark.octagon.fill" : "checkmark.circle.fill")
                            .foregroundStyle(t2.firmwareDownloadDidFail ? .red : .green)
                        Text(dlResult)
                            .font(.caption)
                            .foregroundStyle(t2.firmwareDownloadDidFail ? .red : .primary)
                    }
                }

                if !t2.localIPSWs.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Local Verified BridgeOS IPSWs (\(t2.localIPSWs.count)) — \(controller.activeDrivePath)/ipsw/intel-t2/")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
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
                                    Text("ACTIVE")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.18))
                                        .foregroundStyle(.green)
                                        .clipShape(Capsule())
                                }
                                Button(role: .destructive) {
                                    pendingDeleteIPSW = ipsw
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .disabled(t2.hasRunningJob)
                                .buttonStyle(.borderless)
                                .help("Delete BridgeOS IPSW")
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .padding(6)
        } label: {
            Label("Built-In Auto-Firmware Engine (Apple BridgeOS)", systemImage: "arrow.down.doc.fill")
                .font(.headline)
        }
    }

    // MARK: - 1-Click VDM + T2 DFU Entry Tools

    private var dfuEntryToolsCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    if !t2.usbCPorts.isEmpty {
                        Picker("Host USB-C Port", selection: Bindable(t2).selectedVDMPortRID) {
                            ForEach(t2.usbCPorts) { port in
                                Text(port.displayLabel).tag(port.rid)
                            }
                        }
                        .frame(maxWidth: 320)
                    }

                    Button {
                        Task { await t2.runVDMAction(.enterDFU) }
                    } label: {
                        Label(
                            t2.isRunningVDMAction ? "Triggering..." : "Put T2 Mac into DFU (1-Click)",
                            systemImage: "bolt.circle.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .disabled(t2.isRunningVDMAction || t2.hasRunningJob || t2.readiness?.vdmHelperPath == nil)

                    Button {
                        Task { await t2.runVDMAction(.rebootTarget) }
                    } label: {
                        Label("Restart Target Mac", systemImage: "restart.circle")
                    }
                    .disabled(t2.isRunningVDMAction || t2.hasRunningJob || t2.readiness?.vdmHelperPath == nil)

                    Spacer()

                    Button {
                        withAnimation { showPortReference.toggle() }
                    } label: {
                        Label(showPortReference ? "Hide 16-Model Port Guide" : "16-Model T2 DFU Port Guide", systemImage: "cable.connector.horizontal")
                    }
                    .controlSize(.small)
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
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }

                Divider()

                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("T2 Laptops (MacBook Pro / Air 2018–2020)", systemImage: "laptopcomputer")
                            .font(.caption.bold())
                        Text("1. Plug standard USB-C cable into left front-most port (closest to palm rest).\n2. Shut down -> Tap Power -> Hold Left Control + Left Option + Right Shift + Power for 3 seconds (screen stays black).")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 4) {
                        Label("T2 Desktops (iMac 2020, iMac Pro, Mac mini 2018, Mac Pro 2019)", systemImage: "desktopcomputer")
                            .font(.caption.bold())
                        Text("1. Plug USB-C cable into rightmost rear port (or top port farthest from Power on Mac Pro Tower).\n2. Unplug power -> Hold Power button -> Plug power back in while holding Power 3–10 seconds.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .trailing, spacing: 6) {
                        if t2.dfuCountdownActive {
                            Text("HOLD 3s: \(t2.dfuCountdownSeconds)")
                                .font(.title3.monospacedDigit().bold())
                                .foregroundStyle(.orange)
                            Button("Stop") { t2.stopT2Countdown() }
                                .controlSize(.small)
                        } else if t2.dfuCountdownDetected {
                            Label("T2 DFU Detected!", systemImage: "checkmark.circle.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.green)
                        } else {
                            Button {
                                t2.startT2LaptopDFUCountdown()
                            } label: {
                                Label("3s T2 Countdown", systemImage: "timer")
                            }
                            .controlSize(.small)
                        }
                    }
                }

                if showPortReference {
                    Divider()
                    TextField("Filter by model ID, A-Number (e.g. A2179), iBridge2, or BDID…", text: $portSearchText)
                        .textFieldStyle(.roundedBorder)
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
            }
            .padding(6)
        } label: {
            Label("Enter Intel T2 DFU Mode (USB-PD VDM & Hardware Guide)", systemImage: "cable.connector.horizontal")
                .font(.headline)
        }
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
                    HStack {
                        Text("\(t2.devices.count) Intel T2 Mac\(t2.devices.count == 1 ? "" : "s") Ready")
                            .font(.subheadline.bold())
                        Spacer()
                        if t2.devices.filter({ !$0.detectedViaNativeUSBOnly }).count >= 2 {
                            Button {
                                confirmBatchRestore = true
                            } label: {
                                Label("Batch Restore All T2 Macs", systemImage: "square.stack.3d.up.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.small)
                        }
                    }

                    ForEach(t2.devices) { device in
                        let isBusy = t2.runningDeviceECIDs.contains(device.ecid)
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

                            Spacer()

                            if isBusy {
                                ProgressView().controlSize(.small)
                                Text("Running...").font(.caption).foregroundStyle(.secondary)
                            } else {
                                let canExecuteDFU = controller.dryRunMode || (
                                    t2.readiness?.cfgutilPath != nil
                                    && t2.readiness?.appleConfiguratorAppRunning != true
                                    && t2.readiness?.tssReachable != false
                                    && !device.detectedViaNativeUSBOnly
                                )
                                Button {
                                    confirmReviveDevice = device
                                } label: {
                                    Label("Revive BridgeOS", systemImage: "wrench.and.screwdriver.fill")
                                }
                                .disabled(!canExecuteDFU)

                                Button {
                                    confirmRestoreDevice = device
                                } label: {
                                    Label("Restore BridgeOS", systemImage: "arrow.counterclockwise.circle.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                                .disabled(!canExecuteDFU)
                            }
                        }
                        .padding(10)
                        .background(Color.secondary.opacity(0.06))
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

    // MARK: - Post-DFU TDM Handoff Banner

    private func postDFUTDMHandoffCard(model: IntelT2MacModel) -> some View {
        GroupBox {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text("BridgeOS Restored for \(model.marketingName) (\(model.macModelIdentifier) • \(model.aNumber))")
                        .font(.subheadline.bold())
                    Text("Next step: Hold 'T' while powering on this T2 Mac to enter Target Disk Mode. Its exact model & macOS \(model.latestMacOSName) DMG are already queued in Intel TDM Restore!")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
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
            .padding(6)
        }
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
                                    Text("\(job.deviceDisplayName) (\(Int(job.progress * 100))%)")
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
                ConsoleTerminalView(
                    title: "Intel T2 DFU Console — \(job.deviceDisplayName)",
                    subtitle: "\(job.operation.displayTitle) • \(job.ipswLabel)",
                    lines: job.consoleLines,
                    emptyPlaceholder: "Waiting for Intel T2 BridgeOS output...",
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
                    onCancel: job.isRunning ? {
                        if job.isDryRun {
                            t2.cancelJob(job)
                        } else {
                            pendingCancelJob = job
                        }
                    } : nil
                )

                if let diag = job.diagnosis {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "stethoscope")
                                    .foregroundStyle(.orange)
                                Text("\(diag.code): \(diag.title)")
                                    .font(.subheadline.bold())
                            }
                            Text(diag.cause)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(Array(diag.recommendedSteps.enumerated()), id: \.offset) { idx, step in
                                Text("\(idx + 1). \(step)")
                                    .font(.caption)
                            }
                        }
                        .padding(6)
                    } label: {
                        Label("T2 DFU Diagnosis", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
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
