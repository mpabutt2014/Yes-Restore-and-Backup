//
//  AppleSiliconController.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Foundation
import Observation

@Observable
@MainActor
final class AppleSiliconController {
    @ObservationIgnored var operatorUsernameProvider: (@MainActor () -> String)?
    @ObservationIgnored var onDeviceCompleted: (@MainActor (_ deviceLabel: String, _ modeLabel: String, _ detail: String, _ succeeded: Bool) -> Void)?
    @ObservationIgnored var onAuditEntryRecorded: (@MainActor (_ csvRow: String, _ operatorUsername: String?) -> Void)?
    var selectedTab: AppleSiliconTab = .dfuRestore
    var models: [AppleSiliconMacModel] = []
    var readiness: AppleSiliconReadinessStatus?
    var devices: [AppleSiliconDevice] = []
    var ignoredNonMSeriesCount: Int = 0
    var lastScanError: String?
    var isScanningDevices: Bool = false

    // Built-In 1-Click USB-PD VDM DFU & Restart State
    var hostPortInventory: HostVDMPortInventory?
    var selectedVDMPortRID: Int = 0
    var isRunningVDMAction: Bool = false
    var isPollingPostVDM: Bool = false
    var vdmStatusBanner: String?
    var vdmStatusIsError: Bool = false
    @ObservationIgnored private var postVDMPollTask: Task<Void, Never>?

    // Interactive 10-Second Keyboard DFU Rescue Countdown State
    var dfuCountdownPhase: DFUCountdownPhase = .idle
    var dfuCountdownSeconds: Int = 10
    @ObservationIgnored private var dfuCountdownTask: Task<Void, Never>?

    // Without-DFU Host OS Content Cache State
    var contentCacheStatus: ContentCacheStatus?
    var contentCachePreflight: ContentCacheNetworkPreflight = .empty
    var isUpdatingContentCache: Bool = false
    var isManagingConfiguratorCache: Bool = false
    var cacheConsoleLines: [ConsoleLine] = []
    var cacheCurrentStep: String = ""
    var cacheDidFail: Bool = false
    var cacheLastResult: String?

    // Apple Silicon Clean User Data & OOBE ("Hello" Screen) Engine State
    var oobePreflight: AppleSiliconOOBEPreflight?
    var isRunningOOBE: Bool = false
    var oobeConsoleLines: [ConsoleLine] = []
    var oobeProgress: Double = 0
    var oobeCurrentStep: String = ""
    var oobeStartedAt: Date?
    var oobeCompletedAt: Date?
    var oobeDidFail: Bool = false
    var oobeLastResult: String?

    static let appleLatestIPSWToken = "__APPLE_LATEST__"

    var localIPSWs: [IPSWImageInfo] = []
    var isScanningIPSWs: Bool = false
    var officialFeedEntries: [OfficialIPSWFeedEntry] = []
    var isFetchingOfficialFeed: Bool = false
    var officialFeedError: String?
    var lastFirmwareCheck: FirmwareCheckResult?
    var isCheckingFirmware: Bool = false
    var autoSelectedIPSWID: String?
    var selectedIPSWID: String = AppleSiliconController.appleLatestIPSWToken

    var selectedLocalIPSW: IPSWImageInfo? {
        guard selectedIPSWID != Self.appleLatestIPSWToken else { return nil }
        return localIPSWs.first(where: { $0.id == selectedIPSWID })
    }

    func syncSelectedIPSWAfterScan() {
        if selectedIPSWID != Self.appleLatestIPSWToken,
           !localIPSWs.contains(where: { $0.id == selectedIPSWID }) {
            selectedIPSWID = autoSelectedIPSWID ?? localIPSWs.first?.id ?? Self.appleLatestIPSWToken
        } else if selectedIPSWID == Self.appleLatestIPSWToken,
                  let best = autoSelectedIPSWID ?? localIPSWs.first?.id {
            selectedIPSWID = best
        }
    }

    var isDownloadingIPSW: Bool = false
    var ipswDownloadTitle: String = ""
    var ipswDownloadProgress: Double = 0
    var ipswDownloadStep: String = ""
    var ipswDownloadLog: [ConsoleLine] = []
    var ipswDownloadStartedAt: Date?
    var ipswDownloadCompletedAt: Date?
    var ipswDownloadDidFail: Bool = false
    var ipswDownloadResult: String?
    @ObservationIgnored private var activeDownloadJobID: UUID?

    var jobs: [AppleSiliconJobState] = []
    var selectedJobID: UUID?
    var statusMessage: String?

    @ObservationIgnored private var nextLineID: Int = 1
    @ObservationIgnored private let service = AppleSiliconService()
    @ObservationIgnored private let firmwareEngine = DFUFirmwareEngineService()
    @ObservationIgnored private let oobeService = AppleSiliconOOBEService()
    @ObservationIgnored private let auditService = AuditAndSyncService()
    @ObservationIgnored private let sleepManager = SleepPreventionManager.shared

    init() {
        self.models = service.loadCatalog()
    }

    var runningJobs: [AppleSiliconJobState] {
        jobs.filter(\.isRunning)
    }

    var hasRunningJob: Bool {
        !runningJobs.isEmpty || isDownloadingIPSW
    }

