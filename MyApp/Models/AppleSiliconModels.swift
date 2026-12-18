//
//  AppleSiliconModels.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation

nonisolated enum AppleSiliconTab: String, CaseIterable, Identifiable, Sendable {
    case dfuRestore = "With DFU Mode (Restore & ! Rescue)"
    case oobeDataClear = "Clean User Data (OOBE)"
    case noDFUHostCache = "Without DFU (Host OS Cache & Recovery)"

    var id: String { rawValue }
}

nonisolated enum AppleSiliconOperationKind: String, Sendable {
    case dfuRestore = "M_SERIES_DFU_RESTORE"
    case dfuRevive = "M_SERIES_DFU_REVIVE"

    var displayTitle: String {
        switch self {
        case .dfuRestore: return "DFU Restore (Clean OS + Hello Screen)"
        case .dfuRevive: return "DFU Revive (Firmware/Recovery Only)"
        }
    }

    var cfgutilSubcommand: String {
        switch self {
        case .dfuRestore: return "restore"
        case .dfuRevive: return "revive"
        }
    }
}

nonisolated enum VDMActionKind: String, Sendable {
    case enterDFU = "dfu"
    case rebootTarget = "reboot"

    var displayTitle: String {
        switch self {
        case .enterDFU: return "Put Mac into DFU Mode"
        case .rebootTarget: return "Restart Target Mac"
        }
    }
}

nonisolated struct AppleSiliconHostPortInfo: Identifiable, Hashable, Sendable {
    let rid: Int
    let ioClass: String
    let address: Int
    let isConnected: Bool
    let portDescription: String

    var id: Int { rid }

    var isMagSafePort: Bool {
        portDescription.localizedCaseInsensitiveContains("magsafe")
    }

    var displayLabel: String {
        let baseName = portDescription.isEmpty ? "USB-C Port" : portDescription
        let ridNote = (rid == 0) ? "RID 0 — Host DFU Port" : "RID \(rid)"
        let connTag = isConnected ? "Connected" : "Idle"
        return "\(baseName) (\(ridNote)) • \(connTag)"
    }
}

nonisolated struct HostVDMPortInventory: Sendable {
    let isAppleSiliconHost: Bool
    let hostBoard: String
    let ports: [AppleSiliconHostPortInfo]

    var usbCPorts: [AppleSiliconHostPortInfo] {
        ports
            .filter { !$0.isMagSafePort }
            .sorted { $0.rid < $1.rid }
    }
}

nonisolated enum DFUCountdownPhase: String, Sendable {
    case idle
    case holdAllFourKeys
    case releaseThreeKeepPower
    case detectedTrueDFU
}

nonisolated struct DFUErrorDiagnosis: Equatable, Sendable {
    let code: String
    let title: String
    let cause: String
    let recommendedSteps: [String]
    let isLikelyPostFlashSuccess: Bool

    init(
        code: String,
        title: String,
        cause: String,
        recommendedSteps: [String],
        isLikelyPostFlashSuccess: Bool = false
    ) {
        self.code = code
        self.title = title
        self.cause = cause
        self.recommendedSteps = recommendedSteps
        self.isLikelyPostFlashSuccess = isLikelyPostFlashSuccess
    }
}

nonisolated struct ConfiguratorFirmwareCacheInfo: Equatable, Sendable {
    let directoryPath: String
    let totalBytes: Int64
    let macIPSWCount: Int
    let otherFileCount: Int

    static let empty = ConfiguratorFirmwareCacheInfo(
        directoryPath: "",
        totalBytes: 0,
        macIPSWCount: 0,
        otherFileCount: 0
    )

    var totalFileCount: Int {
        macIPSWCount + otherFileCount
    }

    var hasCachedFiles: Bool {
        totalBytes > 0 && totalFileCount > 0
    }

    var hasMacIPSWs: Bool {
        macIPSWCount > 0
    }

    var formattedTotalSize: String {
        ByteCountFormatter.string(fromByteCount: max(0, totalBytes), countStyle: .file)
    }
}

nonisolated struct ContentCacheStatus: Sendable {
    let activated: Bool
    let active: Bool
    let port: Int
    let cacheUsedBytes: Int64
    let cacheFreeBytes: Int64
    let bytesReturnedToClients: Int64
    let bytesStoredFromOrigin: Int64
    let cachePath: String
    let localSubnetsOnly: Bool?
    let thunderboltBridgeActive: Bool
    let errorMessage: String?

    var formattedCacheUsed: String {
        ByteCountFormatter.string(fromByteCount: max(0, cacheUsedBytes), countStyle: .file)
    }

    var formattedCacheFree: String {
        ByteCountFormatter.string(fromByteCount: max(0, cacheFreeBytes), countStyle: .file)
    }

    var formattedBytesReturned: String {
        ByteCountFormatter.string(fromByteCount: max(0, bytesReturnedToClients), countStyle: .file)
    }

    var formattedBytesFromOrigin: String {
        ByteCountFormatter.string(fromByteCount: max(0, bytesStoredFromOrigin), countStyle: .file)
    }

    var needsThunderboltBridgeFix: Bool {
        localSubnetsOnly != false
    }
}

