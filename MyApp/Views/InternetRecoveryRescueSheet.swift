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

    private var rescue: InternetRecoveryRescueController {
        controller.internetRecoveryRescue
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
        .confirmationDialog(
            "Cancel Active Internet Recovery Rescue?",
            isPresented: $showCancelConfirm,
            titleVisibility: .visible
        ) {
            Button("Cancel & Stop Active Job", role: .destructive) {
                rescue.cancelRescue(app: controller)
            }
            Button("Keep Running", role: .cancel) {}
        } message: {
            Text("A DFU or Target Disk Mode rescue step is currently active. Cancelling will terminate the running process.")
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
                if rescue.isActive && rescue.stage != .restoringTDM {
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
            .help(rescue.stage == .restoringTDM ? "Minimize (TDM Restore continues in background)" : "Close Rescue Wizard")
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
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Automated Rescue for Intel Macs Stuck in Internet Recovery (-2003F / -1008F / Globe Loop)")
                    .font(.headline)
                Text("This guided workflow unlocks stuck 2018–2020 Intel T2 Macs by flashing BridgeOS in DFU first (automatically pulling exact model identity from the T2 ECID/BDID), then guides you into Target Disk Mode (Hold T) and presents a single confirmation popup with the matched model, compatible macOS DMG, and restore options.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Readiness checklist pills
            HStack(spacing: 10) {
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
                    detail: controller.intelT2DFU.readiness?.vdmHelperPath != nil ? "Ready (RID \(controller.intelT2DFU.selectedVDMPortRID))" : "Keyboard Fallback"
                )
                readinessPill(
                    title: "DMG Library",
                    ok: !controller.images.isEmpty,
                    detail: "\(controller.images.count) macOS DMG(s)"
                )
            }

            // DFU Operation Mode selector
            VStack(alignment: .leading, spacing: 8) {
                Text("Step 1 — Select Intel T2 DFU Action")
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
                        Text("Host USB-C Port for Auto VDM DFU:")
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
                        .frame(maxWidth: 280)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Hardware cable & Non-T2 guidance
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "cable.connector.horizontal")
                    .font(.title3)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cable Tip (Intel T2 Laptops & Desktops)")
                        .font(.subheadline.weight(.semibold))
                    Text("Plug a USB-C data or Thunderbolt cable into the front-left USB-C DFU port on T2 MacBooks (closest to the trackpad on MacBook Pro / MacBook Air), or the port nearest Ethernet on iMac Pro / Mac mini / Mac Pro. Avoid charge-only cables.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.blue.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Primary & Non-T2 buttons
            HStack(spacing: 12) {
                Button {
                    rescue.startAutomatedRescue(app: controller)
                } label: {
                    Label("Start Automated T2 DFU → TDM Rescue", systemImage: "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.large)

                Button {
                    rescue.startNonT2SkipDFUWatch(app: controller)
                } label: {
                    Label("2013–2017 Non-T2 Mac? Skip DFU → TDM", systemImage: "forward.end.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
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
                    Label("3-Second Intel T2 Keyboard Combo (Auto-Watching Live)", systemImage: "keyboard.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.orange)
                    Text("1. Ensure the USB-C cable is plugged into the **front-left DFU port** of the target T2 Mac.\n2. Press & hold **Power** for ~1 second, then immediately hold **Right Shift + Left Option + Left Control + Power** together for **3 seconds**.\n3. Release **Power**, keep holding the 3 keys for **7 more seconds** (the target screen stays completely black).\n4. The instant CPID:0x8012 DFU appears on USB, this wizard continues automatically.")
                        .font(.callout)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.orange.opacity(0.35), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 10) {
                Button {
                    rescue.startNonT2SkipDFUWatch(app: controller)
                } label: {
                    Label("This is a 2013–2017 Non-T2 Mac — Skip DFU", systemImage: "forward.fill")
                }
                .buttonStyle(.bordered)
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
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(rescue.isSendingVDM)
                    }
                    Button {
                        Task { await controller.refreshDisks() }
                    } label: {
                        Label("Refresh Disks Now", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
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
            VStack(alignment: .leading, spacing: 12) {
                Text("Confirm Target Intel Model & macOS DMG Image")
                    .font(.headline)

                // Model Picker
                HStack(alignment: .center, spacing: 10) {
                    Text("Intel Model:")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 110, alignment: .leading)
                    Picker("Intel Model", selection: Binding(
                        get: { rescue.confirmModelID },
                        set: { rescue.updateConfirmModel($0, app: controller) }
                    )) {
                        Text("— Select Intel Mac Model —").tag("")
                        ForEach(controller.intelModels) { model in
                            Text("\(model.modelIdentifier) — \(model.marketingName) (\(model.year) • Max \(model.latestOSName))")
                                .tag(model.modelIdentifier)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }

                // DMG Image Picker
                HStack(alignment: .center, spacing: 10) {
                    Text("macOS Image:")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 110, alignment: .leading)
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
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else if selectedModel != nil && controller.images.isEmpty {
                    Label("No macOS .dmg images found in \(controller.activeDrivePath)/imgs. Import or build a macOS DMG first.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Restore Options & QC Metadata
            VStack(alignment: .leading, spacing: 10) {
                Text("Restore Options & QC Audit")
                    .font(.headline)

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

                HStack(spacing: 12) {
                    TextField("Serial Number (Optional)", text: Binding(
                        get: { rescue.confirmSerialNumber },
                        set: { rescue.confirmSerialNumber = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)

                    TextField("QC Notes", text: Binding(
                        get: { rescue.confirmQCNotes },
                        set: { rescue.confirmQCNotes = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Explicit T2 Full Security First-Boot Personalization Notice
            if !rescue.isNonT2DirectMode {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Apple T2 Full Security — First-Boot Personalization Notice")
                            .font(.subheadline.weight(.bold))
                        Text("Because this Intel T2 Mac was freshly DFU-restored to Apple's default Full Security, its very first boot into the restored macOS may briefly request Wi-Fi/Ethernet (~30s) so Apple can cryptographically personalize the boot volume. This is normal Apple T2 behavior and confirms a genuine clean boot.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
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

            if let dfuJob = rescue.activeDFUJob(in: controller), !dfuJob.consoleLines.isEmpty {
                consolePreviewBox(lines: dfuJob.consoleLines.suffix(60).map(\.text))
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
                    showCancelConfirm = true
                }
                .buttonStyle(.bordered)
            } else if rescue.stage == .failed || rescue.stage == .completed {
                Button("Start New Rescue") {
                    rescue.resetStateForNewSession()
                }
                .buttonStyle(.bordered)
            }

            Spacer()

            switch rescue.stage {
            case .preflight:
                Button("Close") {
                    rescue.isSheetPresented = false
                }
                .buttonStyle(.bordered)
            case .confirmingRestore:
                let compat = rescue.confirmCompatibilityStatus(in: controller)
                let canConfirm = rescue.detectedTDMDisk != nil
                    && rescue.selectedConfirmModel(in: controller) != nil
                    && rescue.selectedConfirmImage(in: controller) != nil
                    && (compat?.isIncompatible != true)
                Button("Back to TDM Watcher") {
                    rescue.stage = .waitingForTDM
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
            case .completed, .failed:
                Button("Done") {
                    rescue.isSheetPresented = false
                }
                .buttonStyle(.borderedProminent)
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

    private func consolePreviewBox(lines: [String]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.88))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(10)
        }
        .frame(height: 170)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