    var runningDeviceECIDs: Set<String> {
        Set(runningJobs.map(\.ecid))
    }

    var selectedJob: AppleSiliconJobState? {
        if let selectedJobID, let found = jobs.first(where: { $0.id == selectedJobID }) {
            return found
        }
        return jobs.first
    }

    var hasAnyDeviceInIBootRecovery: Bool {
        devices.contains(where: \.isStuckInIBootRecovery) || (readiness?.nativeUSBRecoveryCount ?? 0) > 0
    }

    var hasAnyDeviceInTrueDFU: Bool {
        devices.contains(where: { $0.bootState == .dfu }) || (readiness?.nativeUSBDFUCount ?? 0) > 0
    }

    var usbCPorts: [AppleSiliconHostPortInfo] {
        hostPortInventory?.usbCPorts ?? []
    }

    func refreshAll(drivePath: String) async {
        async let readinessTask = service.checkReadiness()
        async let devicesTask = service.scanConnectedMSeriesDevices(catalog: models)
        async let ipswTask = service.scanLocalIPSWLibrary(drivePath: drivePath)
        async let portsTask = service.listHostUSBPorts()
        async let cacheTask = service.fetchContentCacheStatus()

        isScanningDevices = true
        isScanningIPSWs = true

        let (newReadiness, scanResult, ipsws, portInv, cacheStatus) = await (
            readinessTask, devicesTask, ipswTask, portsTask, cacheTask
        )
        self.readiness = newReadiness
        self.devices = scanResult.devices
        self.ignoredNonMSeriesCount = scanResult.ignoredNonMSeriesCount
        self.lastScanError = scanResult.errorMessage
        self.localIPSWs = ipsws
        if let best = DFUFirmwareEngineService.selectBestLocalIPSW(from: ipsws) {
            self.autoSelectedIPSWID = best.id
        } else {
            self.autoSelectedIPSWID = nil
        }
        syncSelectedIPSWAfterScan()
        self.hostPortInventory = portInv
        self.contentCacheStatus = cacheStatus
        self.contentCachePreflight = await Task.detached(priority: .utility) {
            AppleSiliconService.inspectContentCacheNetworkPreflight()
        }.value
        syncSelectedVDMPort(from: portInv)
        self.isScanningDevices = false
        self.isScanningIPSWs = false
    }