nonisolated struct AppleSiliconModelCatalogFile: Codable, Sendable {
    let app: String
    let author: String
    let schemaVersion: Int
    let architecture: String
    let models: [AppleSiliconMacModel]
}

nonisolated struct AppleSiliconMacModel: Codable, Identifiable, Hashable, Sendable {
    let modelIdentifier: String
    let marketingName: String
    let family: String
    let chipFamily: String
    let year: Int
    let minOSMajor: Int
    let formFactor: String
    let dfuPortLocation: String
    let dfuEntrySteps: String

    var id: String { modelIdentifier }

    var isLaptop: Bool {
        formFactor.lowercased() == "laptop"
    }
}

nonisolated enum AppleSiliconBootState: String, Sendable {
    case dfu = "DFU"
    case recovery = "Recovery"
    case booted = "Booted"
    case unknown = "Unknown"

    nonisolated static func parse(_ raw: String?) -> AppleSiliconBootState {
        let lower = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("dfu") { return .dfu }
        if lower.contains("recover") { return .recovery }
        if lower.contains("boot") || lower.contains("normal") { return .booted }
        return .unknown
    }
}

nonisolated struct AppleSiliconDevice: Identifiable, Hashable, Sendable {
    let ecid: String
    let deviceType: String
    let deviceClass: String
    let locationID: String
    let bootState: AppleSiliconBootState
    let rawBootedState: String
    let name: String
    let serialNumber: String
    let firmwareVersion: String
    let buildVersion: String
    let isRestorable: Bool
    let matchedModel: AppleSiliconMacModel?

    var id: String { ecid }

    var isStuckInIBootRecovery: Bool {
        bootState == .recovery
    }

    var displayName: String {
        if let matchedModel {
            return matchedModel.marketingName
        }
        if !deviceType.isEmpty {
            return deviceType
        }
        if !name.isEmpty {
            return name
        }
        return "Apple Silicon Mac (DFU)"
    }

    var displaySubtitle: String {
        var parts: [String] = []
        if let matchedModel {
            parts.append(matchedModel.chipFamily)
            parts.append(matchedModel.modelIdentifier)
        } else if !deviceType.isEmpty {
            parts.append(deviceType)
        }
        parts.append("ECID \(ecid)")
        if !locationID.isEmpty {
            parts.append("Port \(locationID)")
        }
        return parts.joined(separator: " • ")
    }

    /// Strict Apple Silicon Mac whitelist + non-Mac / Intel T2 hard block.
    /// Guarantees iPhones, iPads, Apple TVs, Watches, Vision Pro, HomePods,
    /// VirtualMacs, and Intel T2 (iBridge2,*) Macs are NEVER shown or wiped here.
    nonisolated static func isAllowedAppleSiliconMac(
        deviceType: String,
        deviceClass: String,
        catalogModelIDs: Set<String>
    ) -> Bool {
        let typeTrimmed = deviceType.trimmingCharacters(in: .whitespacesAndNewlines)
        let classTrimmed = deviceClass.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerType = typeTrimmed.lowercased()
        let lowerClass = classTrimmed.lowercased()

        // Hard block list — NEVER allow iOS/iPadOS/watchOS/tvOS/visionOS/AudioAccessory/T2/VM
        let blockedPrefixes = [
            "iphone", "ipad", "ipod", "appletv", "watch",
            "realitydevice", "audioaccessory", "ibridge", "virtualmac", "j137", "j132"
        ]
        for prefix in blockedPrefixes {
            if lowerType.hasPrefix(prefix) || lowerClass.hasPrefix(prefix) {
                return false
            }
        }
        if lowerClass.contains("iphone") || lowerClass.contains("ipad") ||
            lowerClass.contains("ipod") || lowerClass.contains("watch") ||
            lowerClass.contains("appletv") || lowerClass.contains("ibridge") ||
            lowerClass.contains("t2") {
            return false
        }

        // Exact match in M-Series catalog
        if !typeTrimmed.isEmpty && catalogModelIDs.contains(typeTrimmed) {
            return true
        }

        // Known Apple Silicon Mac identifier prefixes (covers future M5/M6 Mac17,*/Mac18,* models too)
        if let majorPrefix = extractModelFamilyAndMajor(typeTrimmed) {
            switch majorPrefix.family {
            case "Mac":
                // Apple Silicon unified Mac identifiers start at Mac13,1 (M1 Max Studio) onward
                return majorPrefix.major >= 13
            case "MacBookAir":
                return majorPrefix.major >= 10
            case "MacBookPro":
                return majorPrefix.major >= 17
            case "Macmini":
                return majorPrefix.major >= 9
            case "iMac":
                return majorPrefix.major >= 21
            default:
                return false
            }
        }

        // In deep DFU mode before OS enumeration, cfgutil sometimes reports empty deviceType
        // with deviceClass == "Mac" (never "iPhone"/"iPad"/"iBridge"). Allow only explicit Mac class.
        if typeTrimmed.isEmpty && (lowerClass == "mac" || lowerClass == "macintosh") {
            return true
        }

        return false
    }

    nonisolated private static func extractModelFamilyAndMajor(_ id: String) -> (family: String, major: Int)? {
        guard let commaIdx = id.firstIndex(of: ",") else { return nil }
        let left = String(id[..<commaIdx])
        var familyEnd = left.endIndex
        while familyEnd > left.startIndex {
            let prev = left.index(before: familyEnd)
            if left[prev].isNumber {
                familyEnd = prev
            } else {
                break
            }
        }
        let family = String(left[..<familyEnd])
        let numStr = String(left[familyEnd...])
        guard !family.isEmpty, let major = Int(numStr) else { return nil }
        return (family, major)
    }
}

