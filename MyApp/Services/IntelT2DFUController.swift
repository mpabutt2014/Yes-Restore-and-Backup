//
//  IntelT2DFUController.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Foundation
import Observation

@Observable
@MainActor
final class IntelT2DFUController {
    @ObservationIgnored var operatorUsernameProvider: (@MainActor () -> String)?
    @ObservationIgnored var isAdminProvider: (@MainActor () -> Bool)?
    @ObservationIgnored var permissionProvider: (@MainActor (AppFunctionPermission) -> Bool)?
    @ObservationIgnored var portLabelProvider: (@MainActor (_ key: String) -> String?)?
    @ObservationIgnored var onECIDSerialPaired: (@MainActor (_ ecid: String, _ serial: String, _ modelID: String, _ modelName: String) -> Void)?
    @ObservationIgnored var onDeviceCompleted: (@MainActor (_ deviceLabel: String, _ modeLabel: String, _ detail: String, _ succeeded: Bool) -> Void)?
    @ObservationIgnored var onAuditEntryRecorded: (@MainActor (_ csvRow: String, _ operatorUsername: String?) -> Void)?
    var models: [IntelT2MacModel] = []
    var readiness: AppleSiliconReadinessStatus?
    var devices: [IntelT2Device] = []
    var usbProbeHits: [IntelT2USBDFUProbeHit] = []
    var ignoredNonT2Count: Int = 0
    var lastScanError: String?
    var isScanningDevices: Bool = false

    // F2: Per-ECID Serial Number Entry for Two-Stage (T2 DFU -> Intel TDM) Audit Pairing
    var perECIDSerialInputs: [String: String] = [:]

    // Built-In 1-Click USB-PD VDM DFU & Restart State (shares yes-vdm-helper)
    var hostPortInventory: HostVDMPortInventory?
    var selectedVDMPortRID: Int = 0
    var isRunningVDMAction: Bool = false
    var isPollingPostVDM: Bool = false
    var vdmStatusBanner: String?
    var vdmStatusIsError: Bool = false
    @ObservationIgnored private var postVDMPollTask: Task<Void, Never>?

    // Interactive T2 3-Second Laptop DFU Countdown State
    var dfuCountdownActive: Bool = false
    var dfuCountdownSeconds: Int = 3
    var dfuCountdownDetected: Bool = false
    @ObservationIgnored private var dfuCountdownTask: Task<Void, Never>?

    // Built-In Auto-Firmware Engine State (Intel T2 BridgeOS)
    var localIPSWs: [IPSWImageInfo] = []
    var selectedIPSWID: String?
    var officialFeedEntries: [OfficialIPSWFeedEntry] = []
    var lastFirmwareCheck: FirmwareCheckResult?
    var isCheckingFirmware: Bool = false
    var isDownloadingFirmware: Bool = false
    var firmwareDownloadTitle: String = ""
    var firmwareDownloadProgress: Double = 0
    var firmwareDownloadStep: String = ""
    var firmwareDownloadLog: [ConsoleLine] = []
    var firmwareDownloadStartedAt: Date?
    var firmwareDownloadCompletedAt: Date?
    var firmwareDownloadDidFail: Bool = false
    var firmwareDownloadResult: String?
    @ObservationIgnored private var activeDownloadJobID: UUID?

    // Parallel T2 DFU Restore / Revive Jobs
    var jobs: [IntelT2JobState] = []
    var selectedJobID: UUID?
    var statusMessage: String?
    var lastCompletedT2ModelForTDMHandoff: IntelT2MacModel?

    // Host Conflict Guard & Millisecond Forensic Capture State (Capability A)
    var blockAppleConfiguratorGUI: Bool = true
    var guardFinderDFUTakeover: Bool = true
    var hostConflictStatus: DFUHostConflictStatus = .clean
    var rawConsoleLinesByJobID: [UUID: [ConsoleLine]] = [:]

    func rawConsoleLines(for jobID: UUID) -> [ConsoleLine] {
        rawConsoleLinesByJobID[jobID] ?? []
    }

    @ObservationIgnored private var nextLineID: Int = 1
    @ObservationIgnored private let t2Service = IntelT2DFUService()
    @ObservationIgnored private let sharedHardwareService = AppleSiliconService()
    @ObservationIgnored private let firmwareEngine = DFUFirmwareEngineService()
    @ObservationIgnored private let auditService = AuditAndSyncService()
    @ObservationIgnored private let sleepManager = SleepPreventionManager.shared

    init() {
        self.models = t2Service.loadCatalog()
    }

    /// Granular permission lookup wired from `AppController.auth` (C-13: fails CLOSED).
    func hasPermission(_ permission: AppFunctionPermission) -> Bool {
        if let provider = permissionProvider {
            return provider(permission)
        }
        return isAdminProvider?() ?? false
    }

