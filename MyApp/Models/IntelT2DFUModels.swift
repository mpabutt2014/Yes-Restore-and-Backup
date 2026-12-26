//
//  IntelT2DFUModels.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation

nonisolated enum DFUPlatformTrack: String, CaseIterable, Identifiable, Sendable {
    case appleSiliconMacOS = "Apple Silicon (M-Series macOS)"
    case intelT2BridgeOS = "Intel T2 (BridgeOS)"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .appleSiliconMacOS: return "M-Series macOS"
        case .intelT2BridgeOS: return "Intel T2 BridgeOS"
        }
    }

    var subfolderRelativePath: String {
        switch self {
        case .appleSiliconMacOS: return "ipsw"
        case .intelT2BridgeOS: return "ipsw/intel-t2"
        }
    }

    var minimumDownloadFreeBytes: Int64 {
        switch self {
        case .appleSiliconMacOS: return 22 * 1_073_741_824  // 22 GB (15–18 GB IPSW + headroom)
        case .intelT2BridgeOS: return 2 * 1_073_741_824     // 2 GB (~750 MB BridgeOS IPSW + headroom)
        }
    }
}

nonisolated struct FirmwareCheckResult: Sendable {
    let track: DFUPlatformTrack
    let localIPSWs: [IPSWImageInfo]
    let remoteEntries: [OfficialIPSWFeedEntry]
    let autoSelectedLocalIPSW: IPSWImageInfo?
    let latestRemoteEntry: OfficialIPSWFeedEntry?
    let updateAvailable: Bool
    let feedSourceLabel: String
    let checkedAt: Date
    let errorMessage: String?

    var statusSummary: String {
        if let err = errorMessage, remoteEntries.isEmpty {
            if let local = autoSelectedLocalIPSW {
                return "Offline — Auto-selected local \(local.displayLabel) (\(err))"
            }
            return "Unable to reach Apple firmware feed (\(err))"
        }
        if let local = autoSelectedLocalIPSW, let latest = latestRemoteEntry {
            if updateAvailable {
                return "Update available: \(latest.displayLabel) (local: \(local.displayLabel))"
            }
            return "Up to date — Auto-selected \(local.displayLabel)"
        }
        if let latest = latestRemoteEntry {
            return "Latest ready to download: \(latest.displayLabel)"
        }
        if let local = autoSelectedLocalIPSW {
            return "Auto-selected local \(local.displayLabel)"
        }
        return "No firmware found"
    }
}

nonisolated struct IntelT2ModelCatalogFile: Codable, Sendable {
    let app: String
    let author: String
    let schemaVersion: Int
    let architecture: String
    let models: [IntelT2MacModel]
}

nonisolated struct IntelT2MacModel: Codable, Identifiable, Hashable, Sendable {
    let iBridgeIdentifier: String
    let macModelIdentifier: String
    let marketingName: String
    let family: String
    let aNumber: String
    let boardConfig: String
    let bdidHex: String
    let cpidHex: String
    let year: Int
    let latestMacOSName: String
    let latestMacOSMajor: Int
    let formFactor: String
    let dfuPortLocation: String
    let dfuEntrySteps: String

    var id: String { iBridgeIdentifier }

    var isLaptop: Bool {
        formFactor.lowercased() == "laptop"
    }

    /// Normalized uppercase 2-digit hex BDID without `0x` prefix (e.g., `"3F"`, `"0A"`).
    var normalizedBDIDHex: String {
        IntelT2MacModel.normalizeHexByte(bdidHex)
    }

    nonisolated static func normalizeHexByte(_ raw: String) -> String {
        let stripped = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "0x", with: "")
        guard let value = UInt64(stripped, radix: 16) else {
            return stripped.uppercased()
        }
        return String(format: "%02X", value)
    }
}

nonisolated enum IntelT2OperationKind: String, Sendable {
    case dfuRestore = "T2_DFU_RESTORE"
    case dfuRevive = "T2_DFU_REVIVE"

    var displayTitle: String {
        switch self {
        case .dfuRestore: return "T2 DFU Restore (Wipe SSD + Fresh BridgeOS)"
        case .dfuRevive: return "T2 DFU Revive (Repair BridgeOS, Keep Data)"
        }
    }

    var cfgutilSubcommand: String {
        switch self {
        case .dfuRestore: return "restore"
        case .dfuRevive: return "revive"
        }
    }
}

nonisolated struct IntelT2USBDFUProbeHit: Identifiable, Hashable, Sendable {
    let id: String
    let cpidHex: String
    let bdidHex: String
    let ecidHex: String
    let mode: AppleSiliconBootState
    let rawSerialString: String
    let matchedModel: IntelT2MacModel?

    var displayTitle: String {
        if let m = matchedModel {
            return "\(m.marketingName) (\(m.macModelIdentifier) • \(m.aNumber))"
        }
        return "Apple T2 Mac (CPID:\(cpidHex) BDID:\(bdidHex))"
    }
}