    func refreshDevicesAndReadiness() async {
        isScanningDevices = true
        async let r = service.checkReadiness()
        async let d = service.scanConnectedMSeriesDevices(catalog: models)
        async let p = service.listHostUSBPorts()
        let (newReadiness, scanResult, portInv) = await (r, d, p)
        self.readiness = newReadiness
        self.devices = scanResult.devices
        self.ignoredNonMSeriesCount = scanResult.ignoredNonMSeriesCount
        self.lastScanError = scanResult.errorMessage
        self.hostPortInventory = portInv
        syncSelectedVDMPort(from: portInv)
        self.isScanningDevices = false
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
        } else if let firstConnected = ports.first(where: \.isConnected) {
            selectedVDMPortRID = firstConnected.rid
        } else if let ridZero = ports.first(where: { $0.rid == 0 }) {
            selectedVDMPortRID = ridZero.rid
        } else if let first = ports.first {
            selectedVDMPortRID = first.rid
        }
    }

    // MARK: - Built-In 1-Click Put Mac into DFU & Restart Target Mac (VDM)

    func runVDMAction(_ action: VDMActionKind) async {
        guard !isRunningVDMAction else { return }
        guard !hasRunningJob else {
            vdmStatusIsError = true
            vdmStatusBanner = "Cannot send USB-PD VDM trigger while an Apple Silicon DFU restore/revive or IPSW download is active."
            return
        }
        postVDMPollTask?.cancel()
        isPollingPostVDM = false
        let baselineDFUECIDs = Set(
            devices
                .filter { $0.bootState == .dfu }
                .map { IntelT2DFUService.normalizeECID($0.ecid) }
        )
        let baselineUSBDFUCount = readiness?.nativeUSBDFUCount ?? 0
        isRunningVDMAction = true
        vdmStatusIsError = false
        vdmStatusBanner = action == .enterDFU
            ? "Sending Apple USB-PD DFU trigger on Host Port RID \(selectedVDMPortRID)..."
            : "Sending Apple USB-PD Restart trigger on Host Port RID \(selectedVDMPortRID)..."

        let result = await service.runVDMAction(action, rid: selectedVDMPortRID)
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
                ? "Restart VDM transmitted on RID \(selectedVDMPortRID) without peer ACK — verify target DFU USB-C port."
                : "Restart signal acknowledged on Port RID \(selectedVDMPortRID). Target Mac is rebooting cleanly."
            statusMessage = vdmStatusBanner
            try? await Task.sleep(for: .seconds(2))
            await refreshDevicesAndReadiness()
            return
        }

        // For DFU entry: immediately poll for up to 20s to catch fast-reboot M3/M4 targets
        vdmStatusIsError = false
        vdmStatusBanner = peerNoAck
            ? "DFU VDM sent (no peer ACK yet) — polling 20s for new True DFU Mac (approve 'Allow accessory?' if macOS prompts)..."
            : "DFU VDM acknowledged! Waiting for target Mac to enumerate in True DFU (approve 'Allow accessory to connect?' if macOS prompts)..."
        isPollingPostVDM = true

        postVDMPollTask = Task { [weak self] in
            guard let self else { return }
            for attempt in 1...12 {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(1600))
                if Task.isCancelled { break }
                await self.refreshDevicesAndReadiness()
                let currentDFU = self.devices.filter { $0.bootState == .dfu }
                let hasNewECID = currentDFU.contains { !baselineDFUECIDs.contains(IntelT2DFUService.normalizeECID($0.ecid)) }
                let usbCountIncreased = (self.readiness?.nativeUSBDFUCount ?? 0) > baselineUSBDFUCount
                if hasNewECID || usbCountIncreased || (baselineDFUECIDs.isEmpty && baselineUSBDFUCount == 0 && self.hasAnyDeviceInTrueDFU) {
                    self.isPollingPostVDM = false
                    self.vdmStatusIsError = false
                    self.vdmStatusBanner = "TRUE DFU READY — Target Apple Silicon Mac detected in True DFU mode."
                    self.statusMessage = self.vdmStatusBanner
                    return
                }
                if attempt == 4 {
                    self.vdmStatusBanner = "Still waiting for DFU enumeration... Click 'Allow' if macOS popped up 'Allow accessory to connect?', and confirm cable is in the Target's exact DFU port."
                }
            }
            if !Task.isCancelled {
                self.isPollingPostVDM = false
                self.vdmStatusIsError = true
                self.vdmStatusBanner = "DFU signal transmitted, but no True DFU Mac enumerated within 20s. Verify direct USB-C cable (no hub), exact Target DFU port (Apple 120694), or try another Host Port RID."
            }
        }
    }

    // MARK: - Interactive 10-Second Keyboard DFU Countdown Rescue

    func startDFUCountdownRescue() {
        stopDFUCountdownRescue()
        dfuCountdownPhase = .holdAllFourKeys
        dfuCountdownSeconds = 10

        dfuCountdownTask = Task { [weak self] in
            guard let self else { return }
            for remaining in stride(from: 10, through: 1, by: -1) {
                if Task.isCancelled { return }
                self.dfuCountdownSeconds = remaining
                try? await Task.sleep(for: .seconds(1))
            }
            if Task.isCancelled { return }

            self.dfuCountdownPhase = .releaseThreeKeepPower
            self.dfuCountdownSeconds = 0

            // Auto-poll every 2 seconds for up to 20 seconds while user keeps holding Power
            for _ in 0..<10 {
                if Task.isCancelled { return }
                await self.refreshDevicesAndReadiness()
                if self.hasAnyDeviceInTrueDFU {
                    self.dfuCountdownPhase = .detectedTrueDFU
                    self.statusMessage = "TRUE DFU READY — Target Mac switched cleanly into True DFU mode."
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
            if !Task.isCancelled && self.dfuCountdownPhase != .detectedTrueDFU {
                self.dfuCountdownPhase = .idle
            }
        }
    }

    func stopDFUCountdownRescue() {
        dfuCountdownTask?.cancel()
        dfuCountdownTask = nil
        dfuCountdownPhase = .idle
        dfuCountdownSeconds = 10
    }

    // MARK: - Without-DFU Host OS Content Cache Controls

    func refreshContentCacheStatus() async {
        async let statusTask = service.fetchContentCacheStatus()
        async let preflightTask = Task.detached(priority: .utility) {
            AppleSiliconService.inspectContentCacheNetworkPreflight()
        }.value
        let (st, pf) = await (statusTask, preflightTask)
        contentCacheStatus = st
        contentCachePreflight = pf
    }

    func bindContentCacheToInterface(_ iface: HostIPv4InterfaceInfo) async {
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        cacheCurrentStep = "Binding Content Caching to \(iface.interfaceName) (\(iface.ipAddress)) & activating..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.bindContentCacheToInterface(iface)
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(800))
        await refreshContentCacheStatus()
        isUpdatingContentCache = false
    }

    func resetContentCacheConfigAndRetry() async {
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        cacheCurrentStep = "Resetting Content Caching network config & retrying activation..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.resetContentCacheConfigAndRetry()
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(800))
        await refreshContentCacheStatus()
        isUpdatingContentCache = false
    }

    func toggleContentCache() async {
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        let currentlyActivated = contentCacheStatus?.activated ?? false
        if !currentlyActivated {
            contentCachePreflight = await Task.detached(priority: .utility) {
                AppleSiliconService.inspectContentCacheNetworkPreflight()
            }.value
            if let warn = contentCachePreflight.summaryWarning {
                appendCacheLine("[PREFLIGHT WARNING] \(warn)")
            }
        }
        cacheCurrentStep = currentlyActivated ? "Stopping Apple Content Caching..." : "Activating Apple Content Caching..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = currentlyActivated
            ? await service.deactivateContentCache()
            : await service.activateContentCache()
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(800))
        contentCacheStatus = await service.fetchContentCacheStatus()
        isUpdatingContentCache = false
    }

    func fixThunderboltBridgeCaching() async {
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        cacheCurrentStep = "Configuring LocalSubnetsOnly = false for Thunderbolt Bridge NAT..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.configureThunderboltBridgeCaching()
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(600))
        contentCacheStatus = await service.fetchContentCacheStatus()
        isUpdatingContentCache = false
    }

    func moveContentCacheToDrive(_ drivePath: String) async {
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        cacheCurrentStep = "Moving Apple Content Cache to \(drivePath)..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.moveContentCache(toDrive: drivePath)
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(800))
        contentCacheStatus = await service.fetchContentCacheStatus()
        isUpdatingContentCache = false
    }

    func flushSharedContentCache() async {
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        cacheCurrentStep = "Flushing Apple Shared Content Cache..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.flushSharedContentCache()
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(600))
        contentCacheStatus = await service.fetchContentCacheStatus()
        isUpdatingContentCache = false
    }

    func clearCacheConsole() {
        cacheConsoleLines.removeAll()
        cacheLastResult = nil
        cacheDidFail = false
    }

    // MARK: - Apple Silicon Clean User Data & OOBE ("Hello" Screen) Engine

    func runLocalOOBEPreflight() async {
        guard !isRunningOOBE else { return }
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Apple Silicon OOBE pre-flight inspection")
        defer { sleepManager.endActivity() }
        oobeDidFail = false
        oobeProgress = 0.25
        oobeCurrentStep = "Inspecting Apple Silicon hardware, Volume Owners & Find My status..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil
        oobeConsoleLines.removeAll()

        let report = await oobeService.runLocalPreflight { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendOOBELine(line)
            }
        }
        oobePreflight = report
        oobeProgress = 1.0
        oobeCompletedAt = Date()
        oobeCurrentStep = "Pre-flight inspection complete"
        oobeLastResult = report.canLaunchEraseAssistant
            ? "Apple Silicon OOBE Ready (\(report.localUsers.count) user(s), \(report.volumeOwnerCount) Volume Owner(s))."
            : (report.warnings.first ?? "Pre-flight complete.")
        statusMessage = oobeLastResult
        isRunningOOBE = false
    }

    func launchLocalEraseAssistant(drivePath: String) async {
        guard !isRunningOOBE else { return }
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Apple Silicon Erase All Content & Settings")
        defer { sleepManager.endActivity() }
        oobeDidFail = false
        oobeProgress = 0.5
        oobeCurrentStep = "Launching Apple Erase All Content & Settings..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil

        let res = await oobeService.launchLocalEraseAssistant { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendOOBELine(line)
            }
        }
        oobeDidFail = !res.success
        oobeProgress = res.success ? 1.0 : oobeProgress
        oobeCompletedAt = Date()
        oobeCurrentStep = res.success ? "Erase Assistant launched" : "Failed to launch Erase Assistant"
        oobeLastResult = res.message
        statusMessage = res.message
        isRunningOOBE = false

        _ = await auditService.saveJobLog(
            title: "MSeries_OOBE_EraseAssistant",
            lines: oobeConsoleLines.map(\.text),
            toDrive: drivePath
        )
    }

    func deleteExtraLocalUser(_ user: AppleSiliconLocalUserInfo, drivePath: String) async {
        guard !isRunningOOBE else { return }
        let allUsers = oobePreflight?.localUsers ?? []
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Apple Silicon secondary account cleanup")
        defer { sleepManager.endActivity() }
        oobeDidFail = false
        oobeProgress = 0.35
        oobeCurrentStep = "Removing secondary account '\(user.username)' (preserving Volume Owner)..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil

        let res = await oobeService.deleteExtraLocalUser(user: user, allUsers: allUsers) { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendOOBELine(line)
            }
        }
        oobeDidFail = !res.success
        oobeProgress = res.success ? 1.0 : oobeProgress
        oobeCompletedAt = Date()
        oobeCurrentStep = res.success ? "Secondary account removed" : "Account cleanup blocked/failed"
        oobeLastResult = res.message
        statusMessage = res.message
        isRunningOOBE = false

        _ = await auditService.saveJobLog(
            title: "MSeries_CleanUser_\(user.username)",
            lines: oobeConsoleLines.map(\.text),
            toDrive: drivePath
        )

        if res.success {
            await runLocalOOBEPreflight()
        }
    }

    func deployMOOBEHelpers(toDrive drivePath: String) async {
        guard !isRunningOOBE else { return }
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Deploying Apple Silicon OOBE helpers")
        defer { sleepManager.endActivity() }
        oobeDidFail = false
        oobeProgress = 0.4
        oobeCurrentStep = "Deploying m-oobe & M-Series OOBE Reset.command to \(drivePath)..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil

        let res = await oobeService.deployMOOBEHelpers(toDrive: drivePath) { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendOOBELine(line)
            }
        }
        oobeDidFail = !res.success
        oobeProgress = res.success ? 1.0 : oobeProgress
        oobeCompletedAt = Date()
        oobeCurrentStep = res.success ? "M-Series OOBE drive helpers deployed" : "Deploy failed"
        oobeLastResult = res.message
        statusMessage = res.message
        isRunningOOBE = false
    }

    func runRemoteSSHInspect(host: String, adminUser: String) async {
        guard !isRunningOOBE else { return }
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Apple Silicon remote SSH inspection")
        defer { sleepManager.endActivity() }
        oobeDidFail = false
        oobeProgress = 0.4
        oobeCurrentStep = "Connecting via SSH to \(host)..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil

        let res = await oobeService.runRemoteSSHInspect(host: host, adminUser: adminUser) { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendOOBELine(line)
            }
        }
        oobeDidFail = !res.success
        oobeProgress = res.success ? 1.0 : oobeProgress
        oobeCompletedAt = Date()
        oobeCurrentStep = res.success ? "Remote inspection complete" : "Remote SSH failed"
        oobeLastResult = res.message
        statusMessage = res.message
        isRunningOOBE = false
    }

    func runRemoteSSHLaunchEraseAssistant(host: String, adminUser: String, drivePath: String) async {
        guard !isRunningOOBE else { return }
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Apple Silicon remote Erase Assistant")
        defer { sleepManager.endActivity() }
        oobeDidFail = false
        oobeProgress = 0.5
        oobeCurrentStep = "Launching Erase Assistant on remote M-Series Mac (\(host))..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil

        let res = await oobeService.runRemoteSSHLaunchEraseAssistant(host: host, adminUser: adminUser) { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendOOBELine(line)
            }
        }
        oobeDidFail = !res.success
        oobeProgress = res.success ? 1.0 : oobeProgress
        oobeCompletedAt = Date()
        oobeCurrentStep = res.success ? "Erase Assistant opened on remote screen" : "Remote launch failed"
        oobeLastResult = res.message
        statusMessage = res.message
        isRunningOOBE = false

        _ = await auditService.saveJobLog(
            title: "MSeries_RemoteOOBE_\(host)",
            lines: oobeConsoleLines.map(\.text),
            toDrive: drivePath
        )
    }

    func clearOOBEConsole() {
        oobeConsoleLines.removeAll()
        oobeLastResult = nil
        oobeDidFail = false
        oobeProgress = 0
    }

    func moveConfiguratorMacIPSWsToDrive(drivePath: String) async {
        guard !isManagingConfiguratorCache else { return }
        isManagingConfiguratorCache = true
        statusMessage = "Moving cached UniversalMac IPSW(s) to \(drivePath)/ipsw..."
        let res = await service.moveConfiguratorMacIPSWsToDrive(drivePath: drivePath)
        isManagingConfiguratorCache = false
        statusMessage = res.message
        await refreshAll(drivePath: drivePath)
    }

    func clearConfiguratorFirmwareCache(drivePath: String) async {
        guard !isManagingConfiguratorCache else { return }
        isManagingConfiguratorCache = true
        statusMessage = "Clearing Apple Configurator Firmware cache..."
        let res = await service.clearConfiguratorFirmwareCache()
        isManagingConfiguratorCache = false
        statusMessage = res.message
        await refreshDevicesAndReadiness()
    }

    func openPrivacyAndSecuritySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
    }

    func openInternetSharingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Local IPSW Library & Official Apple Feed

    func refreshLocalIPSWs(drivePath: String) async {
        isScanningIPSWs = true
        self.localIPSWs = await firmwareEngine.scanLocalIPSWLibrary(for: .appleSiliconMacOS, drivePath: drivePath)
        if let best = DFUFirmwareEngineService.selectBestLocalIPSW(from: self.localIPSWs) {
            self.autoSelectedIPSWID = best.id
        } else {
            self.autoSelectedIPSWID = nil
        }
        syncSelectedIPSWAfterScan()
        self.isScanningIPSWs = false
    }

    /// Built-In Auto-Firmware Engine (Apple Silicon M-Series):
    /// Checks official Apple MESU + signed CDN fallback, compares against local IPSWs,
    /// and automatically selects the newest verified local macOS IPSW.
    func checkForLatestMacOSFirmware(drivePath: String) async {
        guard !isCheckingFirmware else { return }
        isCheckingFirmware = true
        officialFeedError = nil
        let result = await firmwareEngine.checkLatestFirmware(for: .appleSiliconMacOS, drivePath: drivePath)
        self.lastFirmwareCheck = result
        self.localIPSWs = result.localIPSWs
        self.officialFeedEntries = result.remoteEntries
        self.officialFeedError = result.errorMessage
        self.autoSelectedIPSWID = result.autoSelectedLocalIPSW?.id
        syncSelectedIPSWAfterScan()
        self.statusMessage = result.statusSummary
        self.isCheckingFirmware = false
    }

    func downloadLatestMacOSAndAutoSelect(drivePath: String) async {
        guard !isDownloadingIPSW else { return }
        if officialFeedEntries.isEmpty {
            await checkForLatestMacOSFirmware(drivePath: drivePath)
        }
        guard let latest = officialFeedEntries.first else {
            statusMessage = officialFeedError ?? "No signed macOS IPSW found in Apple feed."
            return
        }
        await downloadOfficialIPSW(entry: latest, toDrive: drivePath)
        if let best = DFUFirmwareEngineService.selectBestLocalIPSW(from: localIPSWs) {
            self.autoSelectedIPSWID = best.id
            self.selectedIPSWID = best.id
            self.lastFirmwareCheck = FirmwareCheckResult(
                track: .appleSiliconMacOS,
                localIPSWs: localIPSWs,
                remoteEntries: officialFeedEntries,
                autoSelectedLocalIPSW: best,
                latestRemoteEntry: officialFeedEntries.first,
                updateAvailable: DFUFirmwareEngineService.isRemoteNewer(officialFeedEntries.first, thanLocal: best),
                feedSourceLabel: lastFirmwareCheck?.feedSourceLabel ?? "Apple MESU Official Feed",
                checkedAt: Date(),
                errorMessage: nil
            )
        }
    }

    func fetchOfficialAppleIPSWs() async {
        isFetchingOfficialFeed = true
        officialFeedError = nil
        do {
            let entries = try await service.fetchOfficialIPSWCatalog()
            self.officialFeedEntries = entries
            if entries.isEmpty {
                self.officialFeedError = "Apple's IPSW feed returned no UniversalMac entries."
            }
        } catch {
            self.officialFeedError = error.localizedDescription
        }
        isFetchingOfficialFeed = false
    }

    func downloadOfficialIPSW(entry: OfficialIPSWFeedEntry, toDrive drivePath: String) async {
        guard !isDownloadingIPSW else { return }
        let jobID = UUID()
        activeDownloadJobID = jobID
        isDownloadingIPSW = true
        ipswDownloadTitle = "IPSW Download — \(entry.displayLabel)"
        ipswDownloadProgress = 0.01
        ipswDownloadStep = "Preparing IPSW download..."
        ipswDownloadLog = []
        ipswDownloadStartedAt = Date()
        ipswDownloadCompletedAt = nil
        ipswDownloadDidFail = false
        ipswDownloadResult = nil
        sleepManager.beginActivity(reason: "Downloading macOS IPSW \(entry.displayLabel)")
        defer { sleepManager.endActivity() }

        let result = await firmwareEngine.downloadFirmware(
            entry: entry,
            track: .appleSiliconMacOS,
            toDrive: drivePath,
            jobID: jobID,
            onLine: { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.appendDownloadLine(line)
                }
            },
            onProgress: { [weak self] pct, step in
                Task { @MainActor [weak self] in
                    guard let self, self.isDownloadingIPSW else { return }
                    self.ipswDownloadProgress = pct
                    self.ipswDownloadStep = step
                }
            }
        )

        await Task.yield()
        isDownloadingIPSW = false
        ipswDownloadCompletedAt = Date()
        ipswDownloadDidFail = !result.success
        ipswDownloadResult = result.message
        if result.success { ipswDownloadProgress = 1.0 }
        activeDownloadJobID = nil
        statusMessage = result.message
        _ = await auditService.saveJobLog(
            title: "IPSW_Download_\(entry.productVersion)",
            lines: ipswDownloadLog.map(\.text),
            toDrive: drivePath
        )
        await refreshLocalIPSWs(drivePath: drivePath)
    }

    func cancelIPSWDownload() {
        if let id = activeDownloadJobID {
            firmwareEngine.cancelDownload(jobID: id)
            _ = service.processRegistry.cancel(id: id)
            ipswDownloadStep = "Cancelling download..."
        }
    }

    func importIPSWs(urls: [URL], toDrive drivePath: String) async {
        guard !urls.isEmpty else { return }
        sleepManager.beginActivity(reason: "Importing Apple Silicon IPSW(s)")
        defer { sleepManager.endActivity() }
        var imported = 0
        var lastError: String?
        for url in urls {
            do {
                _ = try await service.importLocalIPSW(from: url, toDrive: drivePath)
                imported += 1
            } catch {
                lastError = error.localizedDescription
            }
        }
        await refreshLocalIPSWs(drivePath: drivePath)
        if imported > 0 {
            statusMessage = "Imported \(imported) .ipsw file(s) into \(drivePath)/ipsw."
        } else if let lastError {
            statusMessage = lastError
        }
    }

    func deleteIPSW(_ ipsw: IPSWImageInfo, drivePath: String) async {
        do {
            try await service.deleteLocalIPSW(ipsw, drivePath: drivePath)
            statusMessage = "Deleted \(ipsw.fileName)."
            await refreshLocalIPSWs(drivePath: drivePath)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func quitAppleConfiguratorGUIAndRefresh() async {
        _ = AppleSiliconService.quitAppleConfiguratorGUI()
        try? await Task.sleep(for: .milliseconds(500))
        await refreshDevicesAndReadiness()
    }

    func openAppleConfiguratorInAppStore() {
        if let url = URL(string: AppleSiliconService.appleConfiguratorAppStoreURL) {
            NSWorkspace.shared.open(url)
        }
    }

    func openFinderForDFU() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: "/")])
    }

    // MARK: - Parallel ECID-Targeted DFU Restore / Revive

    func runDFUBatch(
        devices targetDevices: [AppleSiliconDevice],
        operation: AppleSiliconOperationKind,
        ipsw: IPSWImageInfo?,
        drivePath: String,
        dryRun: Bool,
        onAuditUpdated: @escaping @MainActor () async -> Void
    ) async {
        let eligible = targetDevices.filter { !runningDeviceECIDs.contains($0.ecid) }
        guard !eligible.isEmpty else {
            statusMessage = "Select at least one connected Apple Silicon Mac in DFU/Recovery mode first."
            return
        }

        if !dryRun && AppleSiliconService.isAppleConfiguratorGUIRunning() {
            statusMessage = "Quit Apple Configurator GUI first so it does not conflict with cfgutil over USB DFU."
            return
        }

        var launched: [(UUID, AppleSiliconDevice)] = []
        for device in eligible {
            let jobID = UUID()
            let job = AppleSiliconJobState(
                id: jobID,
                ecid: device.ecid,
                deviceLabel: device.displayName,
                operation: operation,
                ipswName: ipsw?.fileName ?? "Latest Signed macOS (Apple)",
                currentStep: dryRun ? "[Dry-Run] Preparing..." : "Starting \(operation.displayTitle)...",
                progress: 0.02,
                isRunning: true,
                isDryRun: dryRun,
                didFail: false,
                lastResultMessage: nil,
                startedAt: Date(),
                completedAt: nil,
                consoleLines: [],
                diagnosis: nil
            )
            jobs.insert(job, at: 0)
            if selectedJobID == nil {
                selectedJobID = jobID
            }
            launched.append((jobID, device))
        }
        selectedJobID = launched.first?.0
        trimOldCompletedJobs()
        sleepManager.beginActivity(reason: "Apple Silicon \(operation.displayTitle) (\(launched.count) device(s))")
        defer { sleepManager.endActivity() }

        await withTaskGroup(of: Void.self) { group in
            for (jobID, device) in launched {
                group.addTask { [weak self] in
                    guard let self else { return }
                    let startedAt = Date()
                    let outcome = await self.service.runDFUOperation(
                        device: device,
                        operation: operation,
                        ipsw: ipsw,
                        dryRun: dryRun,
                        jobID: jobID,
                        onLine: { [weak self] line in
                            Task { @MainActor [weak self] in
                                self?.appendJobLine(jobID: jobID, text: line)
                            }
                        },
                        onRawLine: { [weak self] rawLine in
                            Task { @MainActor [weak self] in
                                self?.appendJobRawLine(jobID: jobID, text: rawLine)
                            }
                        },
                        onProgress: { [weak self] pct, step in
                            Task { @MainActor [weak self] in
                                self?.updateJobProgress(jobID: jobID, progress: pct, step: step)
                            }
                        }
                    )

                    await Task.yield()
                    let elapsed = max(1, Int(Date().timeIntervalSince(startedAt)))
                    await self.finishJob(
                        jobID: jobID,
                        device: device,
                        operation: operation,
                        ipsw: ipsw,
                        drivePath: drivePath,
                        dryRun: dryRun,
                        exitCode: outcome.exitCode,
                        summary: outcome.summary,
                        diagnosis: outcome.diagnosis,
                        durationSeconds: elapsed
                    )
                }
            }
        }

        trimOldCompletedJobs()
        await onAuditUpdated()
        await refreshDevicesAndReadiness()
    }

    func cancelJob(id: UUID) {
        if service.processRegistry.cancel(id: id) {
            updateJobProgress(jobID: id, progress: 0, step: "Cancelling cfgutil operation...")
        }
    }

    func cancelAllActive() {
        postVDMPollTask?.cancel()
        dfuCountdownTask?.cancel()
        service.processRegistry.cancelAll()
    }

    func clearFinishedJobs() {
        jobs.removeAll { !$0.isRunning }
        if let selectedJobID, !jobs.contains(where: { $0.id == selectedJobID }) {
            self.selectedJobID = jobs.first?.id
        }
    }

    // MARK: - Internal State Updates & Audit Logging

    private func appendDownloadLine(_ text: String) {
        let id = nextLineID
        nextLineID += 1
        ipswDownloadLog.append(ConsoleLine(id: id, text: text))
        if ipswDownloadLog.count > 400 {
            ipswDownloadLog.removeFirst(ipswDownloadLog.count - 400)
        }
    }

    private func appendCacheLine(_ text: String) {
        let id = nextLineID
        nextLineID += 1
        cacheConsoleLines.append(ConsoleLine(id: id, text: text))
        if cacheConsoleLines.count > 400 {
            cacheConsoleLines.removeFirst(cacheConsoleLines.count - 400)
        }
    }

    private func appendOOBELine(_ text: String) {
        let id = nextLineID
        nextLineID += 1
        oobeConsoleLines.append(ConsoleLine(id: id, text: text))
        if oobeConsoleLines.count > 600 {
            oobeConsoleLines.removeFirst(oobeConsoleLines.count - 600)
        }
    }

    private func appendJobLine(jobID: UUID, text: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        let id = nextLineID
        nextLineID += 1
        jobs[idx].consoleLines.append(ConsoleLine(id: id, text: text))
        if jobs[idx].consoleLines.count > 1200 {
            jobs[idx].consoleLines.removeFirst(jobs[idx].consoleLines.count - 1200)
        }
    }

    private func appendJobRawLine(jobID: UUID, text: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        let id = nextLineID
        nextLineID += 1
        jobs[idx].rawConsoleLines.append(ConsoleLine(id: id, text: text))
        if jobs[idx].rawConsoleLines.count > 2000 {
            jobs[idx].rawConsoleLines.removeFirst(jobs[idx].rawConsoleLines.count - 2000)
        }
    }

    private func updateJobProgress(jobID: UUID, progress: Double, step: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }), jobs[idx].isRunning else { return }
        if progress > 0 {
            jobs[idx].progress = progress
        }
        jobs[idx].currentStep = step
    }

    private func finishJob(
        jobID: UUID,
        device: AppleSiliconDevice,
        operation: AppleSiliconOperationKind,
        ipsw: IPSWImageInfo?,
        drivePath: String,
        dryRun: Bool,
        exitCode: Int32,
        summary: String,
        diagnosis: DFUErrorDiagnosis?,
        durationSeconds: Int
    ) async {
        if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            jobs[idx].isRunning = false
            jobs[idx].didFail = (exitCode != 0)
            jobs[idx].progress = (exitCode == 0) ? 1.0 : jobs[idx].progress
            jobs[idx].completedAt = Date()
            jobs[idx].lastResultMessage = summary
            if exitCode == 0 {
                jobs[idx].currentStep = "Completed"
            } else if diagnosis?.isLikelyPostFlashSuccess == true {
                jobs[idx].currentStep = "Check Target Mac Screen — Post-Step-4 Transition Timeout (exit \(exitCode))"
            } else {
                jobs[idx].currentStep = "Failed (exit \(exitCode))"
            }
            jobs[idx].diagnosis = diagnosis
        }
        statusMessage = summary

        guard !dryRun else { return }

        let succeeded = (exitCode == 0 || diagnosis?.isLikelyPostFlashSuccess == true)
        let completionLabel = device.displayName
        let completionMode = "M-Series \(operation.rawValue)"
        if let onDeviceCompleted = self.onDeviceCompleted {
            onDeviceCompleted(completionLabel, completionMode, summary, succeeded)
        } else {
            BenchCompletionAlertService.shared.announceCompletion(
                deviceLabel: completionLabel,
                modeLabel: completionMode,
                succeeded: succeeded
            )
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            let notifTitle = succeeded
                ? "M-Series \(operation.rawValue) Complete"
                : "M-Series \(operation.rawValue) Needs Attention"
            auditService.postNotification(title: notifTitle, body: summary)
        }

        let df = ISO8601DateFormatter()
        df.formatOptions = [.withInternetDateTime]
        let ts = df.string(from: Date())
        let status = (exitCode == 0) ? "SUCCESS" : "FAILED"
        let chip = device.matchedModel?.chipFamily ?? "Apple Silicon"
        let modelID = device.deviceType.isEmpty ? "AppleSilicon" : device.deviceType
        let modelName = device.displayName
        let serial = device.serialNumber.isEmpty ? "ECID:\(device.ecid)" : device.serialNumber
        let imageLabel = ipsw?.fileName ?? "Apple-Latest-IPSW"
        let osLabel = ipsw?.displayLabel ?? "Latest Signed macOS"
        let notes = "ECID=\(device.ecid); State=\(device.bootState.rawValue)"

        let csvFields = [
            ts,
            operation.rawValue,
            serial,
            modelID,
            modelName,
            chip,
            "Unified",
            "Internal Apple SSD",
            "N/A",
            "N/A",
            imageLabel,
            osLabel,
            "\(durationSeconds)",
            status,
            notes
        ]
        let csvRow = csvFields.map(Self.escapeCSV).joined(separator: ",")
        let operatorName = self.operatorUsernameProvider?()
        let savedAudit = await auditService.appendRawAuditCSVRow(
            csvRow,
            toDrive: drivePath,
            operatorUsername: operatorName
        )
        if savedAudit {
            onAuditEntryRecorded?(csvRow, operatorName)
        }

        // Archive full Apple Silicon DFU console log to <drivePath>/logs/jobs/
        if let job = jobs.first(where: { $0.id == jobID }) {
            let logLines = job.consoleLines.map(\.text)
            let logTitle = "\(operation.rawValue)_\(device.displayName)_\(device.ecid)"
            _ = await auditService.saveJobLog(title: logTitle, lines: logLines, toDrive: drivePath)
        }
        trimOldCompletedJobs()
    }

    private func trimOldCompletedJobs() {
        // Clear verbose raw diagnostic console buffers on older completed jobs (keep 3 most recent & selected)
        var finishedSeen = 0
        for idx in jobs.indices where !jobs[idx].isRunning {
            finishedSeen += 1
            if finishedSeen > 3 && jobs[idx].id != selectedJobID && !jobs[idx].rawConsoleLines.isEmpty {
                jobs[idx].rawConsoleLines.removeAll()
            }
        }

        // Cap retained finished jobs at 20 (oldest completed jobs are at the tail since new jobs insert at 0)
        var finishedCount = jobs.filter { !$0.isRunning }.count
        while finishedCount > 20 {
            if let removeIdx = jobs.lastIndex(where: { !$0.isRunning && $0.id != selectedJobID }) {
                jobs.remove(at: removeIdx)
                finishedCount -= 1
            } else if let removeIdx = jobs.lastIndex(where: { !$0.isRunning }) {
                jobs.remove(at: removeIdx)
                finishedCount -= 1
            } else {
                break
            }
        }
    }

    private static func escapeCSV(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
        if escaped.contains(",") || escaped.contains("\"") || escaped.contains("\n") {
            return "\"\(escaped)\""
        }
        return escaped
    }
}