    /// Defense-in-depth RBAC guard for granular T2 DFU, VDM, and BridgeOS firmware library actions.
    @discardableResult
    private func requirePermission(_ permission: AppFunctionPermission, action: String) -> Bool {
        guard hasPermission(permission) else {
            statusMessage = "Permission required: your account does not have access to \(action). Ask an Administrator in User Management."
            return false
        }
        return true
    }

    /// Pairs a scanned or manually entered Mac chassis serial number to a connected T2 DFU ECID.
    @discardableResult
    func pairSerial(_ rawSerial: String, for device: IntelT2Device) -> String {
        let normalized = SerialBarcodeNormalizer.normalize(rawSerial)
        guard !normalized.isEmpty else { return "" }
        perECIDSerialInputs[device.ecid] = normalized
        onECIDSerialPaired?(
            device.ecid,
            normalized,
            device.matchedModel?.macModelIdentifier ?? device.iBridgeType,
            device.displayName
        )
        return normalized
    }

    var selectedIPSW: IPSWImageInfo? {
        if let selectedIPSWID, let match = localIPSWs.first(where: { $0.id == selectedIPSWID }) {
            return match
        }
        return DFUFirmwareEngineService.selectBestLocalIPSW(from: localIPSWs)
    }

    var runningJobs: [IntelT2JobState] {
        jobs.filter(\.isRunning)
    }

    var hasRunningJob: Bool {
        !runningJobs.isEmpty || isDownloadingFirmware
    }

    var runningDeviceECIDs: Set<String> {
        Set(runningJobs.map { ECIDNormalizer.canonicalKey($0.ecid) })
    }

    var selectedJob: IntelT2JobState? {
        if let selectedJobID, let found = jobs.first(where: { $0.id == selectedJobID }) {
            return found
        }
        return jobs.first
    }

    var usbCPorts: [AppleSiliconHostPortInfo] {
        hostPortInventory?.usbCPorts ?? []
    }

    var hasAnyT2InTrueDFU: Bool {
        devices.contains(where: { $0.bootState == .dfu })
    }

    // MARK: - Refresh & Auto-Firmware Check

    func refreshAll(drivePath: String, checkRemoteFeed: Bool = false) async {
        isScanningDevices = true
        async let readinessTask = sharedHardwareService.checkReadiness()
        async let scanTask = t2Service.scanConnectedT2Devices(catalog: models)
        async let portsTask = sharedHardwareService.listHostUSBPorts()
        async let localIPSWTask = firmwareEngine.scanLocalIPSWLibrary(for: .intelT2BridgeOS, drivePath: drivePath)
        async let conflictTask = Task.detached(priority: .utility) {
            DFUHostConflictGuard.shared.inspectHostConflicts()
        }.value

        let (r, scan, ports, ipsws, conflict) = await (readinessTask, scanTask, portsTask, localIPSWTask, conflictTask)
        self.readiness = r
        self.devices = scan.devices
        self.usbProbeHits = scan.usbProbeHits
        self.ignoredNonT2Count = scan.ignoredNonT2Count
        self.lastScanError = scan.errorMessage
        self.hostPortInventory = ports
        self.hostConflictStatus = conflict
        self.localIPSWs = ipsws
        self.autoSelectLatestLocalIPSW()
        self.syncSelectedVDMPort(from: ports)
        self.isScanningDevices = false

        // Record any detected T2 model into the 30-min DFU -> TDM handoff cache automatically
        for dev in scan.devices {
            if let m = dev.matchedModel {
                RecentT2DFUHandoffStore.shared.record(
                    RecentT2DFUHandoffRecord(
                        macModelIdentifier: m.macModelIdentifier,
                        iBridgeIdentifier: m.iBridgeIdentifier,
                        marketingName: m.marketingName,
                        aNumber: m.aNumber,
                        ecid: dev.ecid,
                        sourceLabel: "Intel T2 DFU Detected",
                        recordedAt: Date()
                    )
                )
            }
        }

        if checkRemoteFeed {
            await checkForLatestBridgeOSFirmware(drivePath: drivePath)
        }
    }

    func refreshDevicesAndReadiness() async {
        isScanningDevices = true
        async let r = sharedHardwareService.checkReadiness()
        async let s = t2Service.scanConnectedT2Devices(catalog: models)
        async let p = sharedHardwareService.listHostUSBPorts()
        async let c = Task.detached(priority: .utility) {
            DFUHostConflictGuard.shared.inspectHostConflicts()
        }.value
        let (newR, scan, ports, conflict) = await (r, s, p, c)
        self.readiness = newR
        self.devices = scan.devices
        self.usbProbeHits = scan.usbProbeHits
        self.ignoredNonT2Count = scan.ignoredNonT2Count
        self.lastScanError = scan.errorMessage
        self.hostPortInventory = ports
        self.hostConflictStatus = conflict
        self.syncSelectedVDMPort(from: ports)
        self.isScanningDevices = false

        // Record any detected T2 model into the 30-min DFU -> TDM handoff cache automatically
        for dev in scan.devices {
            if let m = dev.matchedModel {
                RecentT2DFUHandoffStore.shared.record(
                    RecentT2DFUHandoffRecord(
                        macModelIdentifier: m.macModelIdentifier,
                        iBridgeIdentifier: m.iBridgeIdentifier,
                        marketingName: m.marketingName,
                        aNumber: m.aNumber,
                        ecid: dev.ecid,
                        sourceLabel: "Intel T2 DFU Detected",
                        recordedAt: Date()
                    )
                )
            }
        }
    }

