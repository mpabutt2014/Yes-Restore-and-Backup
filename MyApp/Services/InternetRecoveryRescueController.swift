//
//  InternetRecoveryRescueController.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Foundation
import Observation

@Observable
@MainActor
final class InternetRecoveryRescueController {
    var isSheetPresented: Bool = false
    var origin: InternetRecoveryRescueOrigin = .intelT2DFU
    var stage: InternetRecoveryRescueStage = .preflight
    var rescueMode: InternetRecoveryRescueMode = .dfuRestore

    // Stage 1-3: DFU Entry, ECID Identity & BridgeOS Restore
    var identity: RescueSessionIdentity?
    var activeDFUJobID: UUID?
    var isSendingVDM: Bool = false
    var vdmAttemptNote: String?
    var vdmUsedFallbackKeyboardGuide: Bool = false
    var isCheckingBridgeOSIPSW: Bool = false
    var isAppleSiliconBlockedError: Bool = false
    var isNonT2DirectMode: Bool = false

    // Stage 4: Guided Hold-T Target Disk Mode Watcher
    var baselineDiskIDs: Set<String> = []
    var detectedTDMDisk: ConnectedDiskInfo?
    var ambiguousBlankDisks: [ConnectedDiskInfo] = []
    var tdmWatchSeconds: Int = 0
    var tdmDiskCrossCheckWarning: String?

    // Stage 5: Unified Confirmation Popup State
    var confirmModelID: String = ""
    var confirmImageFileName: String = ""
    var confirmForceEraseLocked: Bool = true
    var confirmAutoEject: Bool = true
    var confirmRenameToMacintoshHD: Bool = true
    var confirmVerifyChecksum: Bool = false
    var confirmSerialNumber: String = ""
    var confirmQCNotes: String = ""

    // Stage 6: Live TDM Restore Tracking
    var activeTDMJobID: UUID?
    var statusDetail: String = ""
    var errorMessage: String?

    @ObservationIgnored private var workflowTask: Task<Void, Never>?
    @ObservationIgnored private var restoreTask: Task<Void, Never>?

    var isActive: Bool {
        switch stage {
        case .enteringDFU, .identifyingModel, .restoringDFU, .waitingForTDM, .confirmingRestore, .restoringTDM:
            return true
        case .preflight, .completed, .failed:
            return false
        }
    }

    func activeDFUJob(in app: AppController) -> IntelT2JobState? {
        guard let id = activeDFUJobID else { return nil }
        return app.intelT2DFU.jobs.first(where: { $0.id == id })
    }

    func activeTDMJob(in app: AppController) -> ParallelJobState? {
        guard let id = activeTDMJobID else { return nil }
        return app.jobs.first(where: { $0.id == id })
    }

    // MARK: - Wizard Entry & Reset

    func openWizard(origin: InternetRecoveryRescueOrigin, app: AppController) {
        self.origin = origin
        if isActive {
            isSheetPresented = true
            return
        }
        resetStateForNewSession()
        isSheetPresented = true
        Task {
            async let t2Refresh: Void = app.intelT2DFU.refreshAll(drivePath: app.activeDrivePath, checkRemoteFeed: false)
            async let diskRefresh: Void = app.refreshDisks()
            async let imgRefresh: Void = app.refreshImages()
            _ = await (t2Refresh, diskRefresh, imgRefresh)
        }
    }

    func resetStateForNewSession() {
        workflowTask?.cancel()
        workflowTask = nil
        restoreTask?.cancel()
        restoreTask = nil
        stage = .preflight
        identity = nil
        activeDFUJobID = nil
        activeTDMJobID = nil
        isSendingVDM = false
        vdmAttemptNote = nil
        vdmUsedFallbackKeyboardGuide = false
        isCheckingBridgeOSIPSW = false
        isAppleSiliconBlockedError = false
        isNonT2DirectMode = false
        baselineDiskIDs = []
        detectedTDMDisk = nil
        ambiguousBlankDisks = []
        tdmWatchSeconds = 0
        tdmDiskCrossCheckWarning = nil
        confirmModelID = ""
        confirmImageFileName = ""
        confirmForceEraseLocked = true
        confirmAutoEject = true
        confirmRenameToMacintoshHD = true
        confirmVerifyChecksum = false
        confirmSerialNumber = ""
        confirmQCNotes = ""
        statusDetail = "Connect the stuck Intel Mac via USB-C (front-left DFU port on T2 laptops) and start Rescue."
        errorMessage = nil
    }