nonisolated struct IntelT2Device: Identifiable, Hashable, Sendable {
    let ecid: String
    let iBridgeType: String
    let deviceClass: String
    let locationID: String
    let bootState: AppleSiliconBootState
    let rawBootedState: String
    let name: String
    let serialNumber: String
    let firmwareVersion: String
    let buildVersion: String
    let isRestorable: Bool
    let bdidHex: String?
    let detectedViaNativeUSBOnly: Bool
    let matchedModel: IntelT2MacModel?

    var id: String { ecid }

    var isStuckInIBootRecovery: Bool {
        bootState == .recovery
    }

    var displayName: String {
        if let matchedModel {
            return matchedModel.marketingName
        }
        if !iBridgeType.isEmpty {
            return "Intel T2 Mac (\(iBridgeType))"
        }
        if !name.isEmpty {
            return name
        }
        return "Intel T2 Mac (DFU)"
    }

    var displaySubtitle: String {
        var parts: [String] = []
        if let matchedModel {
            parts.append(matchedModel.macModelIdentifier)
            parts.append(matchedModel.aNumber)
            parts.append(matchedModel.iBridgeIdentifier)
        } else if !iBridgeType.isEmpty {
            parts.append(iBridgeType)
        }
        if let bdidHex, !bdidHex.isEmpty {
            parts.append("BDID 0x\(bdidHex)")
        }
        parts.append("ECID \(ecid)")
        if !locationID.isEmpty {
            parts.append("Port \(locationID)")
        }
        return parts.joined(separator: " • ")
    }

    /// Strict Intel T2 (`iBridge2,*`) whitelist — NEVER allows Apple Silicon Macs,
    /// iPhones, iPads, Watches, Apple TVs, Vision Pro, HomePods, or VirtualMacs.
    nonisolated static func isAllowedIntelT2Mac(
        deviceType: String,
        deviceClass: String,
        catalogIBridgeIDs: Set<String>
    ) -> Bool {
        let typeTrimmed = deviceType.trimmingCharacters(in: .whitespacesAndNewlines)
        let classTrimmed = deviceClass.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerType = typeTrimmed.lowercased()
        let lowerClass = classTrimmed.lowercased()

        // Hard-block all non-T2 platforms
        let blockedPrefixes = [
            "iphone", "ipad", "ipod", "appletv", "watch",
            "realitydevice", "audioaccessory", "virtualmac",
            "mac1", "macbookair1", "macbookpro17", "macbookpro18", "macmini9", "imac21"
        ]
        for prefix in blockedPrefixes {
            if lowerType.hasPrefix(prefix) || lowerClass.hasPrefix(prefix) {
                return false
            }
        }
        if lowerClass.contains("iphone") || lowerClass.contains("ipad") ||
            lowerClass.contains("watch") || lowerClass.contains("appletv") {
            return false
        }

        if !typeTrimmed.isEmpty && catalogIBridgeIDs.contains(typeTrimmed) {
            return true
        }
        if lowerType.hasPrefix("ibridge2,") {
            return true
        }
        if typeTrimmed.isEmpty && lowerClass.contains("ibridge") {
            return true
        }
        return false
    }
}

nonisolated struct IntelT2ScanResult: Sendable {
    let devices: [IntelT2Device]
    let usbProbeHits: [IntelT2USBDFUProbeHit]
    let ignoredNonT2Count: Int
    let errorMessage: String?
}

nonisolated struct RecentT2DFUHandoffRecord: Codable, Equatable, Sendable {
    let macModelIdentifier: String
    let iBridgeIdentifier: String
    let marketingName: String
    let aNumber: String
    let ecid: String
    let sourceLabel: String
    let recordedAt: Date
    let consumedAt: Date?
    let consumedByDiskID: String?

    init(
        macModelIdentifier: String,
        iBridgeIdentifier: String,
        marketingName: String,
        aNumber: String,
        ecid: String,
        sourceLabel: String,
        recordedAt: Date,
        consumedAt: Date? = nil,
        consumedByDiskID: String? = nil
    ) {
        self.macModelIdentifier = macModelIdentifier
        self.iBridgeIdentifier = iBridgeIdentifier
        self.marketingName = marketingName
        self.aNumber = aNumber
        self.ecid = ecid
        self.sourceLabel = sourceLabel
        self.recordedAt = recordedAt
        self.consumedAt = consumedAt
        self.consumedByDiskID = consumedByDiskID
    }

    var isFresh: Bool {
        Date().timeIntervalSince(recordedAt) <= 30 * 60
    }

    var isAvailableForHandoff: Bool {
        isFresh && consumedAt == nil
    }
}

// MARK: - Automated Internet Recovery Stuck Device Rescue Models

nonisolated enum InternetRecoveryRescueOrigin: String, Sendable {
    case intelT2DFU = "Intel T2 DFU"
    case tdmRestore = "Intel TDM Restore"
}