    func autoSelectLatestLocalIPSW() {
        if let best = DFUFirmwareEngineService.selectBestLocalIPSW(from: localIPSWs) {
            // Keep manual selection only if it still exists; otherwise always auto-select latest
            if let existing = selectedIPSWID, localIPSWs.contains(where: { $0.id == existing }) {
                return
            }
            selectedIPSWID = best.id
        } else {
            selectedIPSWID = nil
        }
    }

    private func syncSelectedVDMPort(from inv: HostVDMPortInventory) {
        let ports = inv.usbCPorts
        guard !ports.isEmpty else { return }
        // Only stick to current selection if it exists AND is connected (or no other port is connected)
        if let existing = ports.first(where: { $0.rid == selectedVDMPortRID }),
           existing.isConnected || !ports.contains(where: \.isConnected) {
            return
        }
        if let ridZero = ports.first(where: { $0.rid == 0 && $0.isConnected }) {
            selectedVDMPortRID = ridZero.rid
        } else if let connected = ports.first(where: \.isConnected) {
            selectedVDMPortRID = connected.rid
        } else if let first = ports.first {
            selectedVDMPortRID = first.rid
        }
    }

    // MARK: - Built-In Auto-Firmware Engine (Check + Download Latest + Auto-Select)

    func checkForLatestBridgeOSFirmware(drivePath: String) async {
        guard !isCheckingFirmware else { return }
        isCheckingFirmware = true
        let result = await firmwareEngine.checkLatestFirmware(for: .intelT2BridgeOS, drivePath: drivePath)
        self.lastFirmwareCheck = result
        self.localIPSWs = result.localIPSWs
        self.officialFeedEntries = result.remoteEntries
        if let best = result.autoSelectedLocalIPSW {
            self.selectedIPSWID = best.id
        }
        self.isCheckingFirmware = false
        self.statusMessage = result.statusSummary
    }

    func downloadLatestAndAutoSelect(drivePath: String) async {
        guard requirePermission(.backupAndImageLibrary, action: "downloading BridgeOS IPSW firmware") else { return }
        guard !isDownloadingFirmware else { return }
        if officialFeedEntries.isEmpty {
            await checkForLatestBridgeOSFirmware(drivePath: drivePath)
        }
        guard let latest = officialFeedEntries.first else {
            statusMessage = lastFirmwareCheck?.errorMessage ?? "No signed BridgeOS IPSW available from Apple feed."
            return
        }
        await downloadFirmwareEntry(latest, drivePath: drivePath)
    }