    // MARK: - Full Automated Rescue (Auto DFU -> ECID Lock -> BridgeOS Restore -> Guided TDM -> Confirm -> Restore)

    func startAutomatedRescue(app: AppController) {
        workflowTask?.cancel()
        errorMessage = nil
        vdmAttemptNote = nil
        vdmUsedFallbackKeyboardGuide = false
        isAppleSiliconBlockedError = false
        isNonT2DirectMode = false
        tdmDiskCrossCheckWarning = nil
        detectedTDMDisk = nil
        ambiguousBlankDisks = []
        activeDFUJobID = nil
        activeTDMJobID = nil

        workflowTask = Task { [weak self] in
            guard let self else { return }
            await self.runFullRescuePipeline(app: app)
        }
    }

    /// 1-Click path for 2013–2017 Non-T2 Intel Macs (no T2 chip — skip DFU and jump directly into TDM watcher & Confirmation Popup).
    func startNonT2SkipDFUWatch(app: AppController) {
        workflowTask?.cancel()
        errorMessage = nil
        vdmAttemptNote = nil
        vdmUsedFallbackKeyboardGuide = false
        isAppleSiliconBlockedError = false
        isNonT2DirectMode = true
        tdmDiskCrossCheckWarning = nil
        detectedTDMDisk = nil
        ambiguousBlankDisks = []
        activeDFUJobID = nil
        activeTDMJobID = nil
        tdmWatchSeconds = 0

        baselineDiskIDs = Set(app.tdmCandidateDisks.map(\.id))
        identity = RescueSessionIdentity(
            ecid: "Non-T2 (No DFU ECID)",
            bdidHex: nil,
            iBridgeIdentifier: "Non-T2 Intel",
            matchedT2Model: nil,
            catalogModelID: "",
            marketingName: "Intel Mac (2013–2017 Non-T2)",
            aNumber: "TDM Direct",
            latestMacOSName: "Auto-Detected / Confirmed",
            latestMacOSMajor: 14,
            dfuOperation: nil,
            dfuCompletedAt: nil,
            isNonT2SkipDFU: true
        )
        stage = .waitingForTDM
        statusDetail = "Hold T on the 2013–2017 Intel Mac while powering on until the Thunderbolt/USB Target Disk icon appears. Watching every 2s..."

        workflowTask = Task { [weak self] in
            guard let self else { return }
            await self.watchForTDMDisk(app: app)
        }
    }