nonisolated struct AppleSiliconScanResult: Sendable {
    let devices: [AppleSiliconDevice]
    let ignoredNonMSeriesCount: Int
    let nativeUSBDFUCount: Int
    let nativeUSBRecoveryCount: Int
    let errorMessage: String?
}

nonisolated struct IPSWImageInfo: Identifiable, Hashable, Sendable {
    let id: String
    let fileURL: URL
    let fileName: String
    let sizeBytes: Int64
    let modifiedDate: Date?
    let productVersion: String?
    let buildVersion: String?
    let supportedProductTypes: [String]
    let isValidManifest: Bool

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var displayLabel: String {
        if let ver = productVersion, !ver.isEmpty {
            let buildSuffix = buildVersion.map { " (\($0))" } ?? ""
            return "macOS \(ver)\(buildSuffix)"
        }
        return fileName
    }

    nonisolated func supports(deviceType: String) -> Bool? {
        guard isValidManifest, !supportedProductTypes.isEmpty else { return nil }
        let trimmed = deviceType.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return supportedProductTypes.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }
}

nonisolated struct OfficialIPSWFeedEntry: Identifiable, Hashable, Sendable {
    let id: String
    let productVersion: String
    let buildVersion: String
    let firmwareURL: String
    let firmwareSHA1: String
    let supportedModels: [String]

    var fileName: String {
        URL(string: firmwareURL)?.lastPathComponent ?? "UniversalMac_\(productVersion)_\(buildVersion)_Restore.ipsw"
    }

    var displayLabel: String {
        "macOS \(productVersion) (\(buildVersion)) — Universal Apple Silicon IPSW"
    }
}

nonisolated struct AppleSiliconReadinessStatus: Sendable {
    static let recommendedHostFreeBytes: Int64 = 60_000_000_000 // 60 GB

    let cfgutilPath: String?
    let cfgutilVersion: String?
    let appleConfiguratorAppRunning: Bool
    let tssReachable: Bool
    let tssStatusDetail: String
    let nativeUSBDFUCount: Int
    let nativeUSBRecoveryCount: Int
    let hostFreeSpaceBytes: Int64
    let isAppleSiliconHost: Bool
    let vdmHelperPath: String?
    let configuratorCache: ConfiguratorFirmwareCacheInfo

    init(
        cfgutilPath: String?,
        cfgutilVersion: String?,
        appleConfiguratorAppRunning: Bool,
        tssReachable: Bool,
        tssStatusDetail: String,
        nativeUSBDFUCount: Int,
        nativeUSBRecoveryCount: Int,
        hostFreeSpaceBytes: Int64,
        isAppleSiliconHost: Bool,
        vdmHelperPath: String?,
        configuratorCache: ConfiguratorFirmwareCacheInfo = .empty
    ) {
        self.cfgutilPath = cfgutilPath
        self.cfgutilVersion = cfgutilVersion
        self.appleConfiguratorAppRunning = appleConfiguratorAppRunning
        self.tssReachable = tssReachable
        self.tssStatusDetail = tssStatusDetail
        self.nativeUSBDFUCount = nativeUSBDFUCount
        self.nativeUSBRecoveryCount = nativeUSBRecoveryCount
        self.hostFreeSpaceBytes = hostFreeSpaceBytes
        self.isAppleSiliconHost = isAppleSiliconHost
        self.vdmHelperPath = vdmHelperPath
        self.configuratorCache = configuratorCache
    }

    var isCfgutilReady: Bool {
        cfgutilPath != nil
    }

    var hasRecommendedHostFreeSpace: Bool {
        hostFreeSpaceBytes >= Self.recommendedHostFreeBytes
    }

    var formattedHostFreeSpace: String {
        ByteCountFormatter.string(fromByteCount: max(0, hostFreeSpaceBytes), countStyle: .file)
    }

    var isNativeVDMReady: Bool {
        isAppleSiliconHost && vdmHelperPath != nil
    }
}

nonisolated struct AppleSiliconJobState: Identifiable, Sendable {
    let id: UUID
    let ecid: String
    let deviceLabel: String
    let operation: AppleSiliconOperationKind
    let ipswName: String
    var currentStep: String
    var progress: Double
    var isRunning: Bool
    var isDryRun: Bool
    var didFail: Bool
    var lastResultMessage: String?
    var startedAt: Date
    var completedAt: Date?
    var consoleLines: [ConsoleLine]
    var rawConsoleLines: [ConsoleLine] = []
    var diagnosis: DFUErrorDiagnosis?
}
