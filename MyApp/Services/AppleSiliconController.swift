//
//  AppleSiliconController.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Foundation
import Observation
import os

extension DFUHostConflictStatus {
    nonisolated static let clean = DFUHostConflictStatus(
        configuratorGUIRunning: false,
        finderDevicesUIRunning: false,
        ampDevicesAgentRunning: false,
        ampDiscoveryAgentRunning: false,
        finderActiveRestoreLogPath: nil,
        isFinderDiscoverySuspended: false
    )
}

@Observable
@MainActor
final class AppleSiliconController {
    @ObservationIgnored var operatorUsernameProvider: (@MainActor () -> String)?
    @ObservationIgnored var isAdminProvider: (@MainActor () -> Bool)?
    @ObservationIgnored var permissionProvider: (@MainActor (AppFunctionPermission) -> Bool)?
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
    var contentCacheServedRateMBps: Double = 0
    var isUpdatingContentCache: Bool = false
    var isTestingCacheReachability: Bool = false
    var isWarmingContentCache: Bool = false
    var isAutoActivateOnLinkArmed: Bool = false
    var isManagingConfiguratorCache: Bool = false
    var cacheConsoleLines: [ConsoleLine] = []
    var cacheCurrentStep: String = ""
    var cacheDidFail: Bool = false
    var cacheLastResult: String?
    @ObservationIgnored private var cachePollingTask: Task<Void, Never>?
    @ObservationIgnored private var lastCacheBytesReturned: Int64?
    @ObservationIgnored private var lastCacheSampleAt: Date?

    // Apple Silicon Clean User Data & OOBE ("Hello" Screen) Engine State
    var oobePreflight: AppleSiliconOOBEPreflight?
    var latestOOBEInspection: OOBEInspectionSnapshot? = nil
    var isRunningOOBE: Bool = false
    var isErasingOOBEPanics: Bool = false
    var oobeConsoleLines: [ConsoleLine] = []
    var oobeProgress: Double = 0
    var oobeCurrentStep: String = ""
    var oobeStartedAt: Date?
    var oobeCompletedAt: Date?
    var oobeDidFail: Bool = false
    var oobeLastResult: String?
    @ObservationIgnored private var activeOOBETask: Task<Void, Never>?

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

    // Host Conflict Guard & Millisecond Forensic Capture State (Capability A)
    var blockAppleConfiguratorGUI: Bool = true
    var guardFinderDFUTakeover: Bool = true
    var hostConflictStatus: DFUHostConflictStatus = .clean
    var isPassiveForensicCaptureActive: Bool = false
    var passiveForensicLogPath: String? = nil
    var passiveForensicLines: [ConsoleLine] = []
    @ObservationIgnored private var passiveForensicLogger: DFUForensicSessionLogger?
    @ObservationIgnored private var passiveUnifiedMonitor: DeviceServiceLiveMonitor?