    private func runFullRescuePipeline(app: AppController) async {
        SleepPreventionManager.shared.beginActivity(reason: "Internet Recovery Rescue Pipeline")
        defer { SleepPreventionManager.shared.endActivity() }

        // STAGE 1: Enter DFU (Detect existing DFU -> VDM Force-DFU -> 3s keyboard fallback)
        stage = .enteringDFU
        statusDetail = "Checking Apple Configurator CLI and scanning connected Intel T2 Macs..."

        await app.intelT2DFU.refreshDevicesAndReadiness()
        if Task.isCancelled { return }

        if app.intelT2DFU.readiness?.appleConfiguratorAppRunning == true {
            statusDetail = "Apple Configurator GUI is holding the USB DFU port — closing it automatically..."
            await app.intelT2DFU.quitAppleConfiguratorApp()
            if Task.isCancelled { return }
        }

        guard app.intelT2DFU.readiness?.cfgutilPath != nil else {
            fail(with: "Apple Configurator (`cfgutil`) is required for Intel T2 DFU Restore. Install Apple Configurator from the Mac App Store and retry.")
            return
        }

        // Check if an Apple Silicon Mac was mistakenly connected instead of an Intel T2 Mac
        if app.intelT2DFU.devices.isEmpty && app.intelT2DFU.ignoredNonT2Count > 0 {
            isAppleSiliconBlockedError = true
            fail(with: "Detected an Apple Silicon (M-Series) Mac in DFU — NOT an Intel T2 Mac. Apple Silicon Macs do not use Intel TDM; use the Apple Silicon DFU Workbench instead.")
            return
        }

        var targetDevice = pickReadyT2DFUDevice(from: app.intelT2DFU.devices, runningECIDs: app.intelT2DFU.runningDeviceECIDs)

        if targetDevice == nil {
            // Try built-in 1-click USB-PD VDM Force-DFU first when available
            let canAttemptVDM = (app.intelT2DFU.readiness?.vdmHelperPath != nil)
                && !app.intelT2DFU.usbCPorts.isEmpty
                && !app.intelT2DFU.hasRunningJob

            if canAttemptVDM {
                isSendingVDM = true
                statusDetail = "Sending Apple USB-PD VDM Force-DFU trigger on Host Port RID \(app.intelT2DFU.selectedVDMPortRID)..."
                await app.intelT2DFU.runVDMAction(.enterDFU, suppressPostVDMPoll: true)
                isSendingVDM = false
                vdmAttemptNote = app.intelT2DFU.vdmStatusBanner

                // Wait up to 20s for VDM DFU enumeration
                for tick in 1...13 {
                    if Task.isCancelled { return }
                    try? await Task.sleep(for: .milliseconds(1500))
                    if Task.isCancelled { return }
                    await app.intelT2DFU.refreshDevicesAndReadiness()
                    if let found = pickReadyT2DFUDevice(from: app.intelT2DFU.devices, runningECIDs: app.intelT2DFU.runningDeviceECIDs) {
                        targetDevice = found
                        break
                    }
                    if app.intelT2DFU.devices.isEmpty && app.intelT2DFU.ignoredNonT2Count > 0 {
                        isAppleSiliconBlockedError = true
                        fail(with: "Detected an Apple Silicon (M-Series) Mac after VDM trigger. Please switch to the Apple Silicon DFU Workbench.")
                        return
                    }
                    statusDetail = "Waiting for Intel T2 Mac (CPID:0x8012) to enumerate in DFU after VDM trigger (\(tick * 15 / 10)s / 20s)..."
                }
            }
        }

        // Fallback to guided 3-second T2 keyboard combo while auto-watching
        if targetDevice == nil {
            vdmUsedFallbackKeyboardGuide = true
            statusDetail = "Auto-VDM did not enumerate a T2 DFU Mac. Follow the 3-second T2 keyboard combo below — this wizard is auto-watching and will continue automatically."
            while !Task.isCancelled && targetDevice == nil {
                try? await Task.sleep(for: .milliseconds(1500))
                if Task.isCancelled { return }
                await app.intelT2DFU.refreshDevicesAndReadiness()
                if let found = pickReadyT2DFUDevice(from: app.intelT2DFU.devices, runningECIDs: app.intelT2DFU.runningDeviceECIDs) {
                    targetDevice = found
                    break
                }
                if app.intelT2DFU.devices.isEmpty && app.intelT2DFU.ignoredNonT2Count > 0 {
                    isAppleSiliconBlockedError = true
                    fail(with: "Detected an Apple Silicon (M-Series) Mac in DFU — NOT an Intel T2 Mac. Switch to the Apple Silicon DFU Workbench.")
                    return
                }
            }
        }

        guard let foundDevice = targetDevice, !Task.isCancelled else { return }

        // If device was only seen by native USB probe, give cfgutil up to 6s to bind it
        var dfuDevice = foundDevice
        if dfuDevice.detectedViaNativeUSBOnly {
            statusDetail = "T2 DFU detected on USB (ECID \(dfuDevice.ecid)) — waiting for Apple Configurator CLI (`cfgutil`) to attach..."
            for _ in 1...4 {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(1500))
                await app.intelT2DFU.refreshDevicesAndReadiness()
                if let attached = app.intelT2DFU.devices.first(where: {
                    IntelT2DFUService.normalizeECID($0.ecid) == IntelT2DFUService.normalizeECID(dfuDevice.ecid) && !$0.detectedViaNativeUSBOnly
                }) {
                    dfuDevice = attached
                    break
                }
            }
            if dfuDevice.detectedViaNativeUSBOnly {
                fail(with: "Intel T2 Mac (ECID \(dfuDevice.ecid)) is visible on USB, but `cfgutil` cannot claim it. Check USB-C cable (must be non-charge-only data cable in front-left port) and ensure Apple Configurator / Finder are not blocking it.")
                return
            }
        }

