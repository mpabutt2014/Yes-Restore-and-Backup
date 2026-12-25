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

nonisolated enum ContentCacheLifecycleState: String, Equatable, Sendable {
    case active = "Active"
    case starting = "Starting"
    case registrationFailed = "Registration Failed"
    case inactive = "Inactive"
}

nonisolated struct ContentCacheIPRange: Codable, Hashable, Sendable {
    let first: String
    let last: String

    var displayLabel: String { "\(first) – \(last)" }
}

nonisolated struct HostIPv4InterfaceInfo: Identifiable, Hashable, Sendable {
    let interfaceName: String
    let ipAddress: String
    let netmask: String
    let rangeStart: String
    let rangeEnd: String
    let isRFC1918Private: Bool
    let isCGNAT: Bool
    let isThunderboltBridge: Bool
    let isVPNTunnel: Bool
    let isPrimaryRoute: Bool
    let hasActiveLink: Bool

    init(
        interfaceName: String,
        ipAddress: String,
        netmask: String,
        rangeStart: String,
        rangeEnd: String,
        isRFC1918Private: Bool,
        isCGNAT: Bool,
        isThunderboltBridge: Bool,
        isVPNTunnel: Bool,
        isPrimaryRoute: Bool,
        hasActiveLink: Bool = true
    ) {
        self.interfaceName = interfaceName
        self.ipAddress = ipAddress
        self.netmask = netmask
        self.rangeStart = rangeStart
        self.rangeEnd = rangeEnd
        self.isRFC1918Private = isRFC1918Private
        self.isCGNAT = isCGNAT
        self.isThunderboltBridge = isThunderboltBridge
        self.isVPNTunnel = isVPNTunnel
        self.isPrimaryRoute = isPrimaryRoute
        self.hasActiveLink = hasActiveLink
    }

    var id: String { "\(interfaceName):\(ipAddress)" }

    var classificationLabel: String {
        if interfaceName == "bridge100" { return "Internet Sharing NAT Bridge (RFC 1918)" }
        if isThunderboltBridge { return "Thunderbolt / USB-C Bridge (RFC 1918)" }
        if isVPNTunnel { return "VPN Tunnel" }
        if isRFC1918Private { return "Private LAN (RFC 1918)" }
        if isCGNAT { return "Carrier NAT (100.64/10)" }
        return "Public / Non-RFC 1918 IP"
    }
}

nonisolated enum ContentCacheAdaptiveMode: Equatable, Sendable {
    /// Host primary network already uses RFC 1918 private addressing — Apple's default auto interface works for LAN + USB-C/Thunderbolt.
    case autoDefaultHost(primaryInterface: String, ipAddress: String)
    /// Host primary network has a non-RFC 1918 IP behind NAT, so Content Caching must bind an active RFC 1918 interface (e.g. bridge0 / bridge100 / Ethernet).
    case autoBindActiveRFC1918(interfaceName: String, ipAddress: String, isBridge: Bool)
    /// Host primary network is non-RFC 1918 and NO active-carrier RFC 1918 interface is available yet.
    case needsActiveRFC1918Interface(badInterface: String, badIP: String)

    var badgeTitle: String {
        switch self {
        case .autoDefaultHost(let iface, _):
            return "Adaptive: Default Host (\(iface))"
        case .autoBindActiveRFC1918(let iface, let ip, _):
            return "Adaptive: Bind \(iface) (\(ip))"
        case .needsActiveRFC1918Interface:
            return "Needs Active RFC 1918 Link"
        }
    }

    var detailDescription: String {
        switch self {
        case .autoDefaultHost(let iface, let ip):
            return "Your Host network (\(iface) = \(ip)) is already RFC 1918 compliant. Adaptive setup leaves Interface on macOS Auto and enables AllowSharedCaching + cross-subnet Thunderbolt/USB-C Internet Sharing."
        case .autoBindActiveRFC1918(let iface, let ip, let isBridge):
            let kind = isBridge ? "active Thunderbolt/USB-C bridge" : "active RFC 1918 interface"
            return "Primary Wi-Fi/LAN uses a non-RFC 1918 IP behind NAT. Adaptive setup binds Content Caching to \(kind) \(iface) (\(ip)) as _assetcache with multi-bridge ListenRanges so Apple CDN accepts registration."
        case .needsActiveRFC1918Interface(let badIface, let badIP):
            return "Primary interface \(badIface) (\(badIP)) is non-RFC 1918 and no active RFC 1918 bridge or Ethernet link is currently up. Connect a target Mac via Thunderbolt/USB-C with Internet Sharing enabled, or connect an RFC 1918 router (192.168.x / 10.x)."
        }
    }
}