    // Smart (!) Exclamation-Mark Recovery Engine State (Capability B)
    var exclamationRescueStage: ExclamationRescueStage = .idle
    var exclamationRescueStrategy: ExclamationRescueStrategy = .cleanRestore
    var exclamationRescueDevice: AppleSiliconDevice? = nil
    var exclamationRescueMatchedIPSW: IPSWImageInfo? = nil
    var exclamationRescueRecommendedRemoteIPSW: OfficialIPSWFeedEntry? = nil
    var exclamationRescueHostOSWarning: String? = nil
    var exclamationRescueMessage: String = ""
    var isRunningExclamationRescue: Bool = false
    @ObservationIgnored private var exclamationRescueTask: Task<Void, Never>?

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
        !runningJobs.isEmpty || isDownloadingIPSW || isRunningExclamationRescue
    }

    var runningDeviceECIDs: Set<String> {
        Set(runningJobs.map { ECIDNormalizer.canonicalKey($0.ecid) })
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
        async let conflictTask = Task.detached(priority: .utility) {
            DFUHostConflictGuard.shared.inspectHostConflicts()
        }.value

        isScanningDevices = true
        isScanningIPSWs = true

        let (newReadiness, scanResult, ipsws, portInv, cacheStatus, conflict) = await (
            readinessTask, devicesTask, ipswTask, portsTask, cacheTask, conflictTask
        )
        self.readiness = newReadiness
        self.devices = scanResult.devices
        self.ignoredNonMSeriesCount = scanResult.ignoredNonMSeriesCount
        self.lastScanError = scanResult.errorMessage
        self.hostConflictStatus = conflict
        self.localIPSWs = ipsws
        if let best = DFUFirmwareEngineService.selectBestLocalIPSW(from: ipsws) {
            self.autoSelectedIPSWID = best.id
        } else {
            self.autoSelectedIPSWID = nil
        }
        syncSelectedIPSWAfterScan()
        self.hostPortInventory = portInv
        updateContentCacheTelemetry(with: cacheStatus)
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
        async let c = Task.detached(priority: .utility) {
            DFUHostConflictGuard.shared.inspectHostConflicts()
        }.value
        let (newReadiness, scanResult, portInv, conflict) = await (r, d, p, c)
        self.readiness = newReadiness
        self.devices = scanResult.devices
        self.ignoredNonMSeriesCount = scanResult.ignoredNonMSeriesCount
        self.lastScanError = scanResult.errorMessage
        self.hostPortInventory = portInv
        self.hostConflictStatus = conflict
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
        guard requirePermission(.appleSiliconVDM, action: "send USB-PD VDM DFU/Restart triggers") else {
            vdmStatusIsError = true
            vdmStatusBanner = statusMessage
            return
        }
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
                .map { ECIDNormalizer.canonicalKey($0.ecid) }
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
                let hasNewECID = currentDFU.contains { !baselineDFUECIDs.contains(ECIDNormalizer.canonicalKey($0.ecid)) }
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

    // MARK: - Granular Permission & Role Guard

    func hasPermission(_ permission: AppFunctionPermission) -> Bool {
        if let provider = permissionProvider {
            return provider(permission)
        }
        return isAdminProvider?() ?? false
    }

    @discardableResult
    private func requirePermission(
        _ permission: AppFunctionPermission,
        action: String,
        logToCacheConsole: Bool = false
    ) -> Bool {
        guard hasPermission(permission) else {
            let msg = "Permission required: your account does not have access to \(action). Ask an Administrator in User Management."
            statusMessage = msg
            if logToCacheConsole {
                cacheDidFail = true
                cacheLastResult = msg
                appendCacheLine("[ERROR] \(msg)")
            }
            return false
        }
        return true
    }

    // MARK: - Without-DFU Host OS Content Cache Controls & Auto-Polling

    private func applyLocatorResult(
        to status: ContentCacheStatus,
        reachable: Bool?,
        detail: String?
    ) -> ContentCacheStatus {
        ContentCacheStatus(
            activated: status.activated,
            active: status.active,
            port: status.port,
            cacheUsedBytes: status.cacheUsedBytes,
            cacheFreeBytes: status.cacheFreeBytes,
            bytesReturnedToClients: status.bytesReturnedToClients,
            bytesStoredFromOrigin: status.bytesStoredFromOrigin,
            cachePath: status.cachePath,
            localSubnetsOnly: status.localSubnetsOnly,
            thunderboltBridgeActive: status.thunderboltBridgeActive,
            errorMessage: status.errorMessage,
            startupStatus: status.startupStatus,
            registrationStatus: status.registrationStatus,
            registrationResponseCode: status.registrationResponseCode,
            registrationError: status.registrationError,
            privateAddresses: status.privateAddresses,
            publicAddress: status.publicAddress,
            configuredInterface: status.configuredInterface,
            configuredListenRangesOnly: status.configuredListenRangesOnly,
            configuredListenRanges: status.configuredListenRanges,
            activeBridgeInterfaces: status.activeBridgeInterfaces,
            canActivate: status.canActivate,
            canActivateReason: status.canActivateReason,
            cacheStatus: status.cacheStatus,
            alerts: status.alerts,
            allowSharedCaching: status.allowSharedCaching,
            cacheLimitBytes: status.cacheLimitBytes,
            reservedVolumeSpaceBytes: status.reservedVolumeSpaceBytes,
            macSoftwareCachedBytes: status.macSoftwareCachedBytes,
            totalBytesDropped: status.totalBytesDropped,
            internetSharingEnabled: status.internetSharingEnabled,
            internetSharingPrimaryInterface: status.internetSharingPrimaryInterface,
            internetSharingDevices: status.internetSharingDevices,
            configuredIdleBridgeInterfaces: status.configuredIdleBridgeInterfaces,
            dataPathHealthError: status.dataPathHealthError,
            dataPathIsExternal: status.dataPathIsExternal,
            locatorReachable: reachable,
            locatorDetail: detail
        )
    }

    private func updateContentCacheTelemetry(
        with newStatus: ContentCacheStatus,
        overrideLocator: (reachable: Bool, detail: String)? = nil
    ) {
        let now = Date()
        if newStatus.active,
           let prevBytes = lastCacheBytesReturned,
           let prevTime = lastCacheSampleAt {
            let dt = now.timeIntervalSince(prevTime)
            let deltaBytes = newStatus.bytesReturnedToClients - prevBytes
            if dt >= 0.5 && deltaBytes >= 0 {
                contentCacheServedRateMBps = (Double(deltaBytes) / dt) / 1_000_000.0
            } else if deltaBytes < 0 {
                contentCacheServedRateMBps = 0
            }
        } else if !newStatus.active {
            contentCacheServedRateMBps = 0
        }
        lastCacheBytesReturned = newStatus.bytesReturnedToClients
        lastCacheSampleAt = now

        if let overrideLocator {
            contentCacheStatus = applyLocatorResult(
                to: newStatus,
                reachable: overrideLocator.reachable,
                detail: overrideLocator.detail
            )
        } else if newStatus.locatorReachable == nil,
                  newStatus.active,
                  let prevReach = contentCacheStatus?.locatorReachable {
            contentCacheStatus = applyLocatorResult(
                to: newStatus,
                reachable: prevReach,
                detail: contentCacheStatus?.locatorDetail
            )
        } else {
            contentCacheStatus = newStatus
        }
    }

    func startContentCacheAutoPolling() {
        if let existing = cachePollingTask, !existing.isCancelled {
            return
        }
        cachePollingTask = Task { [weak self] in
            var tickCount = 0
            while !Task.isCancelled {
                guard let self else { return }
                let intervalSeconds: Int
                if self.contentCacheStatus?.lifecycleState == .starting {
                    intervalSeconds = 2
                } else if self.isAutoActivateOnLinkArmed {
                    intervalSeconds = 4
                } else if self.contentCacheStatus?.lifecycleState == .active {
                    intervalSeconds = 5
                } else {
                    intervalSeconds = 15
                }
                try? await Task.sleep(for: .seconds(intervalSeconds))
                if Task.isCancelled { break }
                if self.isUpdatingContentCache || self.isWarmingContentCache {
                    continue
                }
                tickCount += 1
                let st = await self.service.fetchContentCacheStatus()
                if Task.isCancelled { break }
                self.updateContentCacheTelemetry(with: st)
                if self.isAutoActivateOnLinkArmed && st.active {
                    self.isAutoActivateOnLinkArmed = false
                    self.appendCacheLine("[AUTO-ACTIVATE] Host Content Cache is already active on port \(st.port) — watcher disarmed.")
                }
                if self.isAutoActivateOnLinkArmed || tickCount % 3 == 0 {
                    let pf = await Task.detached(priority: .utility) {
                        AppleSiliconService.inspectContentCacheNetworkPreflight()
                    }.value
                    if !Task.isCancelled {
                        self.contentCachePreflight = pf
                        if self.isAutoActivateOnLinkArmed {
                            switch pf.adaptiveMode {
                            case .autoBindActiveRFC1918(let iface, let ip, _):
                                self.isAutoActivateOnLinkArmed = false
                                self.appendCacheLine("[AUTO-ACTIVATE] Detected active RFC 1918 interface \(iface) (\(ip)) — automatically binding & activating Host Content Cache!")
                                await self.configureBenchContentCache()
                            case .autoDefaultHost(let iface, let ip):
                                self.isAutoActivateOnLinkArmed = false
                                self.appendCacheLine("[AUTO-ACTIVATE] Host primary network switched to RFC 1918 (\(iface) = \(ip)) — automatically activating Host Content Cache!")
                                await self.configureBenchContentCache()
                            case .needsActiveRFC1918Interface:
                                break
                            }
                        }
                    }
                }
            }
        }
    }

    func stopContentCacheAutoPolling(force: Bool = false) {
        if !force && isAutoActivateOnLinkArmed {
            // H-23: Keep the armed Auto-Activate watcher alive across tab switches; only pause live rate readout.
            contentCacheServedRateMBps = 0
            return
        }
        cachePollingTask?.cancel()
        cachePollingTask = nil
        if force {
            isAutoActivateOnLinkArmed = false
        }
        contentCacheServedRateMBps = 0
    }

    func armAutoActivateOnRFC1918Link() async {
        guard requirePermission(.hostContentCacheControl, action: "arm Auto-Activate on USB-C / RFC 1918 link", logToCacheConsole: true) else { return }
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        let freshPreflight = await Task.detached(priority: .utility) {
            AppleSiliconService.inspectContentCacheNetworkPreflight()
        }.value
        contentCachePreflight = freshPreflight
        switch freshPreflight.adaptiveMode {
        case .autoBindActiveRFC1918, .autoDefaultHost:
            isAutoActivateOnLinkArmed = false
            await executeConfigureBenchContentCacheLocked(preflight: freshPreflight)
            isUpdatingContentCache = false
        case .needsActiveRFC1918Interface(let badIface, let badIP):
            isAutoActivateOnLinkArmed = true
            isUpdatingContentCache = false
            cacheDidFail = false
            cacheCurrentStep = "Waiting for USB-C / Thunderbolt Mac or RFC 1918 network..."
            cacheLastResult = "Auto-Activate armed — plug in a target Mac via USB-C/Thunderbolt (activates bridge0/bridge100) or switch from \(badIface) (\(badIP)) to a 192.168.x / 10.x network."
            statusMessage = cacheLastResult ?? ""
            appendCacheLine("[AUTO-ACTIVATE ARMED] Watching every 4s for an active RFC 1918 link (USB-C/Thunderbolt target Mac on bridge0/bridge100, or 192.168.x / 10.x Wi-Fi/Ethernet)...")
            // Restart polling so the 4s cadence takes effect immediately
            cachePollingTask?.cancel()
            cachePollingTask = nil
            startContentCacheAutoPolling()
        }
    }

    func disarmAutoActivateOnRFC1918Link() {
        guard isAutoActivateOnLinkArmed else { return }
        isAutoActivateOnLinkArmed = false
        cacheCurrentStep = ""
        appendCacheLine("[AUTO-ACTIVATE] Link watcher cancelled.")
    }

    func refreshContentCacheStatus() async {
        async let statusTask = service.fetchContentCacheStatus()
        async let preflightTask = Task.detached(priority: .utility) {
            AppleSiliconService.inspectContentCacheNetworkPreflight()
        }.value
        let (st, pf) = await (statusTask, preflightTask)
        updateContentCacheTelemetry(with: st)
        contentCachePreflight = pf
    }

    func configureBenchContentCache() async {
        guard requirePermission(.hostContentCacheControl, action: "configure and activate the USB-C / Bench Content Cache preset", logToCacheConsole: true) else { return }
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        defer { isUpdatingContentCache = false }
        let preflight = await Task.detached(priority: .utility) {
            AppleSiliconService.inspectContentCacheNetworkPreflight()
        }.value
        await executeConfigureBenchContentCacheLocked(preflight: preflight)
    }

    private func executeConfigureBenchContentCacheLocked(preflight: ContentCacheNetworkPreflight) async {
        cacheDidFail = false
        contentCachePreflight = preflight
        switch contentCachePreflight.adaptiveMode {
        case .autoDefaultHost:
            cacheCurrentStep = "Applying Auto Host LAN Content Cache preset & activating..."
        case .autoBindActiveRFC1918:
            let ifaceName = contentCachePreflight.activeRFC1918BindCandidate?.interfaceName ?? "RFC 1918 bridge"
            cacheCurrentStep = "Binding Content Cache to active RFC 1918 interface (\(ifaceName)) & activating..."
        case .needsActiveRFC1918Interface:
            cacheCurrentStep = "Validating active RFC 1918 interface for Host Content Cache..."
        }
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.configureBenchContentCache(preflight: contentCachePreflight)
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(800))
        await refreshContentCacheStatus()
    }

    func bindContentCacheToInterface(_ iface: HostIPv4InterfaceInfo) async {
        guard requirePermission(.hostContentCacheControl, action: "bind Content Caching to \(iface.interfaceName)", logToCacheConsole: true) else { return }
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
        guard requirePermission(.hostContentCacheControl, action: "reset Content Caching configuration", logToCacheConsole: true) else { return }
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        contentCachePreflight = await Task.detached(priority: .utility) {
            AppleSiliconService.inspectContentCacheNetworkPreflight()
        }.value
        if case .needsActiveRFC1918Interface = contentCachePreflight.adaptiveMode {
            cacheCurrentStep = "Clearing stale Content Caching network bindings (without activating)..."
        } else {
            cacheCurrentStep = "Resetting Content Caching network config & retrying activation..."
        }
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.resetContentCacheConfigAndRetry(preflight: contentCachePreflight)
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(800))
        await refreshContentCacheStatus()
        isUpdatingContentCache = false
    }

    func toggleContentCache() async {
        guard requirePermission(.hostContentCacheControl, action: "start or stop Host Content Caching", logToCacheConsole: true) else { return }
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        defer { isUpdatingContentCache = false }

        let currentlyActivated = contentCacheStatus?.activated ?? false
        if !currentlyActivated {
            let freshPreflight = await Task.detached(priority: .utility) {
                AppleSiliconService.inspectContentCacheNetworkPreflight()
            }.value
            contentCachePreflight = freshPreflight
            if freshPreflight.hasPublicAddressMismatchRisk {
                let badIPs = freshPreflight.nonRFC1918Interfaces
                    .map { "\($0.interfaceName)=\($0.ipAddress)" }
                    .joined(separator: ", ")
                appendCacheLine("[PREFLIGHT AUTO-PRESET] Host has non-RFC 1918 IP (\(badIPs)). Automatically applying Adaptive Bench Preset (\(freshPreflight.adaptiveMode.badgeTitle)) instead of plain activate to prevent Apple CDN HTTP 403 / 60s timeout.")
                await executeConfigureBenchContentCacheLocked(preflight: freshPreflight)
                return
            }
            if let warn = freshPreflight.summaryWarning {
                appendCacheLine("[PREFLIGHT WARNING] \(warn)")
            }
        }

        cacheDidFail = false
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
        await refreshContentCacheStatus()
    }

    func fixThunderboltBridgeCaching() async {
        guard requirePermission(.hostContentCacheControl, action: "configure Thunderbolt Bridge Content Caching settings", logToCacheConsole: true) else { return }
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        contentCachePreflight = await Task.detached(priority: .utility) {
            AppleSiliconService.inspectContentCacheNetworkPreflight()
        }.value
        if case .needsActiveRFC1918Interface = contentCachePreflight.adaptiveMode {
            cacheCurrentStep = "Saving AllowSharedCaching = true & LocalSubnetsOnly = false (activation deferred until active RFC 1918 link)..."
        } else {
            cacheCurrentStep = "Configuring AllowSharedCaching = true & LocalSubnetsOnly = false for Thunderbolt Bridge NAT..."
        }
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.configureThunderboltBridgeCaching(preflight: contentCachePreflight)
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(600))
        await refreshContentCacheStatus()
        isUpdatingContentCache = false
    }

    func moveContentCacheToDrive(_ drivePath: String) async {
        guard requirePermission(.hostContentCacheControl, action: "move Host Content Cache to external drive", logToCacheConsole: true) else { return }
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        cacheCurrentStep = "Validating drive & moving Apple Content Cache to \(drivePath)..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.moveContentCache(toDrive: drivePath)
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(800))
        await refreshContentCacheStatus()
        isUpdatingContentCache = false
    }

    func moveContentCacheToInternalSSD() async {
        guard requirePermission(.hostContentCacheControl, action: "move Host Content Cache back to the internal SSD", logToCacheConsole: true) else { return }
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        cacheCurrentStep = "Moving Apple Content Cache back to internal SSD..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.moveContentCacheToInternalSSD()
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(800))
        await refreshContentCacheStatus()
        isUpdatingContentCache = false
    }

    func resetContentCacheDataPath() async {
        guard requirePermission(.hostContentCacheControl, action: "reset the Content Cache DataPath to the internal SSD", logToCacheConsole: true) else { return }
        guard !isUpdatingContentCache else { return }
        isUpdatingContentCache = true
        cacheDidFail = false
        cacheCurrentStep = "Resetting Content Cache DataPath to internal SSD..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.resetContentCacheDataPath()
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[ERROR] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        try? await Task.sleep(for: .milliseconds(800))
        await refreshContentCacheStatus()
        isUpdatingContentCache = false
    }

    func flushSharedContentCache() async {
        guard requirePermission(.hostContentCacheControl, action: "flush the shared Host Content Cache", logToCacheConsole: true) else { return }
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
        await refreshContentCacheStatus()
        isUpdatingContentCache = false
    }

    func checkContentCacheReachability() async {
        guard requirePermission(.hostContentCacheControl, action: "test Host Content Cache reachability", logToCacheConsole: true) else { return }
        guard !isTestingCacheReachability else { return }
        isTestingCacheReachability = true
        defer { isTestingCacheReachability = false }
        cacheCurrentStep = "Checking Apple Content Cache reachability (AssetCacheLocatorUtil)..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.checkContentCacheReachability()
        appendCacheLine(res.reachable ? "[DONE] \(res.detail)" : "[WARN] \(res.detail)")
        cacheDidFail = !res.reachable
        cacheLastResult = res.detail
        statusMessage = res.detail
        let latestStatus = await service.fetchContentCacheStatus()
        updateContentCacheTelemetry(with: latestStatus, overrideLocator: (res.reachable, res.detail))
    }

    func warmContentCache() async {
        guard requirePermission(.hostContentCacheControl, action: "warm the Host Content Cache", logToCacheConsole: true) else { return }
        guard !isWarmingContentCache && !isUpdatingContentCache else { return }
        isWarmingContentCache = true
        defer { isWarmingContentCache = false }
        cacheDidFail = false
        cacheCurrentStep = "Verifying live Content Cache with Apple Locator & softwareupdate --list..."
        appendCacheLine("=== \(cacheCurrentStep) ===")
        let res = await service.warmContentCache()
        appendCacheLine(res.success ? "[DONE] \(res.message)" : "[WARN] \(res.message)")
        cacheDidFail = !res.success
        cacheLastResult = res.message
        statusMessage = res.message
        await refreshContentCacheStatus()
    }

    func clearCacheConsole() {
        cacheConsoleLines.removeAll()
        cacheLastResult = nil
        cacheDidFail = false
    }

    // MARK: - Apple Silicon Clean User Data & OOBE ("Hello" Screen) Engine

    nonisolated static func parseOOBEInspectionSnapshot(
        hostAddress: String,
        lines: [String],
        capturedAt: Date = Date()
    ) -> OOBEInspectionSnapshot? {
        var hostname = ""
        var archChip = ""
        var modelID = ""
        var serial = ""
        var macOSVersion = ""
        var fileVault = ""
        var findMy = ""
        var mdm = ""
        var battery = ""
        var panicLogCount: Int? = nil
        var users: [String] = []
        var sawAnyMetadata = false

        func valueAfterColon(in line: String) -> String {
            guard let idx = line.firstIndex(of: ":") else { return "" }
            return String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()

            if lower.contains("hostname") && line.contains(":") {
                hostname = valueAfterColon(in: line)
                sawAnyMetadata = true
            } else if lower.contains("arch/chip") && line.contains(":") {
                archChip = valueAfterColon(in: line)
                sawAnyMetadata = true
            } else if (lower.hasPrefix("[info] model") || lower.hasPrefix("model")) && line.contains(":") {
                modelID = valueAfterColon(in: line)
                sawAnyMetadata = true
            } else if lower.contains("serial") && line.contains(":") {
                serial = valueAfterColon(in: line)
                sawAnyMetadata = true
            } else if (lower.hasPrefix("[info] macos") || lower.hasPrefix("macos")) && line.contains(":") {
                macOSVersion = valueAfterColon(in: line)
                sawAnyMetadata = true
            } else if lower.contains("filevault") && line.contains(":") {
                fileVault = valueAfterColon(in: line)
                sawAnyMetadata = true
            } else if lower.contains("find my") && line.contains(":") {
                let rawVal = valueAfterColon(in: line)
                let rawLower = rawVal.lowercased()
                if rawLower.contains("inactive") || rawLower.contains("off") || rawLower.contains("disabled") {
                    findMy = "Inactive"
                } else if rawLower.contains("active") || rawLower.contains("enabled") || rawLower.contains("on") {
                    findMy = "Enabled (ACTIVE)"
                } else {
                    findMy = rawVal
                }
                sawAnyMetadata = true
            } else if lower.contains("mdm") && line.contains(":") {
                mdm = valueAfterColon(in: line)
                sawAnyMetadata = true
            } else if lower.contains("battery") && line.contains(":") {
                battery = valueAfterColon(in: line)
                sawAnyMetadata = true
            } else if (lower.hasPrefix("panic_logs:") || lower.contains("panic logs:")) && line.contains(":") {
                let rawVal = valueAfterColon(in: line)
                let digits = rawVal.split(whereSeparator: { !$0.isNumber }).first.map(String.init) ?? ""
                if let parsed = Int(digits) {
                    panicLogCount = parsed
                    sawAnyMetadata = true
                }
            } else if line.hasPrefix("- ") && line.contains("(UID") {
                users.append(String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines))
                sawAnyMetadata = true
            }
        }

        guard sawAnyMetadata else { return nil }

        let combinedModel: String = {
            let parts = [modelID, archChip].filter { !$0.isEmpty }
            if !parts.isEmpty { return parts.joined(separator: " • ") }
            return hostname.isEmpty ? hostAddress : hostname
        }()

        let usersSummary: String = users.isEmpty
            ? "None detected"
            : "\(users.count) user(s): \(users.joined(separator: ", "))"

        return OOBEInspectionSnapshot(
            hostAddress: hostAddress,
            modelName: combinedModel,
            serialNumber: serial.isEmpty ? "Not reported via SSH" : serial,
            macOSVersion: macOSVersion.isEmpty ? "Unknown" : macOSVersion,
            fileVaultStatus: fileVault.isEmpty ? "Unknown" : fileVault,
            findMyStatus: findMy.isEmpty ? "Unknown" : findMy,
            mdmStatus: mdm.isEmpty ? "Not checked" : mdm,
            usersSummary: usersSummary,
            batterySummary: battery.isEmpty ? "N/A" : battery,
            panicLogCount: panicLogCount,
            capturedAt: capturedAt
        )
    }

    func cancelOOBEOperation() {
        // C-12: Immediately terminate live ssh/expect subprocesses BEFORE clearing controller flags.
        oobeService.cancelActiveOperations()
        activeOOBETask?.cancel()
        activeOOBETask = nil
        guard isRunningOOBE || isErasingOOBEPanics else { return }
        isRunningOOBE = false
        isErasingOOBEPanics = false
        oobeDidFail = true
        oobeCompletedAt = Date()
        oobeCurrentStep = "Cancelled by operator"
        oobeLastResult = "OOBE operation cancelled."
        statusMessage = oobeLastResult
        appendOOBELine("[WARN] OOBE operation cancelled by operator.")
    }

    func runLocalOOBEPreflight() async {
        guard requirePermission(.clearDataSysprep, action: "run local Apple Silicon OOBE pre-flight") else { return }
        guard !isRunningOOBE && !isErasingOOBEPanics else { return }
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Apple Silicon OOBE pre-flight inspection")
        oobeDidFail = false
        oobeProgress = 0.25
        oobeCurrentStep = "Inspecting Apple Silicon hardware, Volume Owners & Find My status..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil
        oobeConsoleLines.removeAll()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.sleepManager.endActivity() }
            let report = await self.oobeService.runLocalPreflight { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.appendOOBELine(line)
                }
            }
            guard !Task.isCancelled else { return }
            self.oobePreflight = report
            self.oobeProgress = 1.0
            self.oobeCompletedAt = Date()
            self.oobeCurrentStep = "Pre-flight inspection complete"
            self.oobeLastResult = report.canLaunchEraseAssistant
                ? "Apple Silicon OOBE Ready (\(report.localUsers.count) user(s), \(report.volumeOwnerCount) Volume Owner(s))."
                : (report.warnings.first ?? "Pre-flight complete.")
            self.statusMessage = self.oobeLastResult
            self.isRunningOOBE = false
            self.activeOOBETask = nil
        }
        activeOOBETask = task
        await task.value
    }

    func launchLocalEraseAssistant(drivePath: String) async {
        guard requirePermission(.clearDataSysprep, action: "launch Erase All Content & Settings") else { return }
        guard !isRunningOOBE && !isErasingOOBEPanics else { return }
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Apple Silicon Erase All Content & Settings")
        oobeDidFail = false
        oobeProgress = 0.5
        oobeCurrentStep = "Launching Apple Erase All Content & Settings..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.sleepManager.endActivity() }
            let res = await self.oobeService.launchLocalEraseAssistant { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.appendOOBELine(line)
                }
            }
            guard !Task.isCancelled else { return }
            self.oobeDidFail = !res.success
            self.oobeProgress = res.success ? 1.0 : self.oobeProgress
            self.oobeCompletedAt = Date()
            self.oobeCurrentStep = res.success ? "Erase Assistant launched" : "Failed to launch Erase Assistant"
            self.oobeLastResult = res.message
            self.statusMessage = res.message
            self.isRunningOOBE = false
            self.activeOOBETask = nil

            _ = await self.auditService.saveJobLog(
                title: "MSeries_OOBE_EraseAssistant",
                lines: self.oobeConsoleLines.map(\.text),
                toDrive: drivePath
            )
        }
        activeOOBETask = task
        await task.value
    }

    func deleteExtraLocalUser(_ user: AppleSiliconLocalUserInfo, drivePath: String) async {
        guard requirePermission(.clearDataSysprep, action: "delete secondary local accounts") else { return }
        guard !isRunningOOBE && !isErasingOOBEPanics else { return }
        let allUsers = oobePreflight?.localUsers ?? []
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Apple Silicon secondary account cleanup")
        oobeDidFail = false
        oobeProgress = 0.35
        oobeCurrentStep = "Removing secondary account '\(user.username)' (preserving Volume Owner)..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.sleepManager.endActivity() }
            let res = await self.oobeService.deleteExtraLocalUser(user: user, allUsers: allUsers) { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.appendOOBELine(line)
                }
            }
            guard !Task.isCancelled else { return }
            self.oobeDidFail = !res.success
            self.oobeProgress = res.success ? 1.0 : self.oobeProgress
            self.oobeCompletedAt = Date()
            self.oobeCurrentStep = res.success ? "Secondary account removed" : "Account cleanup blocked/failed"
            self.oobeLastResult = res.message
            self.statusMessage = res.message
            self.isRunningOOBE = false
            self.activeOOBETask = nil

            _ = await self.auditService.saveJobLog(
                title: "MSeries_CleanUser_\(user.username)",
                lines: self.oobeConsoleLines.map(\.text),
                toDrive: drivePath
            )

            if res.success {
                await self.runLocalOOBEPreflight()
            }
        }
        activeOOBETask = task
        await task.value
    }

    func deployMOOBEHelpers(toDrive drivePath: String) async {
        guard requirePermission(.deploySyncAndMasterDrive, action: "deploy M-Series OOBE drive helpers") else { return }
        guard !isRunningOOBE && !isErasingOOBEPanics else { return }
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Deploying Apple Silicon OOBE helpers")
        oobeDidFail = false
        oobeProgress = 0.4
        oobeCurrentStep = "Deploying m-oobe & M-Series OOBE Reset.command to \(drivePath)..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.sleepManager.endActivity() }
            let res = await self.oobeService.deployMOOBEHelpers(toDrive: drivePath) { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.appendOOBELine(line)
                }
            }
            guard !Task.isCancelled else { return }
            self.oobeDidFail = !res.success
            self.oobeProgress = res.success ? 1.0 : self.oobeProgress
            self.oobeCompletedAt = Date()
            self.oobeCurrentStep = res.success ? "M-Series OOBE drive helpers deployed" : "Deploy failed"
            self.oobeLastResult = res.message
            self.statusMessage = res.message
            self.isRunningOOBE = false
            self.activeOOBETask = nil
        }
        activeOOBETask = task
        await task.value
    }

    func runRemoteSSHInspect(host: String, adminUser: String) async {
        if !hasPermission(.clearDataSysprep) && !hasPermission(.erasePanicLogs) {
            guard requirePermission(.clearDataSysprep, action: "inspect a remote Apple Silicon Mac via SSH") else { return }
        }
        guard !isRunningOOBE && !isErasingOOBEPanics else { return }
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Apple Silicon remote SSH inspection")
        oobeDidFail = false
        oobeProgress = 0.4
        oobeCurrentStep = "Connecting via SSH to \(host)..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil
        latestOOBEInspection = nil

        let capturedBox = OSAllocatedUnfairLock(initialState: [String]())
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.sleepManager.endActivity() }
            let res = await self.oobeService.runRemoteSSHInspect(host: host, adminUser: adminUser) { [weak self] line in
                capturedBox.withLock { $0.append(line) }
                Task { @MainActor [weak self] in
                    self?.appendOOBELine(line)
                }
            }
            guard !Task.isCancelled else { return }
            if res.success {
                let lines = capturedBox.withLock { $0 }
                self.latestOOBEInspection = Self.parseOOBEInspectionSnapshot(hostAddress: host, lines: lines)
            }
            self.oobeDidFail = !res.success
            self.oobeProgress = res.success ? 1.0 : self.oobeProgress
            self.oobeCompletedAt = Date()
            self.oobeCurrentStep = res.success ? "Remote inspection complete" : "Remote SSH failed"
            self.oobeLastResult = res.message
            self.statusMessage = res.message
            self.isRunningOOBE = false
            self.activeOOBETask = nil
        }
        activeOOBETask = task
        await task.value
    }

    func runRemoteSSHLaunchEraseAssistant(host: String, adminUser: String, drivePath: String) async {
        guard requirePermission(.clearDataSysprep, action: "launch remote Erase Assistant") else { return }
        guard !isRunningOOBE && !isErasingOOBEPanics else { return }
        isRunningOOBE = true
        sleepManager.beginActivity(reason: "Apple Silicon remote Erase Assistant")
        oobeDidFail = false
        oobeProgress = 0.5
        oobeCurrentStep = "Launching Erase Assistant on remote M-Series Mac (\(host))..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.sleepManager.endActivity() }
            let res = await self.oobeService.runRemoteSSHLaunchEraseAssistant(host: host, adminUser: adminUser) { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.appendOOBELine(line)
                }
            }
            guard !Task.isCancelled else { return }
            self.oobeDidFail = !res.success
            self.oobeProgress = res.success ? 1.0 : self.oobeProgress
            self.oobeCompletedAt = Date()
            self.oobeCurrentStep = res.success ? "Erase Assistant opened on remote screen" : "Remote launch failed"
            self.oobeLastResult = res.message
            self.statusMessage = res.message
            self.isRunningOOBE = false
            self.activeOOBETask = nil

            _ = await self.auditService.saveJobLog(
                title: "MSeries_RemoteOOBE_\(host)",
                lines: self.oobeConsoleLines.map(\.text),
                toDrive: drivePath
            )
        }
        activeOOBETask = task
        await task.value
    }

    func eraseOOBEPanicLogs(
        host: String,
        port: Int = 22,
        adminUser: String,
        password: String = "",
        clearUnifiedLogs: Bool = false,
        dryRun: Bool = false,
        drivePath: String
    ) async {
        guard requirePermission(.erasePanicLogs, action: "erase kernel panic logs on remote Apple Silicon Macs") else { return }
        guard !isRunningOOBE && !isErasingOOBEPanics else { return }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            let msg = "Enter the target Mac's Thunderbolt Bridge IP or .local hostname first."
            oobeDidFail = true
            oobeLastResult = msg
            statusMessage = msg
            return
        }

        isRunningOOBE = true
        isErasingOOBEPanics = true
        sleepManager.beginActivity(reason: "Apple Silicon remote panic log eraser")
        oobeDidFail = false
        oobeProgress = 0.35
        oobeCurrentStep = dryRun
            ? "[Dry-Run] Previewing panic log erase on \(trimmedHost)..."
            : "Erasing kernel panic logs on remote Mac (\(trimmedHost))..."
        oobeStartedAt = Date()
        oobeCompletedAt = nil
        oobeLastResult = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.sleepManager.endActivity() }
            let res = await self.oobeService.erasePanicLogsOverSSH(
                host: trimmedHost,
                port: port,
                username: adminUser,
                password: password,
                clearUnifiedLogs: clearUnifiedLogs,
                dryRun: dryRun
            ) { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.appendOOBELine(line)
                }
            }
            guard !Task.isCancelled else { return }
            let succeeded = (res.exitCode == 0)
            self.oobeDidFail = !succeeded
            self.oobeProgress = succeeded ? 1.0 : self.oobeProgress
            self.oobeCompletedAt = Date()
            self.oobeCurrentStep = succeeded
                ? (dryRun ? "Dry-run panic scan complete" : "Panic logs erased (\(res.erasedCount) removed, \(res.remainingCount) remaining)")
                : "Panic log erase failed (exit \(res.exitCode))"
            self.oobeLastResult = res.summary
            self.statusMessage = res.summary

            let matchingSnapshot: OOBEInspectionSnapshot? = {
                guard let snap = self.latestOOBEInspection,
                      snap.hostAddress.caseInsensitiveCompare(trimmedHost) == .orderedSame else {
                    return nil
                }
                return snap
            }()

            if succeeded, !dryRun, let snap = matchingSnapshot {
                self.latestOOBEInspection = OOBEInspectionSnapshot(
                    hostAddress: snap.hostAddress,
                    modelName: snap.modelName,
                    serialNumber: snap.serialNumber,
                    macOSVersion: snap.macOSVersion,
                    fileVaultStatus: snap.fileVaultStatus,
                    findMyStatus: snap.findMyStatus,
                    mdmStatus: snap.mdmStatus,
                    usersSummary: snap.usersSummary,
                    batterySummary: snap.batterySummary,
                    panicLogCount: res.remainingCount,
                    capturedAt: Date()
                )
            }

            self.isRunningOOBE = false
            self.isErasingOOBEPanics = false
            self.activeOOBETask = nil

            _ = await self.auditService.saveJobLog(
                title: "MSeries_OOBE_PanicErase_\(trimmedHost)",
                lines: self.oobeConsoleLines.map(\.text),
                toDrive: drivePath
            )

            if succeeded, !dryRun {
                let df = ISO8601DateFormatter()
                df.formatOptions = [.withInternetDateTime]
                let ts = df.string(from: Date())
                // M-20: Never contaminate CSV with another host's inspection or literal "Not reported via SSH".
                let validSerial: String? = {
                    guard let raw = matchingSnapshot?.serialNumber.trimmingCharacters(in: .whitespacesAndNewlines),
                          !raw.isEmpty,
                          raw.caseInsensitiveCompare("Not reported via SSH") != .orderedSame else {
                        return nil
                    }
                    return raw
                }()
                let serial = validSerial ?? ""
                let modelName = matchingSnapshot?.modelName ?? "Apple Silicon (OOBE SSH)"
                let osLabel = matchingSnapshot?.macOSVersion ?? "macOS"
                let notes = "Host=\(trimmedHost); Erased=\(res.erasedCount); Remaining=\(res.remainingCount); UnifiedLogs=\(clearUnifiedLogs ? "Yes" : "No")"
                let csvFields = [
                    ts,
                    "OOBE Panic Erase",
                    serial,
                    "AppleSilicon",
                    modelName,
                    "Apple Silicon",
                    "Unified",
                    "Internal Apple SSD",
                    "N/A",
                    "N/A",
                    "N/A",
                    osLabel,
                    "1",
                    "SUCCESS",
                    notes
                ]
                let csvRow = csvFields.map(Self.escapeCSV).joined(separator: ",")
                let op = self.operatorUsernameProvider?()
                let saved = await self.auditService.appendRawAuditCSVRow(
                    csvRow,
                    toDrive: drivePath,
                    operatorUsername: (op?.isEmpty == false) ? op : nil
                )
                if saved {
                    self.onAuditEntryRecorded?(csvRow, (op?.isEmpty == false) ? op : nil)
                }
            }
        }
        activeOOBETask = task
        await task.value
    }

    func clearOOBEConsole() {
        oobeConsoleLines.removeAll()
        oobeLastResult = nil
        oobeDidFail = false
        oobeProgress = 0
        latestOOBEInspection = nil
    }

    func moveConfiguratorMacIPSWsToDrive(drivePath: String) async {
        guard requirePermission(.backupAndImageLibrary, action: "move cached Apple Configurator IPSWs to the library") else { return }
        guard !isManagingConfiguratorCache else { return }
        isManagingConfiguratorCache = true
        statusMessage = "Moving cached UniversalMac IPSW(s) to \(drivePath)/ipsw..."
        let res = await service.moveConfiguratorMacIPSWsToDrive(drivePath: drivePath)
        isManagingConfiguratorCache = false
        statusMessage = res.message
        await refreshAll(drivePath: drivePath)
    }

    func clearConfiguratorFirmwareCache(drivePath: String) async {
        guard requirePermission(.backupAndImageLibrary, action: "clear Apple Configurator Firmware cache") else { return }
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

    func openNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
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
        guard requirePermission(.backupAndImageLibrary, action: "download official Apple Silicon macOS IPSWs") else { return }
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
        guard requirePermission(.backupAndImageLibrary, action: "download official Apple Silicon macOS IPSWs") else { return }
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
        guard requirePermission(.backupAndImageLibrary, action: "import IPSW files into the library") else { return }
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
        guard requirePermission(.backupAndImageLibrary, action: "delete cached IPSW images") else { return }
        // C-15: Never allow deleting an IPSW while any DFU restore/revive, (!) rescue, or IPSW download is active.
        if !runningJobs.isEmpty || isDownloadingIPSW || isRunningExclamationRescue {
            statusMessage = "Cannot delete \(ipsw.fileName) while a DFU job, Smart (!) Rescue, or IPSW download is running."
            return
        }
        do {
            try await service.deleteLocalIPSW(ipsw, drivePath: drivePath)
            statusMessage = "Deleted \(ipsw.fileName)."
            await refreshLocalIPSWs(drivePath: drivePath)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func quitAppleConfiguratorGUIAndRefresh() async {
        guard requirePermission(.runRestore, action: "quit Apple Configurator GUI") else { return }
        _ = AppleSiliconService.quitAppleConfiguratorGUI()
        try? await Task.sleep(for: .milliseconds(500))
        _ = await refreshHostConflictStatusAsync()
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

    // MARK: - Host Conflict Guard & Passive Forensic Capture (Capability A)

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

    func startPassiveForensicCapture(drivePath: String) {
        guard requirePermission(.runRestore, action: "start passive DFU forensic capture") else { return }
        guard !isPassiveForensicCaptureActive else { return }
        stopPassiveForensicCapture()
        passiveForensicLines.removeAll()

        let logger = DFUForensicSessionLogger(
            ecid: "PASSIVE_HOST",
            drivePath: drivePath,
            sessionLabel: "passive-finder-capture",
            onBatchEmit: { [weak self] batch in
                Task { @MainActor [weak self] in
                    self?.appendPassiveForensicBatch(batch)
                }
            }
        )
        let monitor = DeviceServiceLiveMonitor(
            targetECID: nil,
            startedAt: Date(),
            onLogLine: { _ in },
            onInterfaceSample: { iface, txBytes, _ in
                logger.append("anri_sample iface=\(iface) tx_bytes=\(txBytes)", tag: .anri)
            },
            onRawUnifiedLine: { rawLine in
                logger.append(rawLine, tag: .unified)
            }
        )
        passiveForensicLogger = logger
        passiveUnifiedMonitor = monitor
        passiveForensicLogPath = logger.logFilePath
        isPassiveForensicCaptureActive = true
        monitor.start()
        statusMessage = "Passive Forensic Capture active — recording Finder/Configurator/USB logs to \(logger.logFilePath)."
    }

    func stopPassiveForensicCapture() {
        passiveUnifiedMonitor?.stop()
        passiveUnifiedMonitor = nil
        passiveForensicLogger?.flush()
        passiveForensicLogger?.close()
        passiveForensicLogger = nil
        isPassiveForensicCaptureActive = false
    }

    // MARK: - Smart (!) Exclamation-Mark Recovery Engine (Capability B)

    func analyzeExclamationRecoveryDevice(_ device: AppleSiliconDevice, drivePath: String) async {
        exclamationRescueDevice = device
        let matchedLocal = DFUFirmwareEngineService.selectBestLocalIPSW(from: localIPSWs, forDevice: device)
        exclamationRescueMatchedIPSW = matchedLocal

        let preferredModelID: String? = {
            if !device.deviceType.isEmpty { return device.deviceType }
            return device.matchedModel?.modelIdentifier
        }()

        let catalog = await firmwareEngine.fetchOfficialCatalogWithFallback(
            for: .appleSiliconMacOS,
            preferredModelID: preferredModelID
        )
        if !catalog.entries.isEmpty {
            officialFeedEntries = catalog.entries
        }
        let remotePool = catalog.entries.isEmpty ? officialFeedEntries : catalog.entries
        let matchedRemote = DFUFirmwareEngineService.selectBestRemoteIPSW(from: remotePool, forDevice: device)
        exclamationRescueRecommendedRemoteIPSW = matchedRemote

        let checkVersion = matchedLocal?.productVersion ?? matchedRemote?.productVersion
        let hostCheck = DFUFirmwareEngineService.isHostOSCompatible(withIPSWProductVersion: checkVersion)
        exclamationRescueHostOSWarning = hostCheck.compatible ? nil : hostCheck.message

        if let matchedLocal {
            exclamationRescueMessage = "Matched local IPSW ready: \(matchedLocal.displayLabel) for \(device.displayName)."
        } else if let matchedRemote {
            exclamationRescueMessage = "No compatible local IPSW for \(device.displayName) — ready to auto-download \(matchedRemote.displayLabel)."
        } else {
            exclamationRescueMessage = "Ready to rescue \(device.displayName) using Apple's latest signed macOS IPSW."
        }
    }

    func startExclamationMarkRescue(
        device: AppleSiliconDevice,
        strategy: ExclamationRescueStrategy,
        drivePath: String,
        dryRun: Bool,
        onAuditUpdated: @escaping @MainActor () async -> Void
    ) async {
        guard requirePermission(.runRestore, action: "run Smart (!) Exclamation-Mark Recovery") else { return }
        guard !isRunningExclamationRescue else { return }
        exclamationRescueTask?.cancel()

        isRunningExclamationRescue = true
        exclamationRescueDevice = device
        exclamationRescueStrategy = strategy
        exclamationRescueStage = .probingHardware
        exclamationRescueMessage = "Probing USB hardware identity (CPID/BDID/ECID) for \(device.displayName)..."

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isRunningExclamationRescue = false
                self.exclamationRescueTask = nil
            }

            // Stage 1: Probe hardware & analyze IPSW match
            await self.refreshDevicesAndReadiness()
            if Task.isCancelled { return }
            var activeDevice = self.devices.first(where: { ECIDNormalizer.matches($0.ecid, device.ecid) }) ?? device
            self.exclamationRescueDevice = activeDevice
            await self.analyzeExclamationRecoveryDevice(activeDevice, drivePath: drivePath)
            if Task.isCancelled { return }

            // Stage 2: Force True DFU if target is stuck in (!) iBoot Recovery
            if activeDevice.bootState != .dfu {
                self.exclamationRescueStage = .forcingTrueDFU
                let canVDM = (self.readiness?.isNativeVDMReady == true) && !self.usbCPorts.isEmpty
                if canVDM && !dryRun {
                    self.exclamationRescueMessage = "Target Mac is in (!) iBoot Recovery — sending Apple USB-PD VDM Force-DFU on Port RID \(self.selectedVDMPortRID)..."
                    let vdmRes = await self.service.runVDMAction(.enterDFU, rid: self.selectedVDMPortRID)
                    self.vdmStatusIsError = !vdmRes.success
                    self.vdmStatusBanner = vdmRes.output
                } else {
                    self.exclamationRescueMessage = dryRun
                        ? "[Dry-Run] Simulating True DFU transition from (!) Recovery..."
                        : "Target Mac is in (!) Recovery — waiting up to 24s for True DFU enumeration (use 10s keyboard combo if needed)..."
                }

                if !dryRun {
                    for tick in 1...16 {
                        if Task.isCancelled { return }
                        try? await Task.sleep(for: .milliseconds(1500))
                        if Task.isCancelled { return }
                        await self.refreshDevicesAndReadiness()
                        if let updated = self.devices.first(where: { ECIDNormalizer.matches($0.ecid, activeDevice.ecid) }) {
                            activeDevice = updated
                            self.exclamationRescueDevice = updated
                            if updated.bootState == .dfu {
                                break
                            }
                        } else if let anyDFU = self.devices.first(where: { $0.bootState == .dfu && !self.runningDeviceECIDs.contains(ECIDNormalizer.canonicalKey($0.ecid)) }) {
                            activeDevice = anyDFU
                            self.exclamationRescueDevice = anyDFU
                            break
                        }
                        self.exclamationRescueMessage = "Waiting for True DFU enumeration (\(tick * 15 / 10)s / 24s)..."
                    }
                }
            }
            if Task.isCancelled { return }

            // Stage 3: Resolve or auto-download hardware-matched IPSW
            self.exclamationRescueStage = .resolvingMatchedIPSW
            var chosenIPSW = DFUFirmwareEngineService.selectBestLocalIPSW(from: self.localIPSWs, forDevice: activeDevice)
            if chosenIPSW == nil && !dryRun {
                if self.exclamationRescueRecommendedRemoteIPSW == nil {
                    await self.analyzeExclamationRecoveryDevice(activeDevice, drivePath: drivePath)
                    if Task.isCancelled { return }
                }
                if let remote = self.exclamationRescueRecommendedRemoteIPSW {
                    self.exclamationRescueMessage = "Auto-downloading matched IPSW \(remote.displayLabel)..."
                    await self.downloadOfficialIPSW(entry: remote, toDrive: drivePath)
                    if Task.isCancelled { return }
                    chosenIPSW = DFUFirmwareEngineService.selectBestLocalIPSW(from: self.localIPSWs, forDevice: activeDevice)
                }
            }
            self.exclamationRescueMatchedIPSW = chosenIPSW
            let hostCheck = DFUFirmwareEngineService.isHostOSCompatible(
                withIPSWProductVersion: chosenIPSW?.productVersion ?? self.exclamationRescueRecommendedRemoteIPSW?.productVersion
            )
            self.exclamationRescueHostOSWarning = hostCheck.compatible ? nil : hostCheck.message

            if !dryRun, chosenIPSW == nil, !self.localIPSWs.isEmpty, self.exclamationRescueRecommendedRemoteIPSW != nil, self.ipswDownloadDidFail {
                self.exclamationRescueStage = .failed
                self.exclamationRescueMessage = self.ipswDownloadResult ?? "Failed to download a compatible macOS IPSW for \(activeDevice.displayName)."
                return
            }

            // Helper to run one DFU operation and retrieve its completed job record
            let runSingleOp: @MainActor (AppleSiliconOperationKind) async -> AppleSiliconJobState? = { op in
                let priorIDs = Set(self.jobs.map(\.id))
                await self.runDFUBatch(
                    devices: [activeDevice],
                    operation: op,
                    ipsw: chosenIPSW,
                    drivePath: drivePath,
                    dryRun: dryRun,
                    onAuditUpdated: onAuditUpdated
                )
                return self.jobs.first(where: {
                    !priorIDs.contains($0.id) && ECIDNormalizer.matches($0.ecid, activeDevice.ecid)
                })
            }

            // Stage 4: Execute chosen strategy (Clean Restore, or Revive -> Auto-Escalate to Clean Restore)
            var finalJob: AppleSiliconJobState?
            switch strategy {
            case .reviveFirstThenEscalate:
                self.exclamationRescueStage = .runningRevive
                self.exclamationRescueMessage = "Step 1/2: Running DFU Revive on \(activeDevice.displayName)..."
                let reviveJob = await runSingleOp(.dfuRevive)
                if Task.isCancelled { return }
                finalJob = reviveJob
                let reviveSucceeded = (reviveJob?.didFail == false) || (reviveJob?.diagnosis?.isLikelyPostFlashSuccess == true)
                if !reviveSucceeded {
                    self.exclamationRescueStage = .runningCleanRestore
                    self.exclamationRescueMessage = "DFU Revive did not clear (!) — auto-escalating to Clean DFU Restore..."
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { return }
                    await self.refreshDevicesAndReadiness()
                    if let refreshed = self.devices.first(where: { ECIDNormalizer.matches($0.ecid, activeDevice.ecid) }) {
                        activeDevice = refreshed
                        self.exclamationRescueDevice = refreshed
                    }
                    finalJob = await runSingleOp(.dfuRestore)
                    if Task.isCancelled { return }
                }
            case .cleanRestore:
                self.exclamationRescueStage = .runningCleanRestore
                self.exclamationRescueMessage = "Running Clean DFU Restore on \(activeDevice.displayName)..."
                finalJob = await runSingleOp(.dfuRestore)
                if Task.isCancelled { return }
            }

            guard let job = finalJob else {
                self.exclamationRescueStage = .failed
                self.exclamationRescueMessage = self.statusMessage ?? "DFU rescue job did not start — check host conflicts and USB-C cable."
                return
            }

            if job.didFail && job.diagnosis?.isLikelyPostFlashSuccess != true {
                if let cat = job.diagnosis?.category, cat == .nandStorage || cat == .sepSecureEnclave {
                    self.exclamationRescueStage = .hardwareFaultSuspected
                } else {
                    self.exclamationRescueStage = .failed
                }
                self.exclamationRescueMessage = job.diagnosis.map { "\($0.code): \($0.title) — \($0.cause)" }
                    ?? job.lastResultMessage
                    ?? "Smart (!) Rescue failed."
                return
            }

            // Stage 5: Post-Flash Verification (12s settle + USB rescan)
            if dryRun {
                self.exclamationRescueStage = .recovered
                self.exclamationRescueMessage = "[Dry-Run] Smart (!) Rescue completed all stages for \(activeDevice.displayName)."
                return
            }

            self.exclamationRescueStage = .verifyingPostFlash
            self.exclamationRescueMessage = "Flash complete — verifying \(activeDevice.displayName) exits (!) Recovery (12s)..."
            for _ in 1...12 {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(1))
            }
            if Task.isCancelled { return }
            await self.refreshDevicesAndReadiness()

            if let postDev = self.devices.first(where: { ECIDNormalizer.matches($0.ecid, activeDevice.ecid) }),
               postDev.bootState == .recovery {
                self.exclamationRescueStage = .hardwareFaultSuspected
                self.exclamationRescueMessage = "\(activeDevice.displayName) returned to (!) iBoot Recovery after DFU Restore — inspect the forensic log for NAND / SEP / logic-board fault."
            } else {
                self.exclamationRescueStage = .recovered
                self.exclamationRescueMessage = "RECOVERED — \(activeDevice.displayName) exited (!) Recovery and is booting into macOS Setup Assistant."
            }
        }

        exclamationRescueTask = task
        await task.value
    }

    func cancelExclamationMarkRescue() {
        exclamationRescueTask?.cancel()
        exclamationRescueTask = nil
        cancelIPSWDownload()
        if let dev = exclamationRescueDevice {
            for job in runningJobs where ECIDNormalizer.matches(job.ecid, dev.ecid) {
                _ = service.processRegistry.cancel(id: job.id)
            }
        }
        isRunningExclamationRescue = false
        exclamationRescueStage = .idle
        exclamationRescueMessage = "Smart (!) Rescue cancelled."
    }

    // MARK: - Parallel ECID-Targeted DFU Restore / Revive

    func runDFUBatch(
        devices targetDevices: [AppleSiliconDevice],
        operation: AppleSiliconOperationKind,
        ipsw: IPSWImageInfo?,
        drivePath: String,
        dryRun: Bool,
        serialOverride: String? = nil,
        portLabel: String? = nil,
        perECIDSerialOverrides: [String: String] = [:],
        perECIDPortLabels: [String: String] = [:],
        onAuditUpdated: @escaping @MainActor () async -> Void
    ) async {
        guard requirePermission(.runRestore, action: "run Apple Silicon DFU \(operation.displayTitle)") else { return }
        let eligible = targetDevices.filter { !runningDeviceECIDs.contains(ECIDNormalizer.canonicalKey($0.ecid)) }
        guard !eligible.isEmpty else {
            statusMessage = "Select at least one connected Apple Silicon Mac in DFU/Recovery mode first."
            return
        }

        // Hard IPSW compatibility preflight (prevents burning 10 minutes on an incompatible IPSW)
        if let ipsw {
            for device in eligible {
                let modelID = device.deviceType.isEmpty ? device.matchedModel?.modelIdentifier : device.deviceType
                let cpid = device.usbCPID.isEmpty ? nil : device.usbCPID
                let bdid = device.usbBDID.isEmpty ? nil : device.usbBDID
                if ipsw.supports(deviceType: modelID, cpid: cpid, bdid: bdid) == false {
                    let modelTag = modelID.map { " (\($0))" } ?? ""
                    let chipTag = cpid.map { " [CPID:\($0)]" } ?? ""
                    statusMessage = "Blocked (Incompatible IPSW): \(ipsw.fileName) does not support \(device.displayName)\(modelTag)\(chipTag). Select or download a matching macOS IPSW."
                    return
                }
            }
        }

        let hostOSWarning: String? = ipsw.flatMap {
            let check = DFUFirmwareEngineService.isHostOSCompatible(withIPSWProductVersion: $0.productVersion)
            return check.compatible ? nil : check.message
        }

        // Host Conflict Guard (Capability A)
        if !dryRun {
            let conflict = await refreshHostConflictStatusAsync()
            if let activeFinderLog = conflict.finderActiveRestoreLogPath {
                statusMessage = "Blocked: Finder is actively restoring a Mac (\(URL(fileURLWithPath: activeFinderLog).lastPathComponent)). Wait for Finder to finish before launching cfgutil."
                return
            }
            if !blockAppleConfiguratorGUI && conflict.configuratorGUIRunning {
                statusMessage = "Quit Apple Configurator GUI first (or enable 'Block Apple Configurator GUI') so it does not conflict with cfgutil over USB DFU."
                return
            }
            let shouldBlockCfg = blockAppleConfiguratorGUI
            let shouldGuardFinder = guardFinderDFUTakeover
            await Task.detached(priority: .userInitiated) {
                DFUHostConflictGuard.shared.activateGuards(
                    blockConfiguratorGUI: shouldBlockCfg,
                    guardFinderTakeover: shouldGuardFinder,
                    log: nil
                )
            }.value
            _ = await refreshHostConflictStatusAsync()
        }

        // Capture launching operator at job start so mid-job shift changes never misattribute audit rows.
        let launchingOperator = operatorUsernameProvider?() ?? ""
        let trimmedGlobalSerial = serialOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGlobalPort = portLabel?.trimmingCharacters(in: .whitespacesAndNewlines)

        var launched: [(UUID, AppleSiliconDevice)] = []
        for device in eligible {
            let jobID = UUID()
            let perSerialRaw = perECIDSerialOverrides[device.ecid]
                ?? perECIDSerialOverrides.first(where: { ECIDNormalizer.matches($0.key, device.ecid) })?.value
            let perSerial = perSerialRaw?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedSerial: String? = {
                if let perSerial, !perSerial.isEmpty { return perSerial }
                if eligible.count == 1, let trimmedGlobalSerial, !trimmedGlobalSerial.isEmpty { return trimmedGlobalSerial }
                if !device.serialNumber.isEmpty { return device.serialNumber }
                if let trimmedGlobalSerial, !trimmedGlobalSerial.isEmpty { return trimmedGlobalSerial }
                return nil
            }()
            let perPortRaw = perECIDPortLabels[device.ecid]
                ?? perECIDPortLabels.first(where: { ECIDNormalizer.matches($0.key, device.ecid) })?.value
            let perPort = perPortRaw?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedPort: String? = {
                if let perPort, !perPort.isEmpty { return perPort }
                if let trimmedGlobalPort, !trimmedGlobalPort.isEmpty { return trimmedGlobalPort }
                return device.locationID.isEmpty ? nil : "USB \(device.locationID)"
            }()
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
                diagnosis: nil,
                ownerUsername: launchingOperator,
                targetSerial: resolvedSerial,
                portLabel: resolvedPort
            )
            jobs.insert(job, at: 0)
            if let hostOSWarning {
                appendJobLine(jobID: jobID, text: "[WARNING] \(hostOSWarning)")
            }
            if selectedJobID == nil {
                selectedJobID = jobID
            }
            launched.append((jobID, device))
        }
        selectedJobID = launched.first?.0
        trimOldCompletedJobs()
        sleepManager.beginActivity(reason: "Apple Silicon \(operation.displayTitle) (\(launched.count) device(s))")
        defer {
            sleepManager.endActivity()
            if !dryRun && runningJobs.isEmpty {
                releaseFinderAndConfiguratorGuards()
            }
        }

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
                        drivePath: drivePath,
                        onForensicLogReady: { [weak self] logPath, sourceStatus in
                            Task { @MainActor [weak self] in
                                self?.updateJobForensicMetadata(jobID: jobID, logPath: logPath, sourceStatus: sourceStatus)
                            }
                        },
                        onRawBatch: { [weak self] batch in
                            Task { @MainActor [weak self] in
                                self?.appendJobRawLinesBatch(jobID: jobID, lines: batch)
                            }
                        },
                        onLine: { [weak self] line in
                            Task { @MainActor [weak self] in
                                self?.appendJobLine(jobID: jobID, text: line)
                            }
                        },
                        onRawLine: nil,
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
        guard requirePermission(.runRestore, action: "cancel an active Apple Silicon DFU job") else { return }
        if service.processRegistry.cancel(id: id) {
            updateJobProgress(jobID: id, progress: 0, step: "Cancelling cfgutil operation...")
        }
    }

    func cancelAllActive() {
        postVDMPollTask?.cancel()
        postVDMPollTask = nil
        isPollingPostVDM = false
        dfuCountdownTask?.cancel()
        dfuCountdownTask = nil
        dfuCountdownPhase = .idle
        exclamationRescueTask?.cancel()
        exclamationRescueTask = nil
        isRunningExclamationRescue = false
        exclamationRescueStage = .idle
        cancelIPSWDownload()
        stopPassiveForensicCapture()
        stopContentCacheAutoPolling(force: true)
        isAutoActivateOnLinkArmed = false
        if isRunningOOBE || isErasingOOBEPanics {
            cancelOOBEOperation()
        } else {
            activeOOBETask?.cancel()
            activeOOBETask = nil
        }
        service.processRegistry.cancelAll()
        releaseFinderAndConfiguratorGuards()
    }

    /// Clears transient per-operator UI state on logout without silently terminating in-flight jobs.
    func resetSessionState() {
        statusMessage = nil
        vdmStatusBanner = nil
        vdmStatusIsError = false
        lastScanError = nil
        officialFeedError = nil
        latestOOBEInspection = nil
        if !isRunningExclamationRescue {
            exclamationRescueStage = .idle
            exclamationRescueDevice = nil
            exclamationRescueMatchedIPSW = nil
            exclamationRescueRecommendedRemoteIPSW = nil
            exclamationRescueHostOSWarning = nil
            exclamationRescueMessage = ""
        }
        if !isPassiveForensicCaptureActive {
            passiveForensicLines.removeAll()
        }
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
        if jobs[idx].rawConsoleLines.count > 25_000 {
            jobs[idx].rawConsoleLines.removeFirst(jobs[idx].rawConsoleLines.count - 25_000)
        }
    }

    private func appendJobRawLinesBatch(jobID: UUID, lines: [String]) {
        guard !lines.isEmpty, let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        var appended: [ConsoleLine] = []
        appended.reserveCapacity(lines.count)
        for text in lines {
            let id = nextLineID
            nextLineID += 1
            appended.append(ConsoleLine(id: id, text: text))
        }
        jobs[idx].rawConsoleLines.append(contentsOf: appended)
        if jobs[idx].rawConsoleLines.count > 25_000 {
            jobs[idx].rawConsoleLines.removeFirst(jobs[idx].rawConsoleLines.count - 25_000)
        }
    }

    private func appendPassiveForensicBatch(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        var appended: [ConsoleLine] = []
        appended.reserveCapacity(lines.count)
        for text in lines {
            let id = nextLineID
            nextLineID += 1
            appended.append(ConsoleLine(id: id, text: text))
        }
        passiveForensicLines.append(contentsOf: appended)
        if passiveForensicLines.count > 25_000 {
            passiveForensicLines.removeFirst(passiveForensicLines.count - 25_000)
        }
    }

    private func updateJobForensicMetadata(
        jobID: UUID,
        logPath: String,
        sourceStatus: DFUForensicLogSourceStatus
    ) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[idx].forensicLogPath = logPath
        jobs[idx].forensicSourceStatus = sourceStatus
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
        let jobSnapshot = jobs.first(where: { $0.id == jobID })
        let serial: String = {
            if let overrideSerial = jobSnapshot?.targetSerial?.trimmingCharacters(in: .whitespacesAndNewlines),
               !overrideSerial.isEmpty {
                return overrideSerial
            }
            return device.serialNumber.isEmpty ? "ECID:\(device.ecid)" : device.serialNumber
        }()
        let imageLabel = ipsw?.fileName ?? "Apple-Latest-IPSW"
        let osLabel = ipsw?.displayLabel ?? "Latest Signed macOS"
        let portNote = jobSnapshot?.portLabel.flatMap { $0.isEmpty ? nil : "; Port=\($0)" } ?? ""
        let notes = "ECID=\(device.ecid); State=\(device.bootState.rawValue)\(portNote)"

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
        // Stamp the launching operator stored on the job (immune to mid-job shift changes).
        let storedOwner = jobSnapshot?.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let operatorName: String? = storedOwner.isEmpty ? nil : storedOwner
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