nonisolated enum InternetRecoveryRescueMode: String, CaseIterable, Identifiable, Sendable {
    case dfuRestore = "DFU Restore (Recommended — Full Clean Wipe)"
    case dfuRevive = "DFU Revive (Repair BridgeOS Firmware Only)"

    var id: String { rawValue }

    var operationKind: IntelT2OperationKind {
        switch self {
        case .dfuRestore: return .dfuRestore
        case .dfuRevive: return .dfuRevive
        }
    }
}

nonisolated enum InternetRecoveryRescueStage: Int, Equatable, Sendable {
    case preflight = 0
    case enteringDFU = 1
    case identifyingModel = 2
    case restoringDFU = 3
    case waitingForTDM = 4
    case confirmingRestore = 5
    case restoringTDM = 6
    case completed = 7
    case failed = 8

    var title: String {
        switch self {
        case .preflight: return "Preflight & Cable Check"
        case .enteringDFU: return "Entering T2 DFU Mode"
        case .identifyingModel: return "Identifying Model via DFU ECID"
        case .restoringDFU: return "T2 DFU BridgeOS Restore"
        case .waitingForTDM: return "Guided Target Disk Mode (Hold T)"
        case .confirmingRestore: return "Confirm Model, Image & Options"
        case .restoringTDM: return "Restoring macOS via TDM"
        case .completed: return "Rescue Complete"
        case .failed: return "Rescue Needs Attention"
        }
    }

    var stepIndex: Int {
        switch self {
        case .preflight: return 0
        case .enteringDFU: return 1
        case .identifyingModel: return 2
        case .restoringDFU: return 3
        case .waitingForTDM: return 4
        case .confirmingRestore: return 5
        case .restoringTDM: return 6
        case .completed: return 6
        case .failed: return 0
        }
    }
}

nonisolated struct RescueSessionIdentity: Equatable, Sendable {
    let ecid: String
    let bdidHex: String?
    let iBridgeIdentifier: String
    let matchedT2Model: IntelT2MacModel?
    let catalogModelID: String
    let marketingName: String
    let aNumber: String
    let latestMacOSName: String
    let latestMacOSMajor: Int
    let dfuOperation: IntelT2OperationKind?
    let dfuCompletedAt: Date?
    let isNonT2SkipDFU: Bool

    var displayHeader: String {
        if isNonT2SkipDFU {
            return "\(marketingName) (\(catalogModelID) • Non-T2 TDM Direct)"
        }
        return "\(marketingName) (\(catalogModelID) • \(aNumber))"
    }
}

@Observable
@MainActor
final class IntelT2JobState: Identifiable {
    let id: UUID
    let ecid: String
    let deviceDisplayName: String
    let matchedModel: IntelT2MacModel?
    let operation: IntelT2OperationKind
    let ipswLabel: String
    let isDryRun: Bool
    let startedAt: Date
    var progress: Double = 0
    var currentStep: String = "Queued..."
    var isRunning: Bool = true
    var didFail: Bool = false
    var isLikelyPostFlashSuccess: Bool = false
    var completedAt: Date?
    var resultSummary: String?
    var diagnosis: DFUErrorDiagnosis?
    var savedLogURL: URL?
    var consoleLines: [ConsoleLine] = []
    var ownerUsername: String = ""
    var targetSerial: String? = nil
    var portLabel: String? = nil
    var forensicLogPath: String? = nil
    var forensicSourceStatus: DFUForensicLogSourceStatus = .cfgutilOnly

    init(
        id: UUID = UUID(),
        ecid: String,
        deviceDisplayName: String,
        matchedModel: IntelT2MacModel?,
        operation: IntelT2OperationKind,
        ipswLabel: String,
        isDryRun: Bool = false,
        startedAt: Date = Date(),
        ownerUsername: String = "",
        targetSerial: String? = nil,
        portLabel: String? = nil,
        forensicLogPath: String? = nil,
        forensicSourceStatus: DFUForensicLogSourceStatus = .cfgutilOnly
    ) {
        self.id = id
        self.ecid = ecid
        self.deviceDisplayName = deviceDisplayName
        self.matchedModel = matchedModel
        self.operation = operation
        self.ipswLabel = ipswLabel
        self.isDryRun = isDryRun
        self.startedAt = startedAt
        self.ownerUsername = ownerUsername
        self.targetSerial = targetSerial
        self.portLabel = portLabel
        self.forensicLogPath = forensicLogPath
        self.forensicSourceStatus = forensicSourceStatus
    }

    var formattedElapsed: String {
        let end = completedAt ?? Date()
        let secs = max(0, Int(end.timeIntervalSince(startedAt)))
        return String(format: "%02d:%02d", secs / 60, secs % 60)
    }

    var formattedETA: String? {
        guard isRunning, progress >= 0.04, progress < 0.99 else { return nil }
        let elapsed = Date().timeIntervalSince(startedAt)
        guard elapsed >= 4 else { return nil }
        let remaining = max(0, Int((elapsed / progress) - elapsed))
        if remaining >= 3600 {
            return String(format: "%dh %02dm left", remaining / 3600, (remaining % 3600) / 60)
        }
        return String(format: "%02d:%02d left", remaining / 60, remaining % 60)
    }
}
