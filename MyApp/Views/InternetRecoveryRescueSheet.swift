//
//  InternetRecoveryRescueSheet.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct InternetRecoveryRescueSheet: View {
    @Environment(AppController.self) private var controller
    @State private var showCancelConfirm = false
    @State private var modelFilterText = ""
    @State private var showRestoreOptions = false
    @State private var serialDecodeBanner: String?
    @State private var dfuTimerPhase: String?
    @State private var dfuTimerSecondsRemaining: Int = 0
    @State private var dfuTimerTask: Task<Void, Never>?

    private var rescue: InternetRecoveryRescueController {
        controller.internetRecoveryRescue
    }

    private var canRunRescue: Bool {
        controller.auth.hasPermission(.internetRecoveryRescue)
            && controller.auth.hasPermission(.runRestore)
    }

    private var canUseVDM: Bool {
        controller.auth.hasPermission(.appleSiliconVDM)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            stageStepperBar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let err = rescue.errorMessage, rescue.stage != .failed {
                        errorCallout(err)
                    }
                    stageContent
                }
                .padding(20)
            }
            Divider()
            footerBar
        }
        .frame(minWidth: 760, idealWidth: 820, maxWidth: 920, minHeight: 620, idealHeight: 680)
        .onAppear {
            consumePendingRescueBarcodeIfNeeded()
        }
        .onChange(of: controller.pendingBarcodeDispatch) { _, _ in
            consumePendingRescueBarcodeIfNeeded()
        }
        .onDisappear {
            dfuTimerTask?.cancel()
            dfuTimerPhase = nil
        }
        .confirmationDialog(
            "Internet Recovery Rescue Is Actively Running",
            isPresented: $showCancelConfirm,
            titleVisibility: .visible
        ) {
            Button("Minimize (Keep Running)") {
                rescue.isSheetPresented = false
            }
            Button("Cancel & Stop Rescue", role: .destructive) {
                dfuTimerTask?.cancel()
                rescue.cancelRescue(app: controller)
            }
            Button("Keep Open", role: .cancel) {}
        } message: {
            Text("A DFU or Target Disk Mode rescue step is currently active. Minimize to keep it running safely in the background, or cancel to terminate the active process.")
        }
    }

    // MARK: - Header & Stepper

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "wand.and.stars.inverse")
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(
                    LinearGradient(
                        colors: [Color.orange, Color.pink],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Internet Recovery Stuck Mac Rescue")
                        .font(.title3.weight(.bold))
                    if controller.dryRunMode {
                        Text("DRY-RUN")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.2))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                    }
                    if rescue.isNonT2DirectMode {
                        Text("NON-T2 TDM DIRECT")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.18))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())
                    }
                }
                Text("Started from \(rescue.origin.rawValue) • Automated DFU → ECID Lock → Guided Hold-T TDM → Confirmation Popup")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                if rescue.isActive {
                    showCancelConfirm = true
                } else {
                    rescue.isSheetPresented = false
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(rescue.isActive ? "Minimize or Cancel Rescue Wizard" : "Close Rescue Wizard")
            .help(rescue.isActive ? "Minimize (keep running) or cancel active Rescue" : "Close Rescue Wizard")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var stageStepperBar: some View {
        let steps: [(Int, String, String)] = [
            (1, "DFU Entry", "bolt.circle"),
            (2, "ECID Model", "cpu"),
            (3, "BridgeOS DFU", "arrow.triangle.2.circlepath"),
            (4, "Hold-T TDM", "externaldrive.connected.to.line.below"),
            (5, "Confirm", "checkmark.shield"),
            (6, "macOS Restore", "internaldrive.fill")
        ]
        return HStack(spacing: 6) {
            ForEach(steps, id: \.0) { step in
                let stepIdx = step.0
                let skipped = rescue.isNonT2DirectMode && stepIdx <= 3
                let isComplete = !skipped && (rescue.stage == .completed || (rescue.stage != .failed && rescue.stage.stepIndex > stepIdx))
                let isCurrent = !skipped && rescue.stage != .failed && rescue.stage != .completed && rescue.stage.stepIndex == stepIdx

                HStack(spacing: 5) {
                    Image(systemName: isComplete ? "checkmark.circle.fill" : (skipped ? "minus.circle" : step.2))
                        .font(.caption.weight(.semibold))
                    Text(step.1)
                        .font(.caption.weight(isCurrent ? .bold : .medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity)
                .background(
                    isComplete ? Color.green.opacity(0.16) :
                        isCurrent ? Color.accentColor.opacity(0.18) :
                        Color.secondary.opacity(skipped ? 0.05 : 0.1)
                )
                .foregroundStyle(
                    isComplete ? Color.green :
                        isCurrent ? Color.accentColor :
                        Color.secondary.opacity(skipped ? 0.55 : 0.9)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    // MARK: - Stage Content Router

    @ViewBuilder
    private var stageContent: some View {
        switch rescue.stage {
        case .preflight:
            preflightSection
        case .enteringDFU:
            enteringDFUSection
        case .identifyingModel:
            identifyingModelSection
        case .restoringDFU:
            restoringDFUSection
        case .waitingForTDM:
            waitingForTDMSection
        case .confirmingRestore:
            confirmingRestoreSection
        case .restoringTDM:
            restoringTDMSection
        case .completed:
            completedSection
        case .failed:
            failedSection
        }
    }

    // MARK: - Stage 0: Preflight

    private var preflightSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !canRunRescue {
                InlineNoticeBar(
                    icon: "lock.shield.fill",
                    message: "Permission required: Starting Internet Recovery Rescue requires both Internet Recovery Rescue and Restore Execution permissions. Ask an Administrator in User Management.",
                    tone: .warning
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Unlock Intel Macs Stuck in Internet Recovery (-2003F / -1008F / Globe Loop)")
                    .font(.headline)
                Text("Flashes BridgeOS in DFU (locking exact model from T2 ECID), guides Hold-T Target Disk Mode, then opens one confirmation dialog with the matched macOS DMG.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

            // Readiness checklist pills
            HStack(spacing: 8) {
                readinessPill(
                    title: "cfgutil CLI",
                    ok: controller.intelT2DFU.readiness?.cfgutilPath != nil,
                    detail: controller.intelT2DFU.readiness?.cfgutilPath != nil ? "Installed" : "Missing"
                )
                readinessPill(
                    title: "BridgeOS IPSW",
                    ok: controller.intelT2DFU.selectedIPSW != nil,
                    detail: controller.intelT2DFU.selectedIPSW?.displayLabel ?? "Auto-Download"
                )
                readinessPill(
                    title: "USB-PD VDM",
                    ok: controller.intelT2DFU.readiness?.vdmHelperPath != nil,
                    detail: controller.intelT2DFU.readiness?.vdmHelperPath != nil ? "Ready (RID \(controller.intelT2DFU.selectedVDMPortRID))" : "Key Fallback"
                )
                readinessPill(
                    title: "DMG Library",
                    ok: !controller.images.isEmpty,
                    detail: "\(controller.images.count) macOS DMG(s)"
                )
            }

            // DFU Operation Mode selector
            VStack(alignment: .leading, spacing: 8) {
                Text("Step 1 — Intel T2 DFU Action")
                    .font(.subheadline.weight(.semibold))
                Picker("DFU Mode", selection: Binding(
                    get: { rescue.rescueMode },
                    set: { rescue.rescueMode = $0 }
                )) {
                    ForEach(InternetRecoveryRescueMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                if !controller.intelT2DFU.usbCPorts.isEmpty {
                    HStack(spacing: 8) {
                        Text("Host USB-C Port (Auto VDM DFU):")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("VDM Port", selection: Binding(
                            get: { controller.intelT2DFU.selectedVDMPortRID },
                            set: { controller.intelT2DFU.selectedVDMPortRID = $0 }
                        )) {
                            ForEach(controller.intelT2DFU.usbCPorts) { port in
                                Text("\(port.displayLabel)\(port.isConnected ? " (Connected)" : "")").tag(port.rid)
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel("Host USB-C Port for Auto VDM DFU")
                        .frame(maxWidth: 280)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

            // Compact Cable Tip
            InlineNoticeBar(
                icon: "cable.connector.horizontal",
                message: "Cable Tip: Plug a USB-C data or Thunderbolt cable into the front-left DFU port on T2 MacBooks (closest to trackpad), or port nearest Ethernet on T2 desktops.",
                tone: .info
            )
        }
    }

    // MARK: - Stage 1: Entering DFU

    private var enteringDFUSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Putting Intel T2 Mac into DFU Mode")
                        .font(.headline)
                    Text(rescue.statusDetail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            if let note = rescue.vdmAttemptNote, !note.isEmpty {
                Label(note, systemImage: "bolt.horizontal.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if rescue.vdmUsedFallbackKeyboardGuide {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("3-Second Intel T2 Keyboard Combo (Auto-Watching Live)", systemImage: "keyboard.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.orange)
                        Spacer()
                        if let phase = dfuTimerPhase {
                            StatusPill(
                                text: "\(phase) (\(dfuTimerSecondsRemaining)s)",
                                color: .orange,
                                icon: "timer"
                            )
                        }
                    }
                    Text("1. Plug USB-C into the **front-left DFU port** of the target T2 Mac.\n2. Tap **Power** (~1s), then hold **Right Shift + Left Option + Left Control + Power** together for **3 seconds**.\n3. Release **all 4 keys** (screen stays black). The wizard continues the instant **CPID:0x8012** DFU appears.")
                        .font(.callout)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                        .stroke(Color.orange.opacity(0.35), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
            }

            HStack(spacing: 8) {
                if controller.intelT2DFU.readiness?.vdmHelperPath != nil && !controller.intelT2DFU.usbCPorts.isEmpty {
                    Button {
                        rescue.retryVDMEnterDFU(app: controller)
                    } label: {
                        Label(rescue.isSendingVDM ? "Sending VDM…" : "Retry VDM", systemImage: "bolt.circle")
                    }
                    .buttonStyle(BenchPrimaryButtonStyle(tint: .indigo, compact: true))
                    .disabled(!canRunRescue || !canUseVDM || rescue.isSendingVDM)
                }

                Button {
                    startDFUKeyTimer()
                } label: {
                    Label(dfuTimerPhase == nil ? "3s Key Timer" : "Restart Timer", systemImage: "timer")
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))

                Button {
                    Task { await controller.intelT2DFU.refreshDevicesAndReadiness() }
                } label: {
                    Label("Rescan USB", systemImage: "arrow.clockwise")
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))

                Spacer()

                Button {
                    rescue.startNonT2SkipDFUWatch(app: controller)
                } label: {
                    Label("2013–2017 Non-T2 — Skip DFU", systemImage: "forward.fill")
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
                .disabled(!canRunRescue)
            }
        }
    }

    // MARK: - Stage 2: Identifying Model via ECID

    private var identifyingModelSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let id = rescue.identity {
                identityBannerCard(id)
            }

            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 3) {
                    Text(rescue.isCheckingBridgeOSIPSW ? "Preparing Official Apple BridgeOS IPSW..." : "Locking Hardware Model Identity...")
                        .font(.headline)
                    Text(rescue.statusDetail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            if controller.intelT2DFU.isDownloadingFirmware {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(controller.intelT2DFU.firmwareDownloadTitle)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(Int(controller.intelT2DFU.firmwareDownloadProgress * 100))%")
                            .font(.caption.monospacedDigit().weight(.bold))
                    }
                    ProgressView(value: controller.intelT2DFU.firmwareDownloadProgress)
                    Text(controller.intelT2DFU.firmwareDownloadStep)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    // MARK: - Stage 3: Live T2 DFU BridgeOS Restore

    private var restoringDFUSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let id = rescue.identity {
                identityBannerCard(id)
            }

            if let job = rescue.activeDFUJob(in: controller) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(job.operation.displayTitle, systemImage: "arrow.triangle.2.circlepath")
                            .font(.headline)
                        Spacer()
                        Text("\(Int(job.progress * 100))%")
                            .font(.title3.monospacedDigit().weight(.bold))
                            .foregroundStyle(.orange)
                    }

                    ProgressView(value: job.progress)
                        .tint(.orange)

                    HStack {
                        Text(job.currentStep)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        Spacer()
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let end = job.isRunning ? ctx.date : (job.completedAt ?? ctx.date)
                            let secs = max(0, Int(end.timeIntervalSince(job.startedAt)))
                            Text("Elapsed \(ActiveJobState.formatSeconds(secs))")
                        }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text("Do NOT unplug the USB-C cable while BridgeOS firmware is flashing. Once DFU finishes, this screen will automatically advance to Guided Target Disk Mode.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                .padding(14)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                consolePreviewBox(lines: job.consoleLines.suffix(60).map(\.text))
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(rescue.statusDetail)
                        .font(.subheadline)
                }
                .padding(14)
            }
        }
    }

    // MARK: - Stage 4: Guided Hold-T Target Disk Mode Watcher

    private var waitingForTDMSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let id = rescue.identity {
                identityBannerCard(id)
            }

            // Guided Hold-T instructions card
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "t.square.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hold the 'T' Key on the Target Mac to Enter Target Disk Mode")
                            .font(.headline)
                        Text("Apple T2 security hardware requires a physical 'T' keypress at boot to expose the internal NVMe SSD over Thunderbolt/USB.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("1. If the Mac is off or rebooting, press **Power** and immediately **press & hold the `T` key** on its keyboard.\n2. Keep holding **`T`** until the **Thunderbolt / USB Target Disk icon** appears on the target Mac screen.\n3. Pro Tip: Use a **Thunderbolt 3/4 cable** for ~3-minute restores (standard USB-C 2.0 cables take 30+ minutes).\n4. The instant the target SSD appears, this wizard locks the model from DFU ECID and opens the Confirmation Popup automatically.")
                    .font(.callout)

                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Auto-watching external disks every 2s… (\(rescue.tdmWatchSeconds)s)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !rescue.isNonT2DirectMode && controller.intelT2DFU.readiness?.vdmHelperPath != nil {
                        Button {
                            rescue.sendOptionalVDMReboot(app: controller)
                        } label: {
                            Label(rescue.isSendingVDM ? "Sending Reboot..." : "Send USB-PD Reboot", systemImage: "arrow.clockwise.circle")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))
                        .disabled(!canRunRescue || !canUseVDM || rescue.isSendingVDM)
                    }
                    Button {
                        Task { await controller.refreshDisks() }
                    } label: {
                        Label("Refresh Disks Now", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(BenchPrimaryButtonStyle(tint: .blue, compact: true))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.blue.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.blue.opacity(0.3), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Disambiguator if multiple new disks arrived simultaneously
            if rescue.ambiguousBlankDisks.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Multiple New Target Disks Detected — Click the Rescued Mac", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.orange)
                    ForEach(rescue.ambiguousBlankDisks) { disk in
                        manualDiskRow(disk, highlighted: true)
                    }
                }
                .padding(12)
                .background(Color.orange.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            // Manual fallback picker for any already-connected TDM disk
            if !controller.tdmCandidateDisks.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Connected External / TDM Target Disks (Click to Select Manually)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(controller.tdmCandidateDisks) { disk in
                        manualDiskRow(disk, highlighted: false)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func manualDiskRow(_ disk: ConnectedDiskInfo, highlighted: Bool) -> some View {
        Button {
            rescue.selectManualTDMDisk(disk, app: controller)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: disk.isThunderbolt ? "bolt.horizontal.circle.fill" : "externaldrive.fill")
                    .foregroundStyle(disk.isThunderbolt ? .blue : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(disk.deviceIdentifier) — \(disk.mediaName) (\(disk.formattedSize))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(disk.busProtocol)\(disk.hardwareFingerprint?.isAppleT2Storage == true ? " • Apple T2 SSD" : "")\(disk.detectedModelHint.map { " • Hint: \($0)" } ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("Select Target →")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(10)
            .background(highlighted ? Color.orange.opacity(0.12) : Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(!canRunRescue)
    }

    // MARK: - Stage 5: Unified Confirmation Popup

    private var confirmingRestoreSection: some View {
        let compat = rescue.confirmCompatibilityStatus(in: controller)
        let selectedModel = rescue.selectedConfirmModel(in: controller)
        let disk = rescue.detectedTDMDisk

        return VStack(alignment: .leading, spacing: 14) {
            if let id = rescue.identity {
                identityBannerCard(id)
            }

            // Detected TDM disk card + speed warning
            if let disk {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: disk.isThunderbolt ? "bolt.horizontal.circle.fill" : "externaldrive.fill")
                            .font(.title2)
                            .foregroundStyle(disk.isThunderbolt ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Detected Target Disk: \(disk.deviceIdentifier) (\(disk.deviceNode))")
                                .font(.headline)
                            Text("\(disk.mediaName) • \(disk.formattedSize) • Bus: \(disk.busProtocol)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(disk.isThunderbolt ? "Thunderbolt Fast" : disk.busProtocol)
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background((disk.isThunderbolt ? Color.green : Color.orange).opacity(0.16))
                            .foregroundStyle(disk.isThunderbolt ? .green : .orange)
                            .clipShape(Capsule())
                    }

                    if !disk.isThunderbolt {
                        Label("USB Connection Detected: Target Disk Mode over USB 2.0/3.0 is much slower than Thunderbolt 3/4 (~30–45 min vs ~3 min). You may still proceed, or swap to a Thunderbolt cable.", systemImage: "tortoise.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            if let crossWarn = rescue.tdmDiskCrossCheckWarning {
                Label(crossWarn, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // Model & macOS Image Confirmation Card
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Confirm Target Intel Model & macOS DMG Image")
                        .font(.headline)
                    Spacer()
                    if !rescue.isNonT2DirectMode {
                        StatusPill(text: "T2 Full Security • 30s Wi-Fi on 1st Boot", color: .orange, icon: "shield.lefthalf.filled")
                    }
                }

                // Quick A-Number / Model Filter + Serial Auto-Decode (normalizes 13-char SC02... barcodes inline)
                HStack(spacing: 8) {
                    TextField("Filter by A-Number or Year (e.g. A2141, 2019)…", text: $modelFilterText)
                        .textFieldStyle(.roundedBorder)
                    TextField("Serial / Box Barcode (Auto-Decodes Model)", text: Binding(
                        get: { rescue.confirmSerialNumber },
                        set: { newVal in
                            rescue.confirmSerialNumber = newVal
                            decodeRescueSerialIfReady(newVal)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                }

                if let serialDecodeBanner {
                    InlineNoticeBar(icon: "barcode.viewfinder", message: serialDecodeBanner, tone: .success)
                }

                // Model Picker
                let filteredModels = filteredConfirmModels(currentSelection: selectedModel)
                HStack(alignment: .center, spacing: 10) {
                    Text("Intel Model:")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 105, alignment: .leading)
                    Picker("Intel Model", selection: Binding(
                        get: { rescue.confirmModelID },
                        set: { rescue.updateConfirmModel($0, app: controller) }
                    )) {
                        Text("— Select Intel Mac Model —").tag("")
                        ForEach(filteredModels) { model in
                            let aTag = IntelTDMModelDetector.aNumber(forModelIdentifier: model.modelIdentifier).map { " [\($0)]" } ?? ""
                            Text("\(model.modelIdentifier)\(aTag) — \(model.marketingName) (\(model.year) • Max \(model.latestOSName))")
                                .tag(model.modelIdentifier)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Target Intel Mac Model")
                    .frame(maxWidth: .infinity)
                }

                // DMG Image Picker
                HStack(alignment: .center, spacing: 10) {
                    Text("macOS Image:")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 105, alignment: .leading)
                    Picker("macOS DMG Image", selection: Binding(
                        get: { rescue.confirmImageFileName },
                        set: { rescue.confirmImageFileName = $0 }
                    )) {
                        Text("Auto-Select Best Compatible DMG").tag("")
                        ForEach(controller.images) { img in
                            let tagSuffix: String = {
                                guard let m = selectedModel else { return "" }
                                let st = ModelImageCompatibilityStatus.evaluate(image: img, model: m)
                                return st.isIncompatible ? " [⊘ INCOMPATIBLE]" : " [✓ Compatible]"
                            }()
                            Text("\(img.fileName) (\(img.formattedSize))\(tagSuffix)")
                                .tag(img.fileName)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("macOS DMG Restore Image")
                    .frame(maxWidth: .infinity)
                }

                // Zero-Prohibitory Compatibility Banner
                if let compat {
                    HStack(spacing: 8) {
                        Image(systemName: compat.isIncompatible ? "xmark.octagon.fill" : "checkmark.seal.fill")
                            .foregroundStyle(compat.isIncompatible ? .red : .green)
                        Text(compat.warningMessage ?? "Compatible macOS image — Zero-Prohibitory (⊘) verified for this model.")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(compat.isIncompatible ? .red : .green)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background((compat.isIncompatible ? Color.red : Color.green).opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                } else if selectedModel != nil && controller.images.isEmpty {
                    InlineNoticeBar(
                        icon: "exclamationmark.triangle.fill",
                        message: controller.auth.hasPermission(.backupAndImageLibrary)
                            ? "No macOS .dmg images found in \(controller.activeDrivePath)/imgs. Import or build a macOS DMG in Backup & Images first."
                            : "No macOS .dmg images found on the bench drive. Check Restore Images or ask an Administrator to import a macOS DMG.",
                        tone: .error
                    )
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

            // Collapsible Restore Options & QC Metadata (summary pills shown when collapsed)
            DisclosureGroup(isExpanded: $showRestoreOptions) {
                VStack(alignment: .leading, spacing: 10) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        GridRow {
                            Toggle("Force Erase / Wipe SSD (Recommended)", isOn: Binding(
                                get: { rescue.confirmForceEraseLocked },
                                set: { rescue.confirmForceEraseLocked = $0 }
                            ))
                            Toggle("Auto-Eject Target Disk When Done", isOn: Binding(
                                get: { rescue.confirmAutoEject },
                                set: { rescue.confirmAutoEject = $0 }
                            ))
                        }
                        GridRow {
                            Toggle("Rename Volume to \"Macintosh HD\"", isOn: Binding(
                                get: { rescue.confirmRenameToMacintoshHD },
                                set: { rescue.confirmRenameToMacintoshHD = $0 }
                            ))
                            Toggle("Verify DMG SHA-256 Checksum First", isOn: Binding(
                                get: { rescue.confirmVerifyChecksum },
                                set: { rescue.confirmVerifyChecksum = $0 }
                            ))
                        }
                    }
                    .font(.subheadline)

                    TextField("QC Notes", text: Binding(
                        get: { rescue.confirmQCNotes },
                        set: { rescue.confirmQCNotes = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 6) {
                    Text("Restore Options & QC Audit")
                        .font(.subheadline.weight(.semibold))
                    if rescue.confirmForceEraseLocked {
                        StatusPill(text: "Force Erase", color: .orange)
                    }
                    if rescue.confirmAutoEject {
                        StatusPill(text: "Auto-Eject", color: .blue)
                    }
                    if rescue.confirmRenameToMacintoshHD {
                        StatusPill(text: "Macintosh HD", color: .secondary)
                    }
                    if rescue.confirmVerifyChecksum {
                        StatusPill(text: "SHA-256", color: .green)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        }
    }

    // MARK: - Stage 6: Live TDM Restore Progress

    private var restoringTDMSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let id = rescue.identity {
                identityBannerCard(id)
            }

            if let job = rescue.activeTDMJob(in: controller) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(job.title, systemImage: "internaldrive.fill")
                            .font(.headline)
                        Spacer()
                        Text("\(Int(job.progress * 100))%")
                            .font(.title3.monospacedDigit().weight(.bold))
                            .foregroundStyle(.blue)
                    }

                    ProgressView(value: job.progress)
                        .tint(.blue)

                    HStack {
                        Text(job.currentStep)
                            .font(.subheadline)
                        Spacer()
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let st = job.asActiveJobState()
                            Text("Elapsed \(st.formattedElapsed(now: ctx.date))\(st.formattedETA(now: ctx.date).map { " • \($0)" } ?? "")")
                        }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                consolePreviewBox(lines: job.consoleLines.suffix(60).map(\.text))
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(rescue.statusDetail)
                }
                .padding(14)
            }
        }
    }

    // MARK: - Completed & Failed Stages

    private var completedSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Internet Recovery Rescue Completed Successfully!")
                        .font(.title3.weight(.bold))
                    Text(rescue.statusDetail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            if let id = rescue.identity {
                identityBannerCard(id)
            }

            if !rescue.isNonT2DirectMode {
                Label("Next Step: Unplug the USB-C / Thunderbolt cable and power on the Mac. Connect to Wi-Fi if prompted for 30-second T2 Full Security first-boot personalization, then proceed to the Hello Setup Assistant.", systemImage: "info.circle.fill")
                    .font(.callout)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.blue.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var failedSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Rescue Stopped — Action Required")
                        .font(.title3.weight(.bold))
                    Text(rescue.errorMessage ?? rescue.statusDetail)
                        .font(.callout)
                        .foregroundStyle(.primary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            if rescue.isAppleSiliconBlockedError {
                Button {
                    rescue.resetStateForNewSession()
                    rescue.isSheetPresented = false
                    controller.selectedSection = .appleSilicon
                } label: {
                    Label("Open Apple Silicon (M-Series) DFU Workbench", systemImage: "cpu.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
            }

            if let dfuJob = rescue.activeDFUJob(in: controller) {
                if let diag = dfuJob.diagnosis {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "stethoscope")
                                    .foregroundStyle(.orange)
                                Text("\(diag.code): \(diag.title)")
                                    .font(.subheadline.bold())
                                StatusPill(text: diag.category.rawValue, tint: diag.isLikelyPostFlashSuccess ? .orange : .red)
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
                        Label("DFU Diagnosis & Recovery Steps", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                if controller.auth.hasPermission(.liveConsole) && !dfuJob.consoleLines.isEmpty {
                    consolePreviewBox(lines: dfuJob.consoleLines.suffix(60).map(\.text))
                }
            } else if let tdmJob = rescue.activeTDMJob(in: controller), !tdmJob.consoleLines.isEmpty {
                consolePreviewBox(lines: tdmJob.consoleLines.suffix(60).map(\.text))
            }
        }
    }

    // MARK: - Footer Bar

    private var footerBar: some View {
        HStack(spacing: 10) {
            if rescue.isActive && rescue.stage != .restoringTDM {
                Button("Cancel Rescue", role: .destructive) {
                    dfuTimerTask?.cancel()
                    showCancelConfirm = true
                }
                .buttonStyle(.bordered)
            } else if rescue.stage == .failed || rescue.stage == .completed {
                Button("Start New Rescue") {
                    rescue.resetStateForNewSession()
                }
                .buttonStyle(.bordered)

                if rescue.stage == .failed && rescue.identity?.dfuCompletedAt != nil {
                    Button {
                        rescue.resumeWaitingForTDM(app: controller)
                    } label: {
                        Label("Retry Hold-T TDM (Skip DFU)", systemImage: "externaldrive.connected.to.line.below")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(!canRunRescue)
                }
            } else if rescue.stage == .preflight {
                Button("Close") {
                    rescue.isSheetPresented = false
                }
                .buttonStyle(.bordered)
            }

            Spacer()

            switch rescue.stage {
            case .preflight:
                Button {
                    rescue.startNonT2SkipDFUWatch(app: controller)
                } label: {
                    Label("2013–2017 Non-T2? Skip DFU → TDM", systemImage: "forward.end.fill")
                }
                .buttonStyle(.bordered)
                .disabled(!canRunRescue)

                Button {
                    rescue.startAutomatedRescue(app: controller)
                } label: {
                    Label("Start Automated T2 DFU → TDM Rescue", systemImage: "play.fill")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.large)
                .disabled(!canRunRescue)
                .help(canRunRescue ? "Start automated Intel T2 DFU → ECID Lock → TDM Rescue" : "Requires Internet Recovery Rescue and Restore Execution permissions.")
            case .confirmingRestore:
                let compat = rescue.confirmCompatibilityStatus(in: controller)
                let confirmBlockReason = confirmationBlockReason(compat: compat)
                let canConfirm = confirmBlockReason == nil

                if let reason = confirmBlockReason {
                    StatusPill(text: reason, color: .orange, icon: "exclamationmark.triangle.fill")
                }

                Button("Back to TDM Watcher") {
                    rescue.resumeWaitingForTDM(app: controller)
                }
                .buttonStyle(.bordered)

                Button {
                    rescue.confirmAndStartTDMRestore(app: controller)
                } label: {
                    Label(
                        controller.dryRunMode ? "Confirm & Dry-Run TDM Restore" : "Confirm & Start macOS TDM Restore",
                        systemImage: "checkmark.shield.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(!canConfirm)
            case .restoringTDM:
                Button("Continue in Background") {
                    rescue.isSheetPresented = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            case .completed, .failed:
                Button("Done") {
                    rescue.isSheetPresented = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            default:
                EmptyView()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Reusable Components

    private func identityBannerCard(_ id: RescueSessionIdentity) -> some View {
        HStack(spacing: 12) {
            Image(systemName: id.isNonT2SkipDFU ? "laptopcomputer" : "cpu.fill")
                .font(.title2)
                .foregroundStyle(id.isNonT2SkipDFU ? .blue : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(id.displayHeader)
                    .font(.subheadline.weight(.bold))
                Text(
                    id.isNonT2SkipDFU
                        ? "Non-T2 Intel Direct TDM Rescue • Confirm exact model in Step 5"
                        : "DFU ECID: \(id.ecid)\(id.bdidHex.map { " • BDID \($0)" } ?? "") • \(id.iBridgeIdentifier) • Max \(id.latestMacOSName)"
                )
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            }
            Spacer()
            if id.dfuCompletedAt != nil {
                Label("DFU OK", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.14))
                    .clipShape(Capsule())
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func readinessPill(title: String, ok: Bool, detail: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption2.weight(.bold))
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func errorCallout(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func consolePreviewBox(lines: [String]) -> some View {
        if controller.auth.hasPermission(.liveConsole) {
            let scrollToken = "\(lines.count):\(lines.last ?? "")"
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(ConsoleFormatting.lineColor(for: line, darkTheme: false))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(idx)
                        }
                    }
                    .padding(10)
                }
                .onChange(of: scrollToken) { _, _ in
                    guard !lines.isEmpty else { return }
                    proxy.scrollTo(lines.count - 1, anchor: .bottom)
                }
                .onAppear {
                    if !lines.isEmpty {
                        proxy.scrollTo(lines.count - 1, anchor: .bottom)
                    }
                }
            }
            .frame(height: 170)
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        }
    }

    // MARK: - Local UX Helpers

    private func filteredConfirmModels(currentSelection: IntelMacModel?) -> [IntelMacModel] {
        let trimmed = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return controller.intelModels }
        var matches = IntelTDMModelDetector.lookupModels(query: trimmed, in: controller.intelModels)
        if let current = currentSelection, !matches.contains(where: { $0.modelIdentifier == current.modelIdentifier }) {
            matches.insert(current, at: 0)
        }
        return matches
    }

    private func confirmationBlockReason(compat: ModelImageCompatibilityStatus?) -> String? {
        if !canRunRescue { return "Permission required" }
        if rescue.detectedTDMDisk == nil { return "No target TDM disk" }
        if rescue.selectedConfirmModel(in: controller) == nil { return "Select an Intel model" }
        if rescue.selectedConfirmImage(in: controller) == nil { return "No compatible DMG" }
        if compat?.isIncompatible == true { return "Incompatible image (⊘)" }
        return nil
    }

    private func consumePendingRescueBarcodeIfNeeded() {
        guard let token = controller.pendingBarcodeDispatch else { return }
        let normalized = SerialBarcodeNormalizer.normalize(token.serial)
        controller.pendingBarcodeDispatch = nil
        guard !normalized.isEmpty else { return }
        rescue.confirmSerialNumber = normalized
        if let ecid = rescue.identity?.ecid, !ecid.isEmpty {
            controller.pairSerial(
                normalized,
                toECID: ecid,
                modelID: rescue.confirmModelID,
                modelName: rescue.selectedConfirmModel(in: controller)?.marketingName ?? ""
            )
        }
        serialDecodeBanner = "Scanned Serial (⌘B): \(normalized)"
        decodeRescueSerialIfReady(normalized)
    }

    private func decodeRescueSerialIfReady(_ rawSerial: String) {
        let normalized = SerialBarcodeNormalizer.normalize(rawSerial)
        if normalized.isEmpty {
            serialDecodeBanner = nil
            return
        }
        let rawUpper = rawSerial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if rawUpper != normalized, SerialBarcodeNormalizer.isPlausibleAppleSerial(normalized) {
            rescue.confirmSerialNumber = normalized
        }
        guard normalized.count == 12,
              IntelSerialModelDecoder.extractIntelEEEECode(from: normalized) != nil else {
            return
        }
        Task {
            guard let hit = await controller.decodeIntelSerialToModel(normalized) else { return }
            guard SerialBarcodeNormalizer.normalize(rescue.confirmSerialNumber) == normalized else { return }
            rescue.updateConfirmModel(hit.modelID, app: controller)
            let aTag = IntelTDMModelDetector.aNumber(forModelIdentifier: hit.modelID).map { " (\($0))" } ?? ""
            serialDecodeBanner = "Decoded Serial → \(hit.modelID)\(aTag) (\(hit.source))"
        }
    }

    private func startDFUKeyTimer() {
        dfuTimerTask?.cancel()
        dfuTimerTask = Task { @MainActor in
            dfuTimerPhase = "Hold 4 Keys (R-Shift+L-Opt+L-Ctrl+Power)"
            for sec in stride(from: 3, through: 1, by: -1) {
                guard !Task.isCancelled else { return }
                dfuTimerSecondsRemaining = sec
                try? await Task.sleep(for: .seconds(1))
            }
            dfuTimerPhase = "Release ALL Keys — Wait for DFU"
            for sec in stride(from: 5, through: 1, by: -1) {
                guard !Task.isCancelled else { return }
                dfuTimerSecondsRemaining = sec
                try? await Task.sleep(for: .seconds(1))
            }
            dfuTimerPhase = nil
            dfuTimerSecondsRemaining = 0
        }
    }
}