nonisolated struct ContentCacheNetworkPreflight: Sendable {
    let interfaces: [HostIPv4InterfaceInfo]
    let primaryInterface: HostIPv4InterfaceInfo?
    let nonRFC1918Interfaces: [HostIPv4InterfaceInfo]
    let rfc1918BridgeInterfaces: [HostIPv4InterfaceInfo]
    let rfc1918LANInterfaces: [HostIPv4InterfaceInfo]
    let activeVPNInterfaces: [HostIPv4InterfaceInfo]

    static let empty = ContentCacheNetworkPreflight(
        interfaces: [],
        primaryInterface: nil,
        nonRFC1918Interfaces: [],
        rfc1918BridgeInterfaces: [],
        rfc1918LANInterfaces: [],
        activeVPNInterfaces: []
    )

    var hasPublicAddressMismatchRisk: Bool {
        !nonRFC1918Interfaces.isEmpty
    }

    /// Active-carrier RFC 1918 interface best suited to bind when primary egress is non-RFC 1918.
    var activeRFC1918BindCandidate: HostIPv4InterfaceInfo? {
        if let activeLAN = rfc1918LANInterfaces.first(where: { $0.hasActiveLink }) {
            return activeLAN
        }
        if let activeBridge100 = rfc1918BridgeInterfaces.first(where: { $0.hasActiveLink && $0.interfaceName == "bridge100" }) {
            return activeBridge100
        }
        if let activeBridge = rfc1918BridgeInterfaces.first(where: { $0.hasActiveLink }) {
            return activeBridge
        }
        return nil
    }

    var adaptiveMode: ContentCacheAdaptiveMode {
        if let bad = nonRFC1918Interfaces.first {
            if let candidate = activeRFC1918BindCandidate {
                return .autoBindActiveRFC1918(
                    interfaceName: candidate.interfaceName,
                    ipAddress: candidate.ipAddress,
                    isBridge: candidate.isThunderboltBridge
                )
            }
            return .needsActiveRFC1918Interface(badInterface: bad.interfaceName, badIP: bad.ipAddress)
        }
        if let primary = primaryInterface {
            return .autoDefaultHost(primaryInterface: primary.interfaceName, ipAddress: primary.ipAddress)
        }
        if let candidate = activeRFC1918BindCandidate {
            return .autoDefaultHost(primaryInterface: candidate.interfaceName, ipAddress: candidate.ipAddress)
        }
        return .autoDefaultHost(primaryInterface: "auto", ipAddress: "RFC 1918")
    }

    var recommendedBindInterface: HostIPv4InterfaceInfo? {
        if let activeCandidate = activeRFC1918BindCandidate {
            return activeCandidate
        }
        if let natBridge = rfc1918BridgeInterfaces.first(where: { $0.interfaceName == "bridge100" }) {
            return natBridge
        }
        if let bridge = rfc1918BridgeInterfaces.first {
            return bridge
        }
        return rfc1918LANInterfaces.first
    }

    var recommendedListenRanges: [ContentCacheIPRange] {
        // Prioritize active RFC 1918 LAN + Internet Sharing (bridge100) + Thunderbolt Bridge (bridge0)
        let candidates = rfc1918LANInterfaces + rfc1918BridgeInterfaces
        // Ensure standard macOS Internet Sharing (192.168.2.x) and Thunderbolt Bridge (192.168.3.x) are covered
        var seen = Set<String>()
        var result: [ContentCacheIPRange] = []
        for iface in candidates {
            let key = "\(iface.rangeStart)-\(iface.rangeEnd)"
            if seen.insert(key).inserted {
                result.append(ContentCacheIPRange(first: iface.rangeStart, last: iface.rangeEnd))
            }
        }
        if result.isEmpty {
            result = [
                ContentCacheIPRange(first: "192.168.2.1", last: "192.168.2.254"),
                ContentCacheIPRange(first: "192.168.3.1", last: "192.168.3.254")
            ]
        }
        return result
    }

    var summaryWarning: String? {
        switch adaptiveMode {
        case .autoBindActiveRFC1918(let iface, let ip, _):
            if let bad = nonRFC1918Interfaces.first {
                return "Host interface \(bad.interfaceName) has non-private IP \(bad.ipAddress) (outside 10.x / 172.16–31.x / 192.168.x). Apple CDN strictly rejects mismatched public IPs (HTTP 403 / 60s timeout). Click 'Bind \(iface) Bench Preset & Activate' to bind active RFC 1918 interface \(iface) (\(ip)) + multi-bridge ranges."
            }
        case .needsActiveRFC1918Interface(let badIface, let badIP):
            let idleBridges = rfc1918BridgeInterfaces.filter { !$0.hasActiveLink }
            if !idleBridges.isEmpty {
                let idleSummary = idleBridges.map { "\($0.interfaceName) (\($0.ipAddress))" }.joined(separator: ", ")
                return "Host interface \(badIface) has non-RFC 1918 IP \(badIP) behind NAT (Apple CDN blocks this with HTTP 403). Configured bridges [\(idleSummary)] are currently idle with no connected cable. Plug a target Mac into USB-C/Thunderbolt (or arm 'Auto-Activate on USB-C Link'), or switch this Host's Wi-Fi/Ethernet to a 192.168.x / 10.x router."
            }
            return "Host interface \(badIface) has non-RFC 1918 IP \(badIP) behind NAT (outside 10.x / 172.16–31.x / 192.168.x). Apple Content Caching requires an active RFC 1918 interface — enable Internet Sharing + connect a target Mac via USB-C/Thunderbolt, or switch this Host's Wi-Fi/Ethernet to a 192.168.x / 10.x router."
        case .autoDefaultHost:
            break
        }
        if let vpn = activeVPNInterfaces.first {
            return "Active VPN tunnel detected on \(vpn.interfaceName) (\(vpn.ipAddress)). Split/corporate VPN routing can cause Apple Content Caching registration to time out."
        }
        return nil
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
    let startupStatus: String
    let registrationStatus: Int
    let registrationResponseCode: Int?
    let registrationError: String?
    let privateAddresses: [String]
    let publicAddress: String?
    let configuredInterface: String?
    let configuredListenRangesOnly: Bool?
    let configuredListenRanges: [ContentCacheIPRange]
    let activeBridgeInterfaces: [String]
    // v3.1.0 Extended pre-flight, telemetry & NAT/DataPath health fields
    let canActivate: Bool
    let canActivateReason: String?
    let cacheStatus: String
    let alerts: [String]
    let allowSharedCaching: Bool
    let cacheLimitBytes: Int64
    let reservedVolumeSpaceBytes: Int64
    let macSoftwareCachedBytes: Int64
    let totalBytesDropped: Int64
    let internetSharingEnabled: Bool
    let internetSharingPrimaryInterface: String?
    let internetSharingDevices: [String]
    let configuredIdleBridgeInterfaces: [String]
    let dataPathHealthError: String?
    let dataPathIsExternal: Bool
    let locatorReachable: Bool?
    let locatorDetail: String?

    init(
        activated: Bool,
        active: Bool,
        port: Int,
        cacheUsedBytes: Int64,
        cacheFreeBytes: Int64,
        bytesReturnedToClients: Int64,
        bytesStoredFromOrigin: Int64,
        cachePath: String,
        localSubnetsOnly: Bool?,
        thunderboltBridgeActive: Bool,
        errorMessage: String?,
        startupStatus: String = "",
        registrationStatus: Int = 0,
        registrationResponseCode: Int? = nil,
        registrationError: String? = nil,
        privateAddresses: [String] = [],
        publicAddress: String? = nil,
        configuredInterface: String? = nil,
        configuredListenRangesOnly: Bool? = nil,
        configuredListenRanges: [ContentCacheIPRange] = [],
        activeBridgeInterfaces: [String] = [],
        canActivate: Bool = true,
        canActivateReason: String? = nil,
        cacheStatus: String = "",
        alerts: [String] = [],
        allowSharedCaching: Bool = true,
        cacheLimitBytes: Int64 = 0,
        reservedVolumeSpaceBytes: Int64 = 0,
        macSoftwareCachedBytes: Int64 = 0,
        totalBytesDropped: Int64 = 0,
        internetSharingEnabled: Bool = false,
        internetSharingPrimaryInterface: String? = nil,
        internetSharingDevices: [String] = [],
        configuredIdleBridgeInterfaces: [String] = [],
        dataPathHealthError: String? = nil,
        dataPathIsExternal: Bool = false,
        locatorReachable: Bool? = nil,
        locatorDetail: String? = nil
    ) {
        self.activated = activated
        self.active = active
        self.port = port
        self.cacheUsedBytes = cacheUsedBytes
        self.cacheFreeBytes = cacheFreeBytes
        self.bytesReturnedToClients = bytesReturnedToClients
        self.bytesStoredFromOrigin = bytesStoredFromOrigin
        self.cachePath = cachePath
        self.localSubnetsOnly = localSubnetsOnly
        self.thunderboltBridgeActive = thunderboltBridgeActive
        self.errorMessage = errorMessage
        self.startupStatus = startupStatus
        self.registrationStatus = registrationStatus
        self.registrationResponseCode = registrationResponseCode
        self.registrationError = registrationError
        self.privateAddresses = privateAddresses
        self.publicAddress = publicAddress
        self.configuredInterface = configuredInterface
        self.configuredListenRangesOnly = configuredListenRangesOnly
        self.configuredListenRanges = configuredListenRanges
        self.activeBridgeInterfaces = activeBridgeInterfaces
        self.canActivate = canActivate
        self.canActivateReason = canActivateReason
        self.cacheStatus = cacheStatus
        self.alerts = alerts
        self.allowSharedCaching = allowSharedCaching
        self.cacheLimitBytes = cacheLimitBytes
        self.reservedVolumeSpaceBytes = reservedVolumeSpaceBytes
        self.macSoftwareCachedBytes = macSoftwareCachedBytes
        self.totalBytesDropped = totalBytesDropped
        self.internetSharingEnabled = internetSharingEnabled
        self.internetSharingPrimaryInterface = internetSharingPrimaryInterface
        self.internetSharingDevices = internetSharingDevices
        self.configuredIdleBridgeInterfaces = configuredIdleBridgeInterfaces
        self.dataPathHealthError = dataPathHealthError
        self.dataPathIsExternal = dataPathIsExternal
        self.locatorReachable = locatorReachable
        self.locatorDetail = locatorDetail
    }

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

    var formattedMacSoftwareCached: String {
        ByteCountFormatter.string(fromByteCount: max(0, macSoftwareCachedBytes), countStyle: .file)
    }

    var bandwidthSavedPercent: Int {
        guard bytesReturnedToClients > 0 else { return 0 }
        let saved = max(0, bytesReturnedToClients - bytesStoredFromOrigin)
        let pct = Int((Double(saved) / Double(bytesReturnedToClients) * 100.0).rounded())
        return min(100, max(0, pct))
    }

    var needsThunderboltBridgeFix: Bool {
        localSubnetsOnly != false || !allowSharedCaching
    }

    var hasStalePrior403Error: Bool {
        let regErr = (registrationError ?? "").uppercased()
        return !activated && (registrationResponseCode == 403 || regErr.contains("MISMATCHED_PUBLIC_ADDRESSES"))
    }

    var isPublicAddressMismatchError: Bool {
        guard activated, !active else { return false }
        let regErr = (registrationError ?? "").uppercased()
        if regErr == "NOT_ACTIVATED" {
            return false
        }
        return regErr.contains("MISMATCHED_PUBLIC_ADDRESSES") || registrationResponseCode == 403
    }

    var lifecycleState: ContentCacheLifecycleState {
        if active {
            return .active
        }
        // Only treat startup/registration failures as active errors when the cache is actually activated;
        // a stopped cache (`activated == false`) should cleanly report `.inactive`.
        if !activated {
            return .inactive
        }
        let st = startupStatus.uppercased()
        if st == "FAILED" || registrationStatus < 0 || !(registrationError ?? "").isEmpty {
            return .registrationFailed
        }
        return .starting
    }

    var humanReadableDiagnosis: String? {
        humanReadableDiagnosis(preflight: nil)
    }

    func humanReadableDiagnosis(preflight: ContentCacheNetworkPreflight?) -> String? {
        if !canActivate, let reason = canActivateReason, !reason.isEmpty {
            return "Content Caching cannot activate on this Host: \(reason)"
        }
        if let dpErr = dataPathHealthError, !dpErr.isEmpty {
            return dpErr
        }
        if isPublicAddressMismatchError {
            let code = registrationResponseCode ?? 403
            let errText: String = {
                let raw = (registrationError ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty || raw.uppercased() == "NOT_ACTIVATED" {
                    return "MISMATCHED_PUBLIC_ADDRESSES_NOT_SUPPORTED"
                }
                return raw
            }()
            let localDetail: String = {
                if !privateAddresses.isEmpty {
                    return "local IP [\(privateAddresses.joined(separator: ", "))]"
                }
                if let bad = preflight?.nonRFC1918Interfaces.first {
                    return "non-RFC 1918 interface \(bad.interfaceName) (\(bad.ipAddress))"
                }
                return "a non-RFC 1918 local IP"
            }()
            let publicClause: String = {
                if let pub = publicAddress?.trimmingCharacters(in: .whitespacesAndNewlines), !pub.isEmpty {
                    return " behind public IP \(pub)"
                }
                return " behind NAT"
            }()
            let actionGuidance: String = {
                if let pf = preflight {
                    switch pf.adaptiveMode {
                    case .autoBindActiveRFC1918(let iface, let ip, _):
                        return "Click 'Bind \(iface) Bench Preset & Activate' to bind active RFC 1918 interface \(iface) (\(ip))."
                    case .needsActiveRFC1918Interface:
                        return "Connect a target Mac via USB-C/Thunderbolt (or arm 'Auto-Activate on USB-C Link'), or switch this Host's Wi-Fi/Ethernet to a 192.168.x / 10.x router."
                    case .autoDefaultHost:
                        return "Click 'Configure Host LAN Preset & Activate' or 'Reset Config & Retry' to clear stale network bindings."
                    }
                }
                return "Bind an active RFC 1918 interface (192.168.x / 10.x) or connect a target Mac via USB-C/Thunderbolt with Internet Sharing enabled."
            }()
            return "Apple CDN rejected registration (HTTP \(code) • \(errText)). This Host reported \(localDetail)\(publicClause). \(actionGuidance)"
        }
        if activated, let regErr = registrationError, !regErr.isEmpty, regErr.uppercased() != "NOT_ACTIVATED" {
            let codeText = registrationResponseCode.map { "HTTP \($0) • " } ?? ""
            return "Apple Content Caching registration failed (\(codeText)\(regErr)). Check internet access to lcdn-registration.apple.com, disable VPN/proxy, or Reset & Retry."
        }
        if activated && startupStatus.uppercased() == "FAILED" {
            return "AssetCache daemon failed to start (StartupStatus=FAILED). Click Reset Content Caching Config & Retry."
        }
        if !alerts.isEmpty {
            return "macOS Content Caching Alert: \(alerts.joined(separator: "; "))"
        }
        return errorMessage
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
    let maxOSMajor: Int?
    let formFactor: String
    let dfuPortLocation: String
    let dfuEntrySteps: String

    enum CodingKeys: String, CodingKey {
        case modelIdentifier
        case marketingName
        case family
        case chipFamily
        case year
        case minOSMajor
        case maxOSMajor
        case formFactor
        case dfuPortLocation
        case dfuEntrySteps
    }

    init(
        modelIdentifier: String,
        marketingName: String,
        family: String,
        chipFamily: String,
        year: Int,
        minOSMajor: Int,
        maxOSMajor: Int? = nil,
        formFactor: String,
        dfuPortLocation: String,
        dfuEntrySteps: String
    ) {
        self.modelIdentifier = modelIdentifier
        self.marketingName = marketingName
        self.family = family
        self.chipFamily = chipFamily
        self.year = year
        self.minOSMajor = minOSMajor
        self.maxOSMajor = maxOSMajor
        self.formFactor = formFactor
        self.dfuPortLocation = dfuPortLocation
        self.dfuEntrySteps = dfuEntrySteps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.modelIdentifier = try c.decode(String.self, forKey: .modelIdentifier)
        self.marketingName = try c.decode(String.self, forKey: .marketingName)
        self.family = try c.decode(String.self, forKey: .family)
        self.chipFamily = try c.decode(String.self, forKey: .chipFamily)
        self.year = try c.decode(Int.self, forKey: .year)
        self.minOSMajor = try c.decode(Int.self, forKey: .minOSMajor)
        self.maxOSMajor = try c.decodeIfPresent(Int.self, forKey: .maxOSMajor)
        self.formFactor = try c.decode(String.self, forKey: .formFactor)
        self.dfuPortLocation = try c.decode(String.self, forKey: .dfuPortLocation)
        self.dfuEntrySteps = try c.decode(String.self, forKey: .dfuEntrySteps)
    }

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
    var ownerUsername: String = ""
    var targetSerial: String? = nil
    var portLabel: String? = nil
}