        // STAGE 2: Lock ECID & Exact Intel T2 Model Identity + Ensure BridgeOS IPSW Ready
        stage = .identifyingModel
        statusDetail = "Locking hardware identity from DFU ECID \(dfuDevice.ecid)..."

        let matchedT2 = dfuDevice.matchedModel
        let catalogModel = matchedT2.flatMap { t2 in
            app.intelModels.first(where: { $0.modelIdentifier == t2.macModelIdentifier })
        }
        let lockedIdentity = RescueSessionIdentity(
            ecid: dfuDevice.ecid,
            bdidHex: dfuDevice.bdidHex ?? matchedT2?.bdidHex,
            iBridgeIdentifier: dfuDevice.iBridgeType,
            matchedT2Model: matchedT2,
            catalogModelID: catalogModel?.modelIdentifier ?? matchedT2?.macModelIdentifier ?? "",
            marketingName: catalogModel?.marketingName ?? matchedT2?.marketingName ?? dfuDevice.displayName,
            aNumber: matchedT2?.aNumber ?? "Intel T2",
            latestMacOSName: catalogModel?.latestOSName ?? matchedT2?.latestMacOSName ?? "macOS Sequoia",
            latestMacOSMajor: catalogModel?.latestOSMajor ?? 15,
            dfuOperation: rescueMode.operationKind,
            dfuCompletedAt: nil,
            isNonT2SkipDFU: false
        )
        self.identity = lockedIdentity

        // Ensure BridgeOS IPSW is cached locally (or download automatically if missing)
        if app.intelT2DFU.selectedIPSW == nil {
            isCheckingBridgeOSIPSW = true
            statusDetail = "Checking Apple official BridgeOS IPSW catalog..."
            await app.intelT2DFU.checkForLatestBridgeOSFirmware(drivePath: app.activeDrivePath)
            if Task.isCancelled { isCheckingBridgeOSIPSW = false; return }
            if app.intelT2DFU.selectedIPSW == nil && !app.intelT2DFU.officialFeedEntries.isEmpty {
                statusDetail = "Downloading latest signed BridgeOS IPSW automatically..."
                await app.intelT2DFU.downloadLatestAndAutoSelect(drivePath: app.activeDrivePath)
            }
            isCheckingBridgeOSIPSW = false
            if Task.isCancelled { return }
        }

        // Snapshot currently connected TDM disks BEFORE DFU restore completes so we detect the newly arriving Mac cleanly
        await app.refreshDisks()
        if Task.isCancelled { return }
        baselineDiskIDs = Set(app.tdmCandidateDisks.map(\.id))

        // STAGE 3: Run ECID-Targeted T2 DFU Restore / Revive
        stage = .restoringDFU
        statusDetail = "Running \(rescueMode.operationKind.displayTitle) on \(lockedIdentity.displayHeader) (ECID \(lockedIdentity.ecid))..."