    func downloadFirmwareEntry(_ entry: OfficialIPSWFeedEntry, drivePath: String) async {
        guard requirePermission(.backupAndImageLibrary, action: "downloading BridgeOS IPSW firmware") else { return }
        guard !isDownloadingFirmware else { return }
        let jobID = UUID()
        activeDownloadJobID = jobID
        isDownloadingFirmware = true
        firmwareDownloadTitle = "BridgeOS Download — \(entry.displayLabel)"
        firmwareDownloadProgress = 0.01
        firmwareDownloadStep = "Preparing BridgeOS \(entry.productVersion) download..."
        firmwareDownloadLog = []
        firmwareDownloadStartedAt = Date()
        firmwareDownloadCompletedAt = nil
        firmwareDownloadDidFail = false
        firmwareDownloadResult = nil
        sleepManager.beginActivity(reason: "Downloading BridgeOS IPSW \(entry.displayLabel)")
        defer { sleepManager.endActivity() }

        let res = await firmwareEngine.downloadFirmware(
            entry: entry,
            track: .intelT2BridgeOS,
            toDrive: drivePath,
            jobID: jobID,
            onLine: { [weak self] line in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.firmwareDownloadLog.append(self.makeLine(line))
                    if self.firmwareDownloadLog.count > 2000 {
                        self.firmwareDownloadLog.removeFirst(self.firmwareDownloadLog.count - 2000)
                    }
                }
            },
            onProgress: { [weak self] pct, step in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.firmwareDownloadProgress = pct
                    self.firmwareDownloadStep = step
                }
            }
        )

        isDownloadingFirmware = false
        firmwareDownloadCompletedAt = Date()
        activeDownloadJobID = nil
        firmwareDownloadDidFail = !res.success
        firmwareDownloadResult = res.message
        statusMessage = res.message

        // Rescan & force auto-select the newly downloaded latest BridgeOS IPSW!
        let updated = await firmwareEngine.scanLocalIPSWLibrary(for: .intelT2BridgeOS, drivePath: drivePath)
        self.localIPSWs = updated
        if let url = res.finalURL, let match = updated.first(where: { $0.fileURL.standardizedFileURL == url.standardizedFileURL }) {
            self.selectedIPSWID = match.id
        } else if let best = DFUFirmwareEngineService.selectBestLocalIPSW(from: updated) {
            self.selectedIPSWID = best.id
        }
        self.lastFirmwareCheck = FirmwareCheckResult(
            track: .intelT2BridgeOS,
            localIPSWs: updated,
            remoteEntries: officialFeedEntries,
            autoSelectedLocalIPSW: selectedIPSW,
            latestRemoteEntry: officialFeedEntries.first,
            updateAvailable: DFUFirmwareEngineService.isRemoteNewer(officialFeedEntries.first, thanLocal: selectedIPSW),
            feedSourceLabel: lastFirmwareCheck?.feedSourceLabel ?? "Apple MESU Official Feed",
            checkedAt: Date(),
            errorMessage: nil
        )
    }

    func cancelFirmwareDownload() {
        if let id = activeDownloadJobID {
            firmwareDownloadStep = "Cancelling BridgeOS download..."
            firmwareEngine.cancelDownload(jobID: id)
        }
    }

    func importLocalIPSW(from url: URL, drivePath: String) async {
        guard requirePermission(.backupAndImageLibrary, action: "importing BridgeOS IPSW firmware") else { return }
        sleepManager.beginActivity(reason: "Importing BridgeOS IPSW")
        defer { sleepManager.endActivity() }
        do {
            let dest = try await firmwareEngine.importLocalIPSW(from: url, track: .intelT2BridgeOS, toDrive: drivePath)
            let updated = await firmwareEngine.scanLocalIPSWLibrary(for: .intelT2BridgeOS, drivePath: drivePath)
            self.localIPSWs = updated
            if let match = updated.first(where: { $0.fileURL.standardizedFileURL == dest.standardizedFileURL }) {
                self.selectedIPSWID = match.id
            }
            statusMessage = "Imported & selected BridgeOS IPSW: \(dest.lastPathComponent)"
        } catch {
            statusMessage = "BridgeOS IPSW import failed: \(error.localizedDescription)"
        }
    }

    func deleteLocalIPSW(_ ipsw: IPSWImageInfo, drivePath: String) async {
        guard requirePermission(.backupAndImageLibrary, action: "deleting BridgeOS IPSW firmware") else { return }
        // C-15: Block deletion while any T2 DFU job or BridgeOS firmware download is running.
        if !runningJobs.isEmpty || isDownloadingFirmware {
            statusMessage = "Cannot delete \(ipsw.fileName) while a T2 DFU job or BridgeOS firmware download is running."
            return
        }
        do {
            try await firmwareEngine.deleteLocalIPSW(ipsw, track: .intelT2BridgeOS, drivePath: drivePath)
            self.localIPSWs = await firmwareEngine.scanLocalIPSWLibrary(for: .intelT2BridgeOS, drivePath: drivePath)
            if selectedIPSWID == ipsw.id {
                selectedIPSWID = nil
                autoSelectLatestLocalIPSW()
            }
            statusMessage = "Deleted BridgeOS IPSW: \(ipsw.fileName)"
        } catch {
            statusMessage = "Failed deleting BridgeOS IPSW: \(error.localizedDescription)"
        }
    }

    // MARK: - 1-Click VDM DFU & Restart + 3-Second T2 Keyboard Countdown

    func runVDMAction(_ action: VDMActionKind, suppressPostVDMPoll: Bool = false) async {
        guard requirePermission(.appleSiliconVDM, action: "sending USB-PD VDM DFU/Restart triggers") else {
            vdmStatusIsError = true
            vdmStatusBanner = statusMessage
            return
        }
        guard !isRunningVDMAction else { return }
        guard !hasRunningJob else {
            vdmStatusIsError = true
            vdmStatusBanner = "Cannot send USB-PD VDM trigger while a T2 DFU job or firmware download is running."
            return
        }
        postVDMPollTask?.cancel()
        isPollingPostVDM = false
        let baselineDFUECIDs = Set(
            devices
                .filter { $0.bootState == .dfu }
                .map { IntelT2DFUService.normalizeECID($0.ecid) }
        )
        isRunningVDMAction = true
        vdmStatusIsError = false
        vdmStatusBanner = action == .enterDFU
            ? "Sending Apple USB-PD DFU trigger on Host Port RID \(selectedVDMPortRID)..."
            : "Sending Apple USB-PD Restart trigger on Host Port RID \(selectedVDMPortRID)..."

        let result = await sharedHardwareService.runVDMAction(action, rid: selectedVDMPortRID)
        isRunningVDMAction = false

        if !result.success {
            vdmStatusIsError = true
            vdmStatusBanner = result.output
            statusMessage = result.output
            return
        }

        let peerNoAck = result.output.contains("[VDM_NO_ACK]")

        if action == .rebootTarget {
            vdmStatusIsError = peerNoAck
            vdmStatusBanner = peerNoAck
                ? "Restart VDM transmitted on RID \(selectedVDMPortRID) without peer ACK — verify target USB-C DFU port."
                : "Restart signal acknowledged on Port RID \(selectedVDMPortRID). Intel T2 Mac is rebooting."
            statusMessage = vdmStatusBanner
            try? await Task.sleep(for: .seconds(2))
            await refreshDevicesAndReadiness()
            return
        }

        vdmStatusIsError = false
        vdmStatusBanner = peerNoAck
            ? "DFU VDM sent (no peer ACK yet) — polling 18s for new T2 Mac (CPID:8012)..."
            : "DFU VDM acknowledged! Waiting for Intel T2 Mac (iBridge2 / CPID:8012) to enumerate in DFU..."
        if suppressPostVDMPoll {
            return
        }
        isPollingPostVDM = true
        postVDMPollTask = Task { [weak self] in
            guard let self else { return }
            for _ in 1...12 {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(1500))
                if Task.isCancelled { break }
                await self.refreshDevicesAndReadiness()
                let currentDFU = self.devices.filter { $0.bootState == .dfu }
                let hasNewDFU = currentDFU.contains { !baselineDFUECIDs.contains(IntelT2DFUService.normalizeECID($0.ecid)) }
                if hasNewDFU || (baselineDFUECIDs.isEmpty && !currentDFU.isEmpty) {
                    self.isPollingPostVDM = false
                    self.vdmStatusIsError = false
                    self.vdmStatusBanner = "TRUE T2 DFU READY — Intel T2 Mac detected and ready for BridgeOS Restore/Revive."
                    self.statusMessage = self.vdmStatusBanner
                    return
                }
            }
            if !Task.isCancelled {
                self.isPollingPostVDM = false
                self.vdmStatusIsError = true
                self.vdmStatusBanner = "DFU trigger sent, but no new T2 Mac enumerated in DFU within 18s. Confirm standard USB-C data cable in the front-left USB-C port (or try the 3-second keyboard combo below)."
            }
        }
    }

    func startT2LaptopDFUCountdown() {
        stopT2Countdown()
        let baselineDFUECIDs = Set(
            devices
                .filter { $0.bootState == .dfu }
                .map { IntelT2DFUService.normalizeECID($0.ecid) }
        )
        dfuCountdownActive = true
        dfuCountdownDetected = false
        dfuCountdownSeconds = 3
        dfuCountdownTask = Task { [weak self] in
            guard let self else { return }
            for sec in stride(from: 3, through: 1, by: -1) {
                if Task.isCancelled { return }
                self.dfuCountdownSeconds = sec
                try? await Task.sleep(for: .seconds(1))
            }
            for _ in 1...10 {
                if Task.isCancelled { return }
                await self.refreshDevicesAndReadiness()
                let currentDFU = self.devices.filter { $0.bootState == .dfu }
                let hasNewDFU = currentDFU.contains { !baselineDFUECIDs.contains(IntelT2DFUService.normalizeECID($0.ecid)) }
                if hasNewDFU || (baselineDFUECIDs.isEmpty && !currentDFU.isEmpty) {
                    self.dfuCountdownDetected = true
                    self.dfuCountdownActive = false
                    return
                }
                try? await Task.sleep(for: .milliseconds(1200))
            }
            self.dfuCountdownActive = false
        }
    }

    func stopT2Countdown() {
        dfuCountdownTask?.cancel()
        dfuCountdownTask = nil
        dfuCountdownActive = false
        dfuCountdownDetected = false
    }

    func quitAppleConfiguratorApp() async {
        guard requirePermission(.runRestore, action: "quitting Apple Configurator GUI") else { return }
        _ = AppleSiliconService.quitAppleConfiguratorGUI()
        try? await Task.sleep(for: .milliseconds(600))
        _ = await refreshHostConflictStatusAsync()
        await refreshDevicesAndReadiness()
    }

    // MARK: - Host Conflict Guard (Capability A)

    func refreshHostConflictStatus() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.refreshHostConflictStatusAsync()
        }
    }

    @discardableResult
    func refreshHostConflictStatusAsync() async -> DFUHostConflictStatus {
        let status = await Task.detached(priority: .utility) {
            DFUHostConflictGuard.shared.inspectHostConflicts()
        }.value
        self.hostConflictStatus = status
        return status
    }

    func releaseFinderAndConfiguratorGuards() {
        Task { @MainActor [weak self] in
            await Task.detached(priority: .utility) {
                DFUHostConflictGuard.shared.releaseAllGuards(log: nil)
            }.value
            _ = await self?.refreshHostConflictStatusAsync()
        }
    }

    // MARK: - Parallel ECID-Targeted T2 DFU Restore & Revive

    func startT2Operation(
        for device: IntelT2Device,
        operation: IntelT2OperationKind,
        ipsw: IPSWImageInfo?,
        drivePath: String,
        dryRun: Bool,
        portLabel: String? = nil,
        onAuditRecorded: @escaping () async -> Void
    ) {
        guard requirePermission(.runRestore, action: "running Intel T2 \(operation.displayTitle)") else { return }
        let canonicalECID = ECIDNormalizer.canonicalKey(device.ecid)
        guard !runningDeviceECIDs.contains(canonicalECID) else {
            statusMessage = "A T2 DFU job is already running for \(device.displayName)."
            return
        }

        // Capture operator identity at job launch so shift-changes / logouts never misattribute audit rows.
        let launchingOperator = operatorUsernameProvider?() ?? ""

        // Resolve & normalize target serial from per-ECID input or device metadata, and persist ECID↔Serial pairing.
        let rawInputSerial = perECIDSerialInputs[device.ecid]
            ?? perECIDSerialInputs[canonicalECID]
            ?? perECIDSerialInputs.first(where: { ECIDNormalizer.matches($0.key, device.ecid) })?.value
            ?? ""
        let normalizedInputSerial = SerialBarcodeNormalizer.normalize(rawInputSerial)
        let normalizedDeviceSerial = SerialBarcodeNormalizer.normalize(device.serialNumber)
        let resolvedTargetSerial: String? = {
            if !normalizedInputSerial.isEmpty { return normalizedInputSerial }
            if !normalizedDeviceSerial.isEmpty { return normalizedDeviceSerial }
            return nil
        }()
        if let serialToPair = resolvedTargetSerial {
            onECIDSerialPaired?(
                device.ecid,
                serialToPair,
                device.matchedModel?.macModelIdentifier ?? device.iBridgeType,
                device.displayName
            )
        }

        let resolvedPortLabel: String? = {
            if let explicit = portLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                return explicit
            }
            if let byECID = portLabelProvider?(device.ecid), !byECID.isEmpty {
                return byECID
            }
            if let byCanonical = portLabelProvider?(canonicalECID), !byCanonical.isEmpty {
                return byCanonical
            }
            if !device.locationID.isEmpty, let byLoc = portLabelProvider?(device.locationID), !byLoc.isEmpty {
                return byLoc
            }
            return nil
        }()

        let effectiveIPSW = ipsw ?? selectedIPSW
        let ipswLabel = effectiveIPSW?.displayLabel ?? "Latest Signed BridgeOS (Apple)"
        let job = IntelT2JobState(
            ecid: device.ecid,
            deviceDisplayName: device.displayName,
            matchedModel: device.matchedModel,
            operation: operation,
            ipswLabel: ipswLabel,
            isDryRun: dryRun,
            ownerUsername: launchingOperator,
            targetSerial: resolvedTargetSerial,
            portLabel: resolvedPortLabel
        )
        jobs.insert(job, at: 0)
        selectedJobID = job.id
        trimOldCompletedJobs()
        sleepManager.beginActivity(reason: "Intel T2 \(operation.displayTitle) (\(device.displayName))")

        Task { [weak self] in
            guard let self else { return }
            var didActivateGuards = false
            defer {
                self.sleepManager.endActivity()
                if didActivateGuards && self.runningJobs.isEmpty {
                    self.releaseFinderAndConfiguratorGuards()
                }
            }

            // Host Conflict Guard preflight & activation (Capability A)
            if !dryRun {
                let conflict = await self.refreshHostConflictStatusAsync()
                if let activeLog = conflict.finderActiveRestoreLogPath {
                    let msg = "Blocked: Finder is actively restoring a Mac (\(URL(fileURLWithPath: activeLog).lastPathComponent)). Wait for Finder to finish before starting T2 DFU."
                    job.isRunning = false
                    job.didFail = true
                    job.completedAt = Date()
                    job.currentStep = "Blocked by active Finder restore"
                    job.resultSummary = msg
                    job.consoleLines.append(self.makeLine("[ERROR] \(msg)"))
                    self.statusMessage = msg
                    return
                }
                if !self.blockAppleConfiguratorGUI && conflict.configuratorGUIRunning {
                    let msg = "Quit Apple Configurator GUI first (or enable 'Block Apple Configurator GUI') so it does not conflict with cfgutil over USB DFU."
                    job.isRunning = false
                    job.didFail = true
                    job.completedAt = Date()
                    job.currentStep = "Blocked by Apple Configurator GUI"
                    job.resultSummary = msg
                    job.consoleLines.append(self.makeLine("[ERROR] \(msg)"))
                    self.statusMessage = msg
                    return
                }
                let shouldBlockCfg = self.blockAppleConfiguratorGUI
                let shouldGuardFinder = self.guardFinderDFUTakeover
                await Task.detached(priority: .userInitiated) {
                    DFUHostConflictGuard.shared.activateGuards(
                        blockConfiguratorGUI: shouldBlockCfg,
                        guardFinderTakeover: shouldGuardFinder,
                        log: nil
                    )
                }.value
                didActivateGuards = true
                _ = await self.refreshHostConflictStatusAsync()
            }

            let result = await self.t2Service.runT2DFUOperation(
                device: device,
                operation: operation,
                ipsw: effectiveIPSW,
                dryRun: dryRun,
                jobID: job.id,
                drivePath: drivePath,
                onForensicLogReady: { logPath, sourceStatus in
                    Task { @MainActor in
                        job.forensicLogPath = logPath
                        job.forensicSourceStatus = sourceStatus
                    }
                },
                onRawBatch: { [weak self] batch in
                    Task { @MainActor [weak self] in
                        self?.appendJobRawLinesBatch(jobID: job.id, lines: batch)
                    }
                },
                onLine: { [weak self] line in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        job.consoleLines.append(self.makeLine(line))
                        if job.consoleLines.count > 5000 {
                            job.consoleLines.removeFirst(job.consoleLines.count - 5000)
                        }
                    }
                },
                onProgress: { pct, step in
                    Task { @MainActor in
                        guard job.isRunning else { return }
                        job.progress = max(job.progress, pct)
                        job.currentStep = step
                    }
                }
            )

            await Task.yield()
            job.isRunning = false
            job.completedAt = Date()
            job.didFail = (result.exitCode != 0)
            let likelyPostFlash = result.diagnosis?.isLikelyPostFlashSuccess == true
            job.isLikelyPostFlashSuccess = likelyPostFlash
            if result.exitCode == 0 || likelyPostFlash {
                job.progress = 1.0
                job.currentStep = result.exitCode == 0
                    ? "Completed"
                    : "Check Target Mac Screen — Post-Step-4 Transition Timeout (exit \(result.exitCode))"
            } else {
                job.currentStep = "Failed (exit \(result.exitCode))"
            }
            job.resultSummary = result.summary
            job.diagnosis = result.diagnosis
            self.statusMessage = result.summary

            if (result.exitCode == 0 || likelyPostFlash), operation == .dfuRestore, let m = device.matchedModel {
                self.lastCompletedT2ModelForTDMHandoff = m
            }
            if !dryRun {
                let succeeded = (result.exitCode == 0 || likelyPostFlash)
                let baseLabel = device.matchedModel.map { "\($0.marketingName) (\($0.aNumber))" } ?? device.displayName
                let deviceLabel: String = {
                    if let port = job.portLabel, !port.isEmpty {
                        return "\(port) — \(baseLabel)"
                    }
                    return baseLabel
                }()
                let modeLabel = "Intel T2 \(operation.displayTitle)"
                if let onDeviceCompleted = self.onDeviceCompleted {
                    onDeviceCompleted(deviceLabel, modeLabel, result.summary, succeeded)
                } else {
                    BenchCompletionAlertService.shared.announceCompletion(
                        deviceLabel: deviceLabel,
                        modeLabel: modeLabel,
                        succeeded: succeeded
                    )
                }
                if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                    let notifTitle = succeeded
                        ? "Intel T2 \(operation.displayTitle) Complete"
                        : "Intel T2 \(operation.displayTitle) Needs Attention"
                    self.auditService.postNotification(title: notifTitle, body: result.summary)
                }
            }

            // Persist saved log & audit CSV entry
            let logTitle = "\(operation.rawValue)_\(device.matchedModel?.macModelIdentifier ?? device.iBridgeType)_\(device.ecid)"
            job.savedLogURL = await self.auditService.saveJobLog(
                title: logTitle,
                lines: job.consoleLines.map(\.text),
                toDrive: drivePath
            )

            let durationSec = max(1, Int((job.completedAt ?? Date()).timeIntervalSince(job.startedAt)))
            let statusStr = dryRun ? "DRY-RUN" : (result.exitCode == 0 ? "SUCCESS" : "FAILED")
            let ts = ISO8601DateFormatter().string(from: Date())

            let auditSerial: String = {
                if let targetSerial = job.targetSerial, !targetSerial.isEmpty {
                    return targetSerial
                }
                if !device.serialNumber.isEmpty {
                    return device.serialNumber
                }
                return device.ecid.uppercased().hasPrefix("ECID-") ? device.ecid : "ECID-\(device.ecid)"
            }()

            var noteParts: [String] = []
            if !result.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                noteParts.append(result.summary)
            }
            if !device.ecid.isEmpty && !auditSerial.localizedCaseInsensitiveContains(device.ecid) {
                noteParts.append("ECID=\(device.ecid)")
            }
            if let port = job.portLabel, !port.isEmpty {
                noteParts.append("Port=\(port)")
            }
            let combinedNotes = noteParts.joined(separator: " | ")

            let fields: [String] = [
                ts,
                operation.rawValue,
                auditSerial,
                device.matchedModel?.macModelIdentifier ?? device.iBridgeType,
                device.displayName,
                "Apple T2 (CPID:0x8012)",
                "N/A",
                "Internal SSD",
                "DFU",
                "N/A",
                effectiveIPSW?.fileName ?? "Apple Signed BridgeOS",
                effectiveIPSW?.displayLabel ?? "BridgeOS",
                "\(durationSec)",
                statusStr,
                combinedNotes
            ]
            if !dryRun {
                let csvRow = fields.map { field -> String in
                    let escaped = field.replacingOccurrences(of: "\"", with: "\"\"")
                    return "\"\(escaped)\""
                }.joined(separator: ",")
                // Stamp operator captured at job launch (immune to mid-job shift change / logout)
                let operatorName = job.ownerUsername.isEmpty ? nil : job.ownerUsername
                let savedAudit = await self.auditService.appendRawAuditCSVRow(
                    csvRow,
                    toDrive: drivePath,
                    operatorUsername: operatorName
                )
                if savedAudit {
                    self.onAuditEntryRecorded?(csvRow, operatorName)
                }
                await onAuditRecorded()
            }
            self.trimOldCompletedJobs()
            await self.refreshDevicesAndReadiness()
        }
    }

    func startBatchOperation(
        operation: IntelT2OperationKind,
        ipsw: IPSWImageInfo?,
        drivePath: String,
        dryRun: Bool,
        onAuditRecorded: @escaping () async -> Void
    ) {
        guard requirePermission(.runRestore, action: "running Intel T2 batch \(operation.displayTitle)") else { return }
        let targets = devices.filter { !runningDeviceECIDs.contains(ECIDNormalizer.canonicalKey($0.ecid)) && !$0.detectedViaNativeUSBOnly }
        guard !targets.isEmpty else {
            statusMessage = "No cfgutil-ready Intel T2 Macs available for batch \(operation.cfgutilSubcommand)."
            return
        }
        for dev in targets {
            startT2Operation(
                for: dev,
                operation: operation,
                ipsw: ipsw,
                drivePath: drivePath,
                dryRun: dryRun,
                onAuditRecorded: onAuditRecorded
            )
        }
    }

    func cancelJob(_ job: IntelT2JobState) {
        guard requirePermission(.runRestore, action: "cancelling an Intel T2 DFU job") else { return }
        t2Service.cancelJob(id: job.id)
    }

    func cancelAllActive() {
        postVDMPollTask?.cancel()
        postVDMPollTask = nil
        isPollingPostVDM = false
        stopT2Countdown()
        cancelFirmwareDownload()
        for job in runningJobs {
            t2Service.cancelJob(id: job.id)
        }
        releaseFinderAndConfiguratorGuards()
    }

    /// Clears transient per-operator UI banners on logout without disturbing active admin jobs.
    func resetSessionState() {
        statusMessage = nil
        vdmStatusBanner = nil
        vdmStatusIsError = false
        lastScanError = nil
        lastCompletedT2ModelForTDMHandoff = nil
    }

    func clearFinishedJobs() {
        let removedIDs = jobs.filter { !$0.isRunning }.map(\.id)
        jobs.removeAll { !$0.isRunning }
        for id in removedIDs {
            rawConsoleLinesByJobID.removeValue(forKey: id)
        }
        if let sel = selectedJobID, !jobs.contains(where: { $0.id == sel }) {
            selectedJobID = jobs.first?.id
        }
    }

    private func trimOldCompletedJobs() {
        // Keep raw 25k forensic buffers only for running jobs, selected job, and 3 most recent completed jobs
        var finishedSeen = 0
        for job in jobs where !job.isRunning {
            finishedSeen += 1
            if finishedSeen > 3 && job.id != selectedJobID {
                rawConsoleLinesByJobID.removeValue(forKey: job.id)
            }
        }

        var finishedCount = jobs.filter { !$0.isRunning }.count
        while finishedCount > 20 {
            if let removeIdx = jobs.lastIndex(where: { !$0.isRunning && $0.id != selectedJobID }) {
                let removedID = jobs[removeIdx].id
                jobs.remove(at: removeIdx)
                rawConsoleLinesByJobID.removeValue(forKey: removedID)
                finishedCount -= 1
            } else if let removeIdx = jobs.lastIndex(where: { !$0.isRunning }) {
                let removedID = jobs[removeIdx].id
                jobs.remove(at: removeIdx)
                rawConsoleLinesByJobID.removeValue(forKey: removedID)
                finishedCount -= 1
            } else {
                break
            }
        }
    }

    func dismissHandoffBanner() {
        lastCompletedT2ModelForTDMHandoff = nil
    }

    private func appendJobRawLinesBatch(jobID: UUID, lines: [String]) {
        guard !lines.isEmpty else { return }
        var existing = rawConsoleLinesByJobID[jobID] ?? []
        existing.reserveCapacity(existing.count + lines.count)
        for text in lines {
            existing.append(makeLine(text))
        }
        if existing.count > 25_000 {
            existing.removeFirst(existing.count - 25_000)
        }
        rawConsoleLinesByJobID[jobID] = existing
    }

    private func makeLine(_ text: String) -> ConsoleLine {
        let id = nextLineID
        nextLineID += 1
        return ConsoleLine(id: id, text: text)
    }
}