        let priorDFUJobIDs = Set(app.intelT2DFU.jobs.map(\.id))
        app.intelT2DFU.startT2Operation(
            for: dfuDevice,
            operation: rescueMode.operationKind,
            ipsw: app.intelT2DFU.selectedIPSW,
            drivePath: app.activeDrivePath,
            dryRun: app.dryRunMode
        ) {
            await app.refreshAuditLogs()
        }

        let launchedJobID = app.intelT2DFU.jobs.first(where: {
            !priorDFUJobIDs.contains($0.id)
                && IntelT2DFUService.normalizeECID($0.ecid) == IntelT2DFUService.normalizeECID(dfuDevice.ecid)
        })?.id
        activeDFUJobID = launchedJobID

        guard let dfuJobID = launchedJobID else {
            fail(with: "Failed to start T2 DFU job for ECID \(dfuDevice.ecid).")
            return
        }

        // Observe the DFU job until completion
        while !Task.isCancelled {
            guard let job = app.intelT2DFU.jobs.first(where: { $0.id == dfuJobID }) else {
                fail(with: "T2 DFU job state was unexpectedly removed.")
                return
            }
            statusDetail = job.currentStep
            if !job.isRunning {
                if job.didFail && !job.isLikelyPostFlashSuccess {
                    let diagHint = job.diagnosis.map { "\($0.code): \($0.title) — \($0.cause)" }
                    fail(with: job.resultSummary ?? diagHint ?? "Intel T2 DFU operation failed. Verify USB-C cable connection and retry.")
                    return
                }
                break
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if Task.isCancelled { return }

        // Stamp DFU completion time into identity
        self.identity = RescueSessionIdentity(
            ecid: lockedIdentity.ecid,
            bdidHex: lockedIdentity.bdidHex,
            iBridgeIdentifier: lockedIdentity.iBridgeIdentifier,
            matchedT2Model: lockedIdentity.matchedT2Model,
            catalogModelID: lockedIdentity.catalogModelID,
            marketingName: lockedIdentity.marketingName,
            aNumber: lockedIdentity.aNumber,
            latestMacOSName: lockedIdentity.latestMacOSName,
            latestMacOSMajor: lockedIdentity.latestMacOSMajor,
            dfuOperation: lockedIdentity.dfuOperation,
            dfuCompletedAt: Date(),
            isNonT2SkipDFU: false
        )

        // STAGE 4: Guided Target Disk Mode (Hold T) + Auto-Detect New Disk
        stage = .waitingForTDM
        tdmWatchSeconds = 0
        statusDetail = "BridgeOS DFU Restore complete! Hold the 'T' key on the target Intel Mac as it powers on until the Thunderbolt/USB Target Disk icon appears. Watching disks every 2s..."
        await watchForTDMDisk(app: app)
    }

    private func watchForTDMDisk(app: AppController) async {
        SleepPreventionManager.shared.beginActivity(reason: "Internet Recovery Rescue — Waiting for Target Disk Mode")
        defer { SleepPreventionManager.shared.endActivity() }

        while !Task.isCancelled && stage == .waitingForTDM {
            await app.refreshDisks()
            if Task.isCancelled { return }

            let allEligible = app.tdmCandidateDisks.filter { !app.runningTargetDiskIDs.contains($0.id) }
            let newlyArrived = allEligible.filter { !baselineDiskIDs.contains($0.id) }

            let matchedNew: [ConnectedDiskInfo]
            if isNonT2DirectMode {
                matchedNew = newlyArrived
            } else {
                // Prioritize newly arrived Apple T2 internal storage / Thunderbolt TDM disks
                let t2Strict = newlyArrived.filter { disk in
                    disk.hardwareFingerprint?.isAppleT2Storage == true
                        || disk.isThunderbolt
                        || disk.mediaName.localizedCaseInsensitiveContains("APPLE SSD")
                }
                matchedNew = t2Strict.isEmpty ? newlyArrived : t2Strict
            }

            if matchedNew.count == 1, let target = matchedNew.first {
                ambiguousBlankDisks = []
                enterConfirmationStage(disk: target, app: app)
                return
            } else if matchedNew.count > 1 {
                ambiguousBlankDisks = matchedNew
                statusDetail = "Detected \(matchedNew.count) newly connected target disks — click the exact rescued Mac below to continue."
            }

            try? await Task.sleep(for: .seconds(2))
            tdmWatchSeconds += 2
        }
    }

    // MARK: - Stage 1 & Stage 4 Manual Controls

    func retryVDMEnterDFU(app: AppController) {
        guard !isSendingVDM, !app.intelT2DFU.hasRunningJob else { return }
        Task {
            isSendingVDM = true
            statusDetail = "Retrying USB-PD VDM Force-DFU trigger on Host Port RID \(app.intelT2DFU.selectedVDMPortRID)..."
            await app.intelT2DFU.runVDMAction(.enterDFU)
            vdmAttemptNote = app.intelT2DFU.vdmStatusBanner
            isSendingVDM = false
            await app.intelT2DFU.refreshDevicesAndReadiness()
        }
    }

    func resumeWaitingForTDM(app: AppController) {
        workflowTask?.cancel()
        restoreTask?.cancel()
        restoreTask = nil
        errorMessage = nil
        tdmDiskCrossCheckWarning = nil
        detectedTDMDisk = nil
        ambiguousBlankDisks = []
        tdmWatchSeconds = 0
        baselineDiskIDs = Set(app.tdmCandidateDisks.map(\.id))
        stage = .waitingForTDM
        statusDetail = "Hold the 'T' key on the target Intel Mac as it powers on until the Thunderbolt/USB Target Disk icon appears. Watching disks every 2s..."
        workflowTask = Task { [weak self] in
            guard let self else { return }
            await self.watchForTDMDisk(app: app)
        }
    }

    func sendOptionalVDMReboot(app: AppController) {
        guard !isSendingVDM, !app.intelT2DFU.hasRunningJob else { return }
        Task {
            isSendingVDM = true
            await app.intelT2DFU.runVDMAction(.rebootTarget)
            vdmAttemptNote = app.intelT2DFU.vdmStatusBanner
            isSendingVDM = false
        }
    }

    func selectManualTDMDisk(_ disk: ConnectedDiskInfo, app: AppController) {
        guard disk.isTDMTargetAllowed else {
            errorMessage = disk.safetyBlockReason ?? "Selected disk is protected and cannot be restored."
            return
        }
        workflowTask?.cancel()
        workflowTask = nil
        ambiguousBlankDisks = []
        enterConfirmationStage(disk: disk, app: app)
    }

    // MARK: - Stage 5: Unified Confirmation Popup

    func enterConfirmationStage(disk: ConnectedDiskInfo, app: AppController) {
        detectedTDMDisk = disk
        tdmDiskCrossCheckWarning = nil
        errorMessage = nil

        // Auto-switch workspace to Target Disk Mode Restore and pre-select this disk
        app.selectedSection = .tdmRestore
        app.rescuePreselectedDiskID = disk.id

        // Resolve model ID: locked DFU ECID identity takes priority for T2 Macs
        let resolvedModelID: String
        if !isNonT2DirectMode, let lockedID = identity?.catalogModelID, !lockedID.isEmpty {
            resolvedModelID = lockedID
            // Cross-check DFU ECID model against TDM SSD hardware fingerprint
            if let fp = disk.hardwareFingerprint,
               !TDMHardwareFingerprintEngine.isModelCompatible(lockedID, with: fp, catalog: app.intelModels) {
                tdmDiskCrossCheckWarning = "Hardware Cross-Check Notice: Disk \(disk.deviceIdentifier) (\(disk.mediaName)) does not match typical \(lockedID) T2 storage traits. Verify you connected the exact Mac that just finished DFU before confirming."
            }
        } else if let detected = disk.detectedModelHint, !detected.isEmpty {
            resolvedModelID = detected
        } else if let candidate = disk.hardwareCandidateResolution?.exactModelIdentifier ?? disk.hardwareCandidateResolution?.candidateModelIDs.first {
            resolvedModelID = candidate
        } else {
            resolvedModelID = ""
        }

        confirmModelID = resolvedModelID
        app.rescuePreselectedModelID = resolvedModelID.isEmpty ? nil : resolvedModelID

        // Auto-pick best Zero-Prohibitory compatible DMG
        if let model = app.intelModels.first(where: { $0.modelIdentifier == resolvedModelID }),
           let best = app.bestImage(for: model) {
            confirmImageFileName = best.fileName
        } else {
            confirmImageFileName = ""
        }

        confirmSerialNumber = disk.detectedSerialHint ?? ""
        confirmForceEraseLocked = true
        confirmAutoEject = true
        confirmRenameToMacintoshHD = true
        confirmVerifyChecksum = false
        if isNonT2DirectMode {
            confirmQCNotes = "Internet Recovery Rescue (Non-T2 TDM Direct)"
        } else {
            confirmQCNotes = "Internet Recovery Rescue (DFU ECID \(identity?.ecid ?? "Unknown") -> TDM)"
        }

        stage = .confirmingRestore
        statusDetail = "Target Mac detected on \(disk.deviceIdentifier). Review the model, macOS image, and restore options below, then click Confirm & Start Restore."
    }

    /// Updates the recommended DMG automatically whenever the technician changes the model in Stage 5.
    func updateConfirmModel(_ newModelID: String, app: AppController) {
        confirmModelID = newModelID
        app.rescuePreselectedModelID = newModelID.isEmpty ? nil : newModelID
        if let model = app.intelModels.first(where: { $0.modelIdentifier == newModelID }) {
            let currentImage = app.images.first(where: { $0.fileName == confirmImageFileName })
            if let currentImage, !ModelImageCompatibilityStatus.evaluate(image: currentImage, model: model).isIncompatible {
                return
            }
            confirmImageFileName = app.bestImage(for: model)?.fileName ?? ""
        }
    }

    func selectedConfirmModel(in app: AppController) -> IntelMacModel? {
        app.intelModels.first(where: { $0.modelIdentifier == confirmModelID })
    }

    func selectedConfirmImage(in app: AppController) -> OSImageItem? {
        if !confirmImageFileName.isEmpty,
           let explicit = app.images.first(where: { $0.fileName == confirmImageFileName }) {
            return explicit
        }
        return selectedConfirmModel(in: app).flatMap { app.bestImage(for: $0) }
    }

    func confirmCompatibilityStatus(in app: AppController) -> ModelImageCompatibilityStatus? {
        guard let model = selectedConfirmModel(in: app),
              let image = selectedConfirmImage(in: app) else {
            return nil
        }
        return ModelImageCompatibilityStatus.evaluate(image: image, model: model)
    }

    // MARK: - Stage 6: Execute Confirmed TDM Restore

    func confirmAndStartTDMRestore(app: AppController) {
        guard let disk = detectedTDMDisk else {
            errorMessage = "Target TDM disk is no longer available. Reconnect the Mac in Target Disk Mode."
            return
        }
        guard disk.isTDMTargetAllowed else {
            errorMessage = disk.safetyBlockReason ?? "Target disk is protected."
            return
        }
        guard let model = selectedConfirmModel(in: app) else {
            errorMessage = "Select the exact Intel Mac model before starting the restore."
            return
        }
        guard let image = selectedConfirmImage(in: app) else {
            errorMessage = "Select a compatible macOS .dmg image for \(model.modelIdentifier) (Max: \(model.latestOSName))."
            return
        }

        let compat = ModelImageCompatibilityStatus.evaluate(image: image, model: model)
        if compat.isIncompatible {
            errorMessage = "Blocked (Zero-Prohibitory Protection): \(compat.warningMessage ?? "Incompatible macOS image.")"
            return
        }

        // Permanently bind hardware fingerprint only on explicit user confirmation
        let cleanedSerial = confirmSerialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        app.rememberConfirmedTDMModel(
            model.modelIdentifier,
            for: disk,
            serial: cleanedSerial.isEmpty ? nil : cleanedSerial
        )

        // Consume one-shot T2 DFU handoff record so a second unrelated blank Mac cannot inherit this identity
        if !isNonT2DirectMode, let ecid = identity?.ecid, !ecid.isEmpty {
            RecentT2DFUHandoffStore.shared.markConsumed(ecid: ecid, diskID: disk.id)
        }

        errorMessage = nil
        stage = .restoringTDM
        statusDetail = "Restoring \(image.fileName) onto \(disk.deviceIdentifier) (\(model.modelIdentifier))..."

        let opts = TDMRestoreOptions(
            verifyChecksum: confirmVerifyChecksum,
            autoEject: confirmAutoEject,
            renameToMacintoshHD: confirmRenameToMacintoshHD,
            notes: confirmQCNotes
        )

        workflowTask?.cancel()
        restoreTask?.cancel()
        let jobID = UUID()
        activeTDMJobID = jobID

        workflowTask = Task { [weak self] in
            guard let self else { return }
            SleepPreventionManager.shared.beginActivity(reason: "Internet Recovery Rescue — TDM Restore")
            defer {
                self.restoreTask = nil
                SleepPreventionManager.shared.endActivity()
            }

            let launchedTask = Task {
                await app.runTDMRestore(
                    targetDisk: disk,
                    model: model,
                    overrideImage: image,
                    serialOverride: cleanedSerial.isEmpty ? nil : cleanedSerial,
                    notes: self.confirmQCNotes,
                    forceEraseLocked: self.confirmForceEraseLocked,
                    options: opts,
                    preferredJobID: jobID
                )
            }
            self.restoreTask = launchedTask

            await launchedTask.value
            if Task.isCancelled { return }

            if let finished = app.jobs.first(where: { $0.id == jobID }) {
                if finished.didFail {
                    self.fail(with: finished.lastResultMessage ?? "Target Disk Mode restore failed.")
                } else {
                    self.stage = .completed
                    self.statusDetail = finished.lastResultMessage ?? "Rescue completed! Disconnect the cable and power on the Mac."
                }
            } else {
                self.fail(with: app.statusBanner ?? "Target Disk Mode restore did not start. Verify the target disk is available and compatible, then retry.")
            }
        }
    }

    // MARK: - Cancel & Failure

    func cancelRescue(app: AppController) {
        workflowTask?.cancel()
        workflowTask = nil
        restoreTask?.cancel()
        restoreTask = nil
        if let dfuJob = activeDFUJob(in: app), dfuJob.isRunning {
            app.intelT2DFU.cancelJob(dfuJob)
        }
        if let tdmJob = activeTDMJob(in: app), tdmJob.isRunning {
            Task { await app.cancelJob(id: tdmJob.id) }
        }
        resetStateForNewSession()
        isSheetPresented = false
    }

    private func fail(with message: String) {
        errorMessage = message
        statusDetail = message
        stage = .failed
    }

    private func pickReadyT2DFUDevice(from devices: [IntelT2Device], runningECIDs: Set<String>) -> IntelT2Device? {
        let idle = devices.filter { !runningECIDs.contains($0.ecid) }
        if let cfgutilDFU = idle.first(where: { $0.bootState == .dfu && !$0.detectedViaNativeUSBOnly }) {
            return cfgutilDFU
        }
        if let anyDFU = idle.first(where: { $0.bootState == .dfu }) {
            return anyDFU
        }
        if let cfgutilRecovery = idle.first(where: { $0.bootState == .recovery && !$0.detectedViaNativeUSBOnly }) {
            return cfgutilRecovery
        }
        return nil
    }
}
