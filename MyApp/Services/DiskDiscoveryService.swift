//
//  DiskDiscoveryService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Darwin
import DiskArbitration
import Foundation
import os

/// Central Host MacBook Protection Engine (v2.5.1).
/// Identifies the running Host MacBook's model, Board-ID, serial, IOPlatformUUID, and local network
/// addresses/hostnames so Restore, Backup, TDM Discovery, DFU Scanning, and OOBE User Data Clearing
/// NEVER list, probe, or target the Host MacBook itself.
nonisolated enum HostMachineProtection {
    static let hostModelIdentifier: String = {
        readSysctl("hw.model")
    }()

    static let hostBoardID: String = {
        parseIORegProperty("board-id")
    }()

    static let hostSerialNumber: String = {
        parseIORegProperty("IOPlatformSerialNumber")
    }()

    static let hostPlatformUUID: String = {
        parseIORegProperty("IOPlatformUUID")
    }()

    /// Returns the set of Intel model identifiers that correspond to the Host Mac itself
    /// (empty on Apple Silicon hosts, or containing the Host's Intel model on Intel hosts).
    static func hostModelExclusionSet() -> Set<String> {
        var set: Set<String> = []
        if !hostModelIdentifier.isEmpty,
           !DiskDiscoveryService.isAppleSiliconModelIdentifier(hostModelIdentifier) {
            set.insert(hostModelIdentifier)
        }
        if !hostBoardID.isEmpty,
           let boardModel = IntelTDMModelDetector.modelIdentifier(forBoardID: hostBoardID) {
            set.insert(boardModel)
        }
        return set
    }

    /// Returns `true` if `disk` belongs to the Host MacBook (boot disk or any internal disk).
    static func isHostDisk(_ disk: ConnectedDiskInfo) -> Bool {
        disk.isBootDisk || disk.isInternal
    }

    /// Returns `true` if `serial` matches this Host MacBook's own hardware serial number.
    static func isHostSerial(_ serial: String) -> Bool {
        let clean = serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !clean.isEmpty, !hostSerialNumber.isEmpty else { return false }
        return clean == hostSerialNumber.uppercased()
    }

    /// Returns `true` if `host` (hostname or IP address) resolves to or matches this Host MacBook
    /// (blocks `localhost`, `127.x.x.x`, shorthand loopback `127.1`, `::1`, `::ffff:127.0.0.1`,
    /// `0.0.0.0`, this Mac's hostname / `.local` with or without trailing `.`, and all local interface IPs).
    static func isHostSelfTargetAddress(_ rawHost: String) -> Bool {
        let trimmed = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !trimmed.isEmpty else { return false }

        // Strip optional user@ prefix
        let afterAt = trimmed.components(separatedBy: "@").last ?? trimmed

        // Extract host from bracketed IPv6 ([::1]:22) or host:port
        let rawHostPart: String
        if afterAt.hasPrefix("["), let closeBracket = afterAt.firstIndex(of: "]") {
            rawHostPart = String(afterAt[afterAt.index(after: afterAt.startIndex)..<closeBracket])
        } else if afterAt.contains(":"), afterAt.filter({ $0 == ":" }).count == 1 {
            rawHostPart = afterAt.components(separatedBy: ":").first ?? afterAt
        } else {
            rawHostPart = afterAt.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        }

        // Strip IPv6 zone/scope ID (e.g. %lo0, %en0) and trailing DNS root dots (e.g. localhost.)
        var hostOnly = rawHostPart.components(separatedBy: "%").first ?? rawHostPart
        while hostOnly.hasSuffix(".") {
            hostOnly.removeLast()
        }
        guard !hostOnly.isEmpty else { return false }

        if hostOnly == "localhost"
            || hostOnly == "localhost.localdomain"
            || hostOnly == "ip6-localhost"
            || hostOnly == "ip6-loopback"
            || hostOnly.hasSuffix(".localhost") {
            return true
        }

        let localNames = localHostNames()
        let withoutLocalSuffix = hostOnly.hasSuffix(".local")
            ? String(hostOnly.dropLast(".local".count))
            : hostOnly
        if localNames.contains(hostOnly) || localNames.contains(withoutLocalSuffix) {
            return true
        }

        let localIPs = localInterfaceIPAddresses()
        if localIPs.contains(hostOnly) {
            return true
        }

        // Parse IPv6 addresses (including ::1, ::, fe80::1, and IPv4-mapped ::ffff:127.x.x.x)
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, hostOnly, &addr6) == 1 {
            let bytes = withUnsafeBytes(of: &addr6) { Array($0) }
            if bytes.count == 16 {
                let isIPv6Loopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
                let isIPv6Unspecified = bytes.allSatisfy { $0 == 0 }
                let isLinkLocalLoopback = bytes[0] == 0xFE && bytes[1] == 0x80
                    && bytes[2..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
                if isIPv6Loopback || isIPv6Unspecified || isLinkLocalLoopback {
                    return true
                }
                // IPv4-mapped IPv6 (::ffff:a.b.c.d)
                let isIPv4Mapped = bytes[0..<10].allSatisfy { $0 == 0 }
                    && bytes[10] == 0xFF && bytes[11] == 0xFF
                if isIPv4Mapped {
                    let b12 = bytes[12], b13 = bytes[13], b14 = bytes[14], b15 = bytes[15]
                    if b12 == 127 || (b12 == 0 && b13 == 0 && b14 == 0 && b15 == 0) {
                        return true
                    }
                    let mappedV4 = "\(b12).\(b13).\(b14).\(b15)"
                    if localIPs.contains(mappedV4) {
                        return true
                    }
                }
            }
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_ntop(AF_INET6, &addr6, &buf, socklen_t(buf.count)) != nil {
                let canonicalV6 = String(cString: buf).lowercased()
                if localIPs.contains(canonicalV6) {
                    return true
                }
            }
            return false
        }

        // Parse all IPv4 forms via inet_aton (handles 127.x.x.x, 127.1, 127.0.1, 0.0.0.0, 0, hex/decimal loopback)
        var addr4 = in_addr()
        if inet_aton(hostOnly, &addr4) != 0 {
            let hostOrder = UInt32(bigEndian: addr4.s_addr)
            let firstOctet = (hostOrder >> 24) & 0xFF
            if firstOctet == 127 || hostOrder == 0 {
                return true
            }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            if inet_ntop(AF_INET, &addr4, &buf, socklen_t(buf.count)) != nil {
                let canonicalV4 = String(cString: buf).lowercased()
                if localIPs.contains(canonicalV4) {
                    return true
                }
            }
        }

        return false
    }

    static func localHostNames() -> Set<String> {
        var names: Set<String> = []
        var procHost = ProcessInfo.processInfo.hostName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while procHost.hasSuffix(".") { procHost.removeLast() }
        if !procHost.isEmpty {
            names.insert(procHost)
            let baseProc = procHost.hasSuffix(".local")
                ? String(procHost.dropLast(".local".count))
                : procHost
            names.insert(baseProc)
            names.insert(baseProc + ".local")
        }
        if var localName = readCommandOutput("/usr/sbin/scutil", ["--get", "LocalHostName"])?.lowercased() {
            while localName.hasSuffix(".") { localName.removeLast() }
            if !localName.isEmpty {
                names.insert(localName)
                let baseLocal = localName.hasSuffix(".local")
                    ? String(localName.dropLast(".local".count))
                    : localName
                names.insert(baseLocal)
                names.insert(baseLocal + ".local")
            }
        }
        return names
    }

    static func localInterfaceIPAddresses() -> Set<String> {
        var addresses: Set<String> = ["127.0.0.1", "::1"]
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return addresses
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            if let sa = current.pointee.ifa_addr {
                let family = sa.pointee.sa_family
                if family == UInt8(AF_INET) || family == UInt8(AF_INET6) {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let result = getnameinfo(
                        sa,
                        socklen_t(sa.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    if result == 0 {
                        let ip = String(cString: hostname).lowercased()
                        let withoutScope = ip.components(separatedBy: "%").first ?? ip
                        if !withoutScope.isEmpty {
                            addresses.insert(withoutScope)
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return addresses
    }

    private static func readSysctl(_ key: String) -> String {
        readCommandOutput("/usr/sbin/sysctl", ["-n", key]) ?? ""
    }

    private static func parseIORegProperty(_ propertyName: String) -> String {
        guard let text = readCommandOutput("/usr/sbin/ioreg", ["-rd1", "-c", "IOPlatformExpertDevice"]) else {
            return ""
        }
        for rawLine in text.components(separatedBy: .newlines) where rawLine.contains("\"\(propertyName)\"") {
            if let eqIdx = rawLine.firstIndex(of: "=") {
                let rhs = rawLine[rawLine.index(after: eqIdx)...]
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \"<>"))
                if !rhs.isEmpty {
                    return rhs
                }
            }
        }
        return ""
    }

    private static func readCommandOutput(_ executable: String, _ arguments: [String]) -> String? {
        guard let data = DiskDiscoveryService.runSync(executable, arguments: arguments),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Watches for real-time Thunderbolt Target Disk Mode & external SSD hot-plug events
/// using Apple's native DiskArbitration framework (zero external dependencies).
final class DiskHotPlugWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.yesrestorebackup.diskarbitration")
    private var session: DASession?
    private var onChange: (@Sendable () -> Void)?
    private var debounceWorkItem: DispatchWorkItem?
    private var readyAfterUptime: TimeInterval = 0

    nonisolated static func shouldIgnoreHotPlugDisk(_ description: [String: Any]?) -> Bool {
        guard let description else { return false }
        if let model = description[kDADiskDescriptionDeviceModelKey as String] as? String {
            let lower = model.lowercased()
            if lower.contains("disk image") || lower.contains("udif") {
                return true
            }
        }
        if let proto = description[kDADiskDescriptionDeviceProtocolKey as String] as? String,
           proto.localizedCaseInsensitiveContains("Disk Image") {
            return true
        }
        return false
    }

    private static let appearedCallback: DADiskAppearedCallback = { disk, ctx in
        guard let ctx else { return }
        if let desc = DADiskCopyDescription(disk) as? [String: Any],
           DiskHotPlugWatcher.shouldIgnoreHotPlugDisk(desc) {
            return
        }
        let watcher = Unmanaged<DiskHotPlugWatcher>.fromOpaque(ctx).takeUnretainedValue()
        watcher.scheduleDebouncedNotification()
    }

    private static let disappearedCallback: DADiskDisappearedCallback = { disk, ctx in
        guard let ctx else { return }
        if let desc = DADiskCopyDescription(disk) as? [String: Any],
           DiskHotPlugWatcher.shouldIgnoreHotPlugDisk(desc) {
            return
        }
        let watcher = Unmanaged<DiskHotPlugWatcher>.fromOpaque(ctx).takeUnretainedValue()
        watcher.scheduleDebouncedNotification()
    }

    func start(onChange: @escaping @Sendable () -> Void) {
        stop()
        queue.sync {
            self.onChange = onChange
            self.readyAfterUptime = ProcessInfo.processInfo.systemUptime + 2.0

            guard let session = DASessionCreate(kCFAllocatorDefault) else { return }
            self.session = session
            DASessionSetDispatchQueue(session, queue)

            let context = Unmanaged.passUnretained(self).toOpaque()
            DARegisterDiskAppearedCallback(session, nil, Self.appearedCallback, context)
            DARegisterDiskDisappearedCallback(session, nil, Self.disappearedCallback, context)
        }
    }

    private func scheduleDebouncedNotification() {
        guard ProcessInfo.processInfo.systemUptime >= readyAfterUptime else { return }
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let handler = self.onChange else { return }
            // Dispatch off `self.queue` so calling `stop()` from inside `onChange` can never deadlock on `queue.sync`
            DispatchQueue.global(qos: .utility).async {
                handler()
            }
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + .milliseconds(850), execute: work)
    }

    func stop() {
        queue.sync {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            if let session {
                let context = Unmanaged.passUnretained(self).toOpaque()
                DAUnregisterCallback(
                    session,
                    unsafeBitCast(Self.appearedCallback, to: UnsafeMutableRawPointer.self),
                    context
                )
                DAUnregisterCallback(
                    session,
                    unsafeBitCast(Self.disappearedCallback, to: UnsafeMutableRawPointer.self),
                    context
                )
                DASessionSetDispatchQueue(session, nil)
            }
            session = nil
            onChange = nil
        }
    }

    deinit {
        stop()
    }
}

/// Parses native `diskutil list -plist` and `diskutil info -plist` output to enumerate
/// disks, Thunderbolt TDM targets, FileVault lock states, mounted macOS volumes, OOBE/MDM flags, and safety locks.
nonisolated struct DiskDiscoveryService: Sendable {
    private static let discoveryQueue = DispatchQueue(
        label: "com.yesrestorebackup.diskdiscovery",
        qos: .userInitiated
    )

    nonisolated func discoverDisks(
        activeImagingDrivePath: String,
        additionalProtectedPaths: [String] = [],
        intelCatalog: [IntelMacModel] = [],
        busyDiskIDs: Set<String> = []
    ) async -> [ConnectedDiskInfo] {
        await withCheckedContinuation { continuation in
            Self.discoveryQueue.async {
                let catalog: [IntelMacModel]
                if !intelCatalog.isEmpty {
                    catalog = intelCatalog
                } else {
                    let loader = ModelCatalogService()
                    let mainModels = loader.loadCatalog(from: .main)
                    catalog = mainModels.isEmpty ? loader.loadCatalog(from: Bundle(for: AppController.self)) : mainModels
                }
                let disks = Self.discoverDisksSync(
                    activeImagingDrivePath: activeImagingDrivePath,
                    additionalProtectedPaths: additionalProtectedPaths,
                    intelCatalog: catalog,
                    busyDiskIDs: busyDiskIDs
                )
                continuation.resume(returning: disks)
            }
        }
    }

    /// Walks up parent directories from `rawPath` to find the nearest existing path on disk
    /// (resolved through symlinks) so non-existent subpaths on mounted external volumes still resolve.
    private nonisolated static func nearestExistingNormalizedPath(for rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fm = FileManager.default
        var candidate = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath().standardizedFileURL
        while !fm.fileExists(atPath: candidate.path) {
            let parent = candidate.deletingLastPathComponent().standardizedFileURL
            if parent.path == candidate.path { break }
            candidate = parent
        }
        guard fm.fileExists(atPath: candidate.path) else { return nil }
        return candidate.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Resolves the normalized mount point of the volume hosting `rawPath` (or its nearest existing ancestor).
    private nonisolated static func resolveVolumeMountPoint(for rawPath: String) -> String? {
        guard let existingPath = nearestExistingNormalizedPath(for: rawPath) else { return nil }
        let url = URL(fileURLWithPath: existingPath)
        if let volURL = (try? url.resourceValues(forKeys: [.volumeURLKey]))?.allValues[.volumeURLKey] as? URL {
            return volURL.resolvingSymlinksInPath().standardizedFileURL.path
        }
        return existingPath
    }

    /// Returns `true` if a normalized mount point (`normMP != "/"`) hosts any protected path (case-insensitive on macOS).
    nonisolated static func mountPointMatchesProtectedPaths(_ normMP: String, protectedPaths: [String]) -> Bool {
        let mpLower = normMP.lowercased()
        guard mpLower != "/", !mpLower.isEmpty else { return false }
        let mpPrefix = mpLower.hasSuffix("/") ? mpLower : mpLower + "/"
        for protected in protectedPaths {
            let pLower = protected.lowercased()
            guard pLower != "/", !pLower.isEmpty else { continue }
            if pLower == mpLower || pLower.hasPrefix(mpPrefix) {
                return true
            }
        }
        return false
    }

    /// Parses `diskutil cs list -plist` to map physical store base disk IDs (e.g. `disk2`)
    /// to their CoreStorage logical volume virtual whole disk IDs (e.g. `disk3`).
    nonisolated static func parseCoreStoragePhysicalToLogicalMap(from plistData: Data) -> [String: [String]] {
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let groups = plist["CoreStorageLogicalVolumeGroups"] as? [[String: Any]] else {
            return [:]
        }
        var map: [String: [String]] = [:]
        for group in groups {
            var physBases: [String] = []
            if let pvs = group["CoreStoragePhysicalVolumes"] as? [[String: Any]] {
                for pv in pvs {
                    if let devID = pv["DeviceIdentifier"] as? String, !devID.isEmpty {
                        let base = baseDiskIdentifier(from: devID)
                        if !physBases.contains(base) { physBases.append(base) }
                    }
                }
            }
            var logicalWholeDisks: [String] = []
            if let families = group["CoreStorageLogicalVolumeFamilies"] as? [[String: Any]] {
                for family in families {
                    if let lvs = family["CoreStorageLogicalVolumes"] as? [[String: Any]] {
                        for lv in lvs {
                            if let devID = lv["DeviceIdentifier"] as? String, !devID.isEmpty {
                                let whole = baseDiskIdentifier(from: devID)
                                if !logicalWholeDisks.contains(whole) { logicalWholeDisks.append(whole) }
                            }
                        }
                    }
                }
            }
            if let directLVs = group["CoreStorageLogicalVolumes"] as? [[String: Any]] {
                for lv in directLVs {
                    if let devID = lv["DeviceIdentifier"] as? String, !devID.isEmpty {
                        let whole = baseDiskIdentifier(from: devID)
                        if !logicalWholeDisks.contains(whole) { logicalWholeDisks.append(whole) }
                    }
                }
            }
            for phys in physBases {
                for lv in logicalWholeDisks {
                    if !(map[phys]?.contains(lv) ?? false) {
                        map[phys, default: []].append(lv)
                    }
                }
            }
        }
        return map
    }

    private nonisolated static func discoverDisksSync(
        activeImagingDrivePath: String,
        additionalProtectedPaths: [String],
        intelCatalog: [IntelMacModel],
        busyDiskIDs: Set<String>
    ) -> [ConnectedDiskInfo] {
        guard let listData = Self.runSync("/usr/sbin/diskutil", arguments: ["list", "-plist"]),
              let listPlist = try? PropertyListSerialization.propertyList(from: listData, format: nil) as? [String: Any],
              let wholeDisks = listPlist["WholeDisks"] as? [String],
              let allDisksAndPartitions = listPlist["AllDisksAndPartitions"] as? [[String: Any]] else {
            return []
        }

        let rootBootWhole = Self.diskInfo(for: "/")?["ParentWholeDisk"] as? String

        // Collect all non-root protected paths (active imaging drive + any mounted/configured bench drives)
        // so external imaging drives remain protected even while operating in Host-Workspace mode.
        var protectedNormalizedPaths: [String] = []
        var protectedWholeDisks: Set<String> = []
        let candidateRawPaths = [activeImagingDrivePath] + additionalProtectedPaths
        for rawPath in candidateRawPaths {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let normPath = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath().standardizedFileURL.path
            guard normPath != "/" else { continue }

            if let volMount = Self.resolveVolumeMountPoint(for: normPath) {
                // Exclude Host boot volume ("/") so Host boot disk remains classified as boot, not imaging drive
                if volMount != "/" {
                    protectedNormalizedPaths.append(volMount)
                    protectedNormalizedPaths.append(normPath)
                    if let whole = Self.diskInfo(for: volMount)?["ParentWholeDisk"] as? String,
                       whole != rootBootWhole {
                        protectedWholeDisks.insert(whole)
                    }
                }
            } else {
                protectedNormalizedPaths.append(normPath)
            }
        }

        var physicalToSynthesized: [String: [String]] = [:]
        var hasCoreStoragePartitions = false
        for entry in allDisksAndPartitions {
            if let content = entry["Content"] as? String,
               content.localizedCaseInsensitiveContains("Apple_CoreStorage") {
                hasCoreStoragePartitions = true
            }
            if let parts = entry["Partitions"] as? [[String: Any]] {
                for part in parts {
                    if let content = part["Content"] as? String,
                       content.localizedCaseInsensitiveContains("Apple_CoreStorage") {
                        hasCoreStoragePartitions = true
                    }
                }
            }
            if let synthID = entry["DeviceIdentifier"] as? String,
               let stores = entry["APFSPhysicalStores"] as? [[String: Any]] {
                for store in stores {
                    if let storeID = store["DeviceIdentifier"] as? String {
                        let basePhysical = Self.baseDiskIdentifier(from: storeID)
                        if !(physicalToSynthesized[basePhysical]?.contains(synthID) ?? false) {
                            physicalToSynthesized[basePhysical, default: []].append(synthID)
                        }
                    }
                }
            }
        }

        // Only query CoreStorage topology when CoreStorage partitions are actually present on a connected disk
        var coreStorageLogicalDiskIDs: Set<String> = []
        if hasCoreStoragePartitions,
           let csData = Self.runSync("/usr/sbin/diskutil", arguments: ["cs", "list", "-plist"]) {
            let csMap = Self.parseCoreStoragePhysicalToLogicalMap(from: csData)
            for (physBase, lvIDs) in csMap {
                for lvID in lvIDs {
                    coreStorageLogicalDiskIDs.insert(lvID)
                    if !(physicalToSynthesized[physBase]?.contains(lvID) ?? false) {
                        physicalToSynthesized[physBase, default: []].append(lvID)
                    }
                }
            }
        }

        var partitionMap: [String: [[String: Any]]] = [:]
        for entry in allDisksAndPartitions {
            if let devID = entry["DeviceIdentifier"] as? String {
                var children: [[String: Any]] = []
                if let parts = entry["Partitions"] as? [[String: Any]] {
                    children.append(contentsOf: parts)
                }
                if let apfsVols = entry["APFSVolumes"] as? [[String: Any]] {
                    children.append(contentsOf: apfsVols)
                }
                // CoreStorage logical volumes expose MountPoint/VolumeName directly on the virtual whole disk entry
                if children.isEmpty && (coreStorageLogicalDiskIDs.contains(devID) || entry["MountPoint"] != nil || entry["VolumeName"] != nil) {
                    children.append(entry)
                }
                partitionMap[devID] = children
            }
        }

        var results: [ConnectedDiskInfo] = []

        for wholeID in wholeDisks {
            guard let info = Self.diskInfo(for: wholeID) else { continue }

            let isVirtualOrSynthesized = (info["VirtualOrPhysical"] as? String)?.lowercased() == "virtual"
            let isDiskImage = (info["BusProtocol"] as? String)?.localizedCaseInsensitiveContains("Disk Image") == true
            if isVirtualOrSynthesized && !isDiskImage {
                continue
            }

            let mediaName = (info["MediaName"] as? String)
                ?? (info["IORegistryEntryName"] as? String)
                ?? wholeID
            let sizeBytes = (info["TotalSize"] as? Int64)
                ?? Int64((info["TotalSize"] as? NSNumber)?.int64Value ?? 0)
            let busProtocol = (info["BusProtocol"] as? String) ?? "Unknown"
            let isInternal: Bool
            if let internalFlag = info["Internal"] as? Bool {
                isInternal = internalFlag
            } else if let devLoc = (info["DeviceLocation"] as? String)?.lowercased() {
                isInternal = !devLoc.contains("external")
            } else {
                isInternal = true
            }
            let isRemovable = (info["RemovableMediaOrExternalDevice"] as? Bool) ?? !isInternal
            let smartStatus = (info["SMARTStatus"] as? String) ?? "Not Supported"

            let synthIDs = physicalToSynthesized[wholeID] ?? []
            var isBootDisk = (wholeID == rootBootWhole) || synthIDs.contains(where: { $0 == rootBootWhole })
            var isImagingDrive = protectedWholeDisks.contains(wholeID) || synthIDs.contains(where: { protectedWholeDisks.contains($0) })

            var candidateChildren: [[String: Any]] = []
            candidateChildren.append(contentsOf: partitionMap[wholeID] ?? [])
            for synthID in synthIDs {
                candidateChildren.append(contentsOf: partitionMap[synthID] ?? [])
            }

            for child in candidateChildren {
                guard let mp = child["MountPoint"] as? String, !mp.isEmpty else { continue }
                let normMP = URL(fileURLWithPath: mp).resolvingSymlinksInPath().standardizedFileURL.path
                if normMP == "/" || normMP == "/System/Volumes/Data" {
                    isBootDisk = true
                } else if Self.mountPointMatchesProtectedPaths(normMP, protectedPaths: protectedNormalizedPaths) {
                    isImagingDrive = true
                }
            }

            // Host MacBook Protection: NEVER probe Host boot/internal disks for TDM model or volume capture
            let isHostProtectedDisk = isBootDisk || isInternal
            var isFileVaultLocked = false
            var encryptedVolumeCount = 0
            let isExternalPhysical = !isHostProtectedDisk && !isImagingDrive && !isDiskImage
            var prebootCandidates: [(volID: String, mountPoint: String)] = []
            var recoveryCandidates: [(volID: String, mountPoint: String)] = []
            var efiCandidates: [(volID: String, mountPoint: String)] = []

            var mountedVolumes: [MountedVolumeInfo] = []
            for child in candidateChildren {
                guard let volID = child["DeviceIdentifier"] as? String else { continue }
                let mountPoint = (child["MountPoint"] as? String) ?? ""
                let rawVolName = child["VolumeName"] as? String
                let rawContent = (child["Content"] as? String) ?? ""

                if isExternalPhysical {
                    if rawVolName == "Preboot" {
                        prebootCandidates.append((volID: volID, mountPoint: mountPoint))
                    } else if rawVolName == "Recovery" {
                        recoveryCandidates.append((volID: volID, mountPoint: mountPoint))
                    } else if rawContent.caseInsensitiveCompare("EFI") == .orderedSame
                                || rawVolName?.caseInsensitiveCompare("EFI") == .orderedSame {
                        efiCandidates.append((volID: volID, mountPoint: mountPoint))
                    }
                }

                if isExternalPhysical {
                    let directLock = Self.detectFileVaultLock(inVolumeInfo: child)
                    if directLock.isEncrypted { encryptedVolumeCount += 1 }
                    if directLock.isLocked { isFileVaultLocked = true }

                    let isSystemAux = rawVolName.map { ["Preboot", "Recovery", "VM", "Update"].contains($0) } ?? false
                    if mountPoint.isEmpty,
                       !isSystemAux,
                       let volInfo = Self.diskInfo(for: volID) {
                        let detailed = Self.detectFileVaultLock(inVolumeInfo: volInfo)
                        if detailed.isEncrypted && !directLock.isEncrypted {
                            encryptedVolumeCount += 1
                        }
                        if detailed.isLocked {
                            isFileVaultLocked = true
                        }
                    }
                }

                guard !mountPoint.isEmpty else { continue }

                let volName = rawVolName ?? volID
                let fs = (child["Content"] as? String) ?? "APFS"
                let vSize = (child["Size"] as? Int64)
                    ?? Int64((child["Size"] as? NSNumber)?.int64Value ?? 0)

                let mountURL = URL(fileURLWithPath: mountPoint)
                let capVals = try? mountURL.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
                let resolvedTotal = vSize > 0 ? vSize : Int64(capVals?.volumeTotalCapacity ?? 0)
                let resolvedFree = Int64(capVals?.volumeAvailableCapacity ?? 0)

                // Never inspect Host Mac's internal volumes as TDM/capture sources
                let inspection: VolumeInspectionResult
                if isHostProtectedDisk || mountPoint == "/" || mountPoint == "/System/Volumes/Data" {
                    inspection = VolumeInspectionResult(
                        osVersion: nil,
                        osBuild: nil,
                        isIntel: false,
                        isOOBEReady: false,
                        hasMDM: false,
                        modelHint: nil,
                        modelSource: nil,
                        serialHint: nil
                    )
                } else {
                    inspection = Self.inspectMountedSystemVolume(at: mountPoint)
                }

                mountedVolumes.append(
                    MountedVolumeInfo(
                        id: volID,
                        deviceIdentifier: volID,
                        deviceNode: "/dev/\(volID)",
                        volumeName: volName,
                        mountPoint: mountPoint,
                        fileSystem: fs,
                        sizeBytes: resolvedTotal,
                        freeBytes: resolvedFree,
                        detectedOSVersion: inspection.osVersion,
                        detectedOSBuild: inspection.osBuild,
                        isIntelSystemVolume: inspection.isIntel,
                        isOOBEReady: inspection.isOOBEReady,
                        hasMDMProfile: inspection.hasMDM,
                        detectedModelHint: inspection.modelHint,
                        detectedModelSource: inspection.modelSource,
                        detectedSerialHint: inspection.serialHint
                    )
                )
            }

            // High-Precision Intel TDM Auto-Model Detection (v2.6.2 — Blank-SSD IOKit Ancestor + Zero-⊘ Guard)
            var hwModelHint: String?
            var hwModelSource: String?
            var hwSerialHint: String?
            var fingerprint: TDMHardwareFingerprint?
            var candidateResolution: TDMHardwareCandidateResolution?

            let volumeModel = mountedVolumes.compactMap(\.detectedModelHint).first
            let volumeSerial = mountedVolumes.compactMap(\.detectedSerialHint).first
            let hasInstalledOS = mountedVolumes.contains(where: { $0.detectedOSVersion != nil })

            if isExternalPhysical {
                // Capture per-disk IORegistry ancestor fingerprint (<5ms, Host-isolated, parallel-safe)
                let fp = TDMHardwareFingerprintEngine.captureFingerprint(forWholeDisk: wholeID)
                fingerprint = fp
                if hwSerialHint == nil, let usbSN = fp.usbSerialNumber, !usbSN.isEmpty {
                    hwSerialHint = usbSN
                }
                var isTransientDFUHandoff = false
                let isBusyTargetDisk = busyDiskIDs.contains(wholeID)

                if volumeModel == nil {
                    // Layer 2A–2C: Skip mounting/unmounting Preboot/Recovery/EFI while an active job owns this disk!
                    if !isBusyTargetDisk {
                    // Layer 2A: Unencrypted APFS Preboot single-board probe (FileVault-safe, rejects PlatformSupport.plist)
                    for preboot in prebootCandidates {
                        let prebootHit = IntelTDMModelDetector.inspectUnencryptedPrebootVolume(
                            prebootDeviceID: preboot.volID,
                            existingMountPoint: preboot.mountPoint
                        )
                        if let m = prebootHit.modelIdentifier {
                            hwModelHint = m
                            hwModelSource = prebootHit.source
                            if hwSerialHint == nil { hwSerialHint = prebootHit.serialNumber }
                            break
                        }
                    }

                    // Layer 2B: Unencrypted APFS Recovery volume (survives Macintosh HD-only erases)
                    if hwModelHint == nil {
                        for rec in recoveryCandidates {
                            let recHit = IntelTDMModelDetector.inspectUnencryptedRecoveryVolume(
                                recoveryDeviceID: rec.volID,
                                existingMountPoint: rec.mountPoint
                            )
                            if let m = recHit.modelIdentifier {
                                hwModelHint = m
                                hwModelSource = recHit.source
                                break
                            }
                        }
                    }

                    // Layer 2C: EFI System Partition (ESP) firmware update capsules (/EFI/APPLE/FIRMWARE/*.scap)
                    if hwModelHint == nil {
                        for efi in efiCandidates {
                            let efiHit = IntelTDMModelDetector.inspectEFISystemPartition(
                                efiDeviceID: efi.volID,
                                existingMountPoint: efi.mountPoint
                            )
                            if let m = efiHit.modelIdentifier {
                                hwModelHint = m
                                hwModelSource = efiHit.source
                                break
                            }
                        }
                    }
                    } // end !isBusyTargetDisk

                    // Layer 1A: Direct per-disk IORegistry ancestor identifiers (iBridge2,x, JxxxAP, Board-ID, Model)
                    if hwModelHint == nil, fp.directBusIdentifiers.count == 1, let directID = fp.directBusIdentifiers.first {
                        hwModelHint = directID
                        hwModelSource = "IOKit Target Bus Descriptor"
                    }

                    // Layer 1B: USB TDM 12-char Intel Serial Number offline EEEE code decode
                    if hwModelHint == nil, let sn = hwSerialHint,
                       let decoded = IntelSerialModelDecoder.shared.decodeOffline(serial: sn) {
                        hwModelHint = decoded.modelID
                        hwModelSource = decoded.source
                    }

                    // Layer 1C: Target-scoped Thunderbolt & USB TDM hardware bus probe (excludes Host Mac!)
                    if hwModelHint == nil {
                        let busHit = IntelTDMModelDetector.inspectHardwareBus(
                            forWholeDisk: wholeID,
                            busProtocol: busProtocol
                        )
                        hwModelHint = busHit.modelIdentifier
                        hwModelSource = busHit.source
                        if hwSerialHint == nil { hwSerialHint = busHit.serialNumber }
                        if hwModelHint == nil, let busSN = busHit.serialNumber,
                           let decoded = IntelSerialModelDecoder.shared.decodeOffline(serial: busSN) {
                            hwModelHint = decoded.modelID
                            hwModelSource = decoded.source
                        }
                    }

                    // Layer 0A (v2.6.2): Permanent Hardware Cache lookup by erase-proof SSD Serial or TB Switch UID
                    if hwModelHint == nil,
                       let cached = KnownHardwareCacheService.shared.lookup(
                           ssdSerial: fp.ssdHardwareSerial,
                           switchUID: fp.thunderboltSwitchUID
                       ) {
                        hwModelHint = cached.record.modelIdentifier
                        hwModelSource = cached.matchedBy
                        if hwSerialHint == nil { hwSerialHint = cached.record.macSerial }
                    }

                    // Layer 0B (v2.7.0 Hardened): Recent Intel T2 DFU -> TDM Blank-SSD Handoff (30-min TTL, unconsumed only)
                    // Requires confirmed Apple T2 storage AND hardware fingerprint compatibility (SSD series M/N + TB family)
                    // so a non-T2 Mac or different T2 Mac NEVER inherits the wrong model or poisons KnownHardwareCache!
                    if hwModelHint == nil,
                       !hasInstalledOS,
                       fp.isAppleT2Storage,
                       let handoff = RecentT2DFUHandoffStore.shared.latestAvailableRecord(),
                       TDMHardwareFingerprintEngine.isModelCompatible(
                           handoff.macModelIdentifier,
                           with: fp,
                           catalog: intelCatalog
                       ) {
                        hwModelHint = handoff.macModelIdentifier
                        hwModelSource = "Verified via T2 DFU Handoff (\(handoff.aNumber))"
                        isTransientDFUHandoff = true
                    }

                    // Layer 0C (v2.6.2): Zero-⊘ Candidate-Set Hardware Classifier (SSD Series + Controller + TB Family)
                    if hwModelHint == nil {
                        let resolution = TDMHardwareFingerprintEngine.classify(
                            fingerprint: fp,
                            catalog: intelCatalog
                        )
                        candidateResolution = resolution
                        if resolution.tier == .verifiedExact, let exactID = resolution.exactModelIdentifier {
                            hwModelHint = exactID
                            hwModelSource = resolution.sourceLabel ?? "Hardware Fingerprint"
                        }
                    }
                }

                // Auto-remember verified model against permanent SSD Serial / TB Switch UID so future blank wipes recognize it!
                // Never persist transient T2 DFU handoffs during passive scan — only bind once technician confirms/restores!
                if !isTransientDFUHandoff, let verifiedModel = volumeModel ?? hwModelHint {
                    KnownHardwareCacheService.shared.remember(
                        modelIdentifier: verifiedModel,
                        macSerial: volumeSerial ?? hwSerialHint,
                        ssdSerial: fp.ssdHardwareSerial,
                        switchUID: fp.thunderboltSwitchUID,
                        source: hwModelSource ?? "Verified TDM Detection"
                    )
                }
            }

            let resolvedLinkSpeed: USBLinkSpeedInfo? = {
                if let usbMbps = fingerprint?.usbLinkSpeedMbps {
                    return USBLinkSpeedInfo.fromMbps(usbMbps)
                }
                if let tbGbps = fingerprint?.thunderboltLinkSpeedGbps, tbGbps > 0 {
                    return USBLinkSpeedInfo.fromMbps(tbGbps * 1000)
                }
                return nil
            }()

            results.append(
                ConnectedDiskInfo(
                    id: wholeID,
                    deviceIdentifier: wholeID,
                    deviceNode: "/dev/\(wholeID)",
                    mediaName: mediaName,
                    sizeBytes: sizeBytes,
                    busProtocol: busProtocol,
                    isInternal: isInternal,
                    isRemovable: isRemovable,
                    isDiskImage: isDiskImage,
                    isBootDisk: isBootDisk,
                    isImagingDrive: isImagingDrive,
                    smartStatus: smartStatus,
                    volumes: mountedVolumes,
                    isFileVaultLocked: isFileVaultLocked,
                    encryptedVolumeCount: encryptedVolumeCount,
                    hardwareDetectedModelHint: hwModelHint,
                    hardwareDetectedModelSource: hwModelSource,
                    hardwareDetectedSerialHint: hwSerialHint,
                    hardwareFingerprint: fingerprint,
                    hardwareCandidateResolution: candidateResolution,
                    usbLinkSpeed: resolvedLinkSpeed
                )
            )
        }

        return results.sorted { lhs, rhs in
            if lhs.isTDMTargetAllowed != rhs.isTDMTargetAllowed {
                return lhs.isTDMTargetAllowed && !rhs.isTDMTargetAllowed
            }
            if lhs.isThunderbolt != rhs.isThunderbolt {
                return lhs.isThunderbolt && !rhs.isThunderbolt
            }
            return lhs.deviceIdentifier.compare(rhs.deviceIdentifier, options: .numeric) == .orderedAscending
        }
    }

    /// Evaluates a `diskutil info -plist` or `APFSVolumes` dictionary for FileVault / APFS encryption lock state.
    nonisolated static func detectFileVaultLock(inVolumeInfo info: [String: Any]) -> (isEncrypted: Bool, isLocked: Bool) {
        let fileVaultBool = (info["FileVault"] as? Bool) ?? false
        let encryptionBool = (info["Encryption"] as? Bool) ?? false
        let lockedBool = (info["Locked"] as? Bool) ?? false
        let apfsLockedBool = (info["APFSVolumeLocked"] as? Bool) ?? false
        let encStatus = (info["EncryptionStatus"] as? String) ?? ""
        let mountPoint = (info["MountPoint"] as? String) ?? ""

        let encStatusHasLockedWord = encStatus.range(
            of: #"\blocked\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        let encStatusHasUnlockedWord = encStatus.range(
            of: #"\bunlocked\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil

        let isEncrypted = fileVaultBool
            || encryptionBool
            || encStatus.localizedCaseInsensitiveContains("encrypted")
            || encStatusHasLockedWord
            || encStatusHasUnlockedWord

        let isLocked = lockedBool
            || apfsLockedBool
            || encStatusHasLockedWord
            || (isEncrypted && mountPoint.isEmpty && !encStatusHasUnlockedWord)

        return (isEncrypted, isLocked)
    }

    /// Parses a raw `diskutil list -plist` buffer (exposed for unit testing).
    nonisolated static func parseWholeDiskIdentifiers(from plistData: Data) -> [String] {
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let wholeDisks = plist["WholeDisks"] as? [String] else {
            return []
        }
        return wholeDisks
    }

    nonisolated static func baseDiskIdentifier(from identifier: String) -> String {
        var stripped = identifier.replacingOccurrences(of: "/dev/", with: "")
        if stripped.hasPrefix("rdisk") {
            stripped = "disk" + stripped.dropFirst(5)
        }
        if let range = stripped.range(of: #"^disk\d+"#, options: .regularExpression) {
            return String(stripped[range])
        }
        return stripped
    }

    /// Returns `true` if a model identifier belongs to an Apple Silicon Mac (excluded from Intel catalog).
    nonisolated static func isAppleSiliconModelIdentifier(_ identifier: String) -> Bool {
        if identifier.hasPrefix("MacStudio") { return true }
        if identifier == "MacBookAir10,1" || identifier == "MacBookPro17,1" || identifier == "Macmini9,1" {
            return true
        }
        if identifier.hasPrefix("MacBookPro18,") || identifier.hasPrefix("iMac21,") {
            return true
        }
        if let range = identifier.range(of: #"^Mac(\d+),"#, options: .regularExpression) {
            let digits = identifier[range].dropFirst(3).dropLast(1)
            if let major = Int(digits), major >= 13 {
                return true
            }
        }
        return false
    }

    private static let intelModelIdentifierRegex = try? NSRegularExpression(
        pattern: #"\b(MacBookPro|MacBookAir|MacBook|iMacPro|iMac|Macmini|MacPro)\d+,\d+\b"#
    )

    /// Extracts an Intel Mac model identifier (e.g., `MacBookPro16,1`) from any text/plist string,
    /// explicitly excluding Apple Silicon identifiers (`MacBookAir10,1`, `MacBookPro17,1`, `Mac13,*`+, etc.).
    nonisolated static func extractIntelModelIdentifier(from text: String) -> String? {
        guard let regex = Self.intelModelIdentifierRegex else {
            return nil
        }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            let candidate = String(text[range])
            if !isAppleSiliconModelIdentifier(candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Inspects a Mach-O or Fat/Universal binary header directly in pure Swift (zero external tools).
    nonisolated static func binaryContainsX86_64Slice(atPath path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return false }

        let cpuTypeX86_64: UInt32 = 0x01000007

        func readUInt32BE(at offset: Int) -> UInt32 {
            (UInt32(header[offset]) << 24)
                | (UInt32(header[offset + 1]) << 16)
                | (UInt32(header[offset + 2]) << 8)
                | UInt32(header[offset + 3])
        }

        func readUInt32LE(at offset: Int) -> UInt32 {
            UInt32(header[offset])
                | (UInt32(header[offset + 1]) << 8)
                | (UInt32(header[offset + 2]) << 16)
                | (UInt32(header[offset + 3]) << 24)
        }

        let magicBE = readUInt32BE(at: 0)
        switch magicBE {
        case 0xFEEDFACF:
            return readUInt32BE(at: 4) == cpuTypeX86_64
        case 0xCFFAEDFE:
            return readUInt32LE(at: 4) == cpuTypeX86_64
        case 0xCAFEBABE:
            let nfat = Int(min(readUInt32BE(at: 4), 64))
            for i in 0..<nfat {
                let off = 8 + i * 20
                guard off + 4 <= header.count else { break }
                if readUInt32BE(at: off) == cpuTypeX86_64 { return true }
            }
            return false
        case 0xBEBAFECA:
            let nfat = Int(min(readUInt32LE(at: 4), 64))
            for i in 0..<nfat {
                let off = 8 + i * 20
                guard off + 4 <= header.count else { break }
                if readUInt32LE(at: off) == cpuTypeX86_64 { return true }
            }
            return false
        case 0xCAFEBABF:
            let nfat = Int(min(readUInt32BE(at: 4), 64))
            for i in 0..<nfat {
                let off = 8 + i * 32
                guard off + 4 <= header.count else { break }
                if readUInt32BE(at: off) == cpuTypeX86_64 { return true }
            }
            return false
        case 0xBFBAFECA:
            let nfat = Int(min(readUInt32LE(at: 4), 64))
            for i in 0..<nfat {
                let off = 8 + i * 32
                guard off + 4 <= header.count else { break }
                if readUInt32LE(at: off) == cpuTypeX86_64 { return true }
            }
            return false
        default:
            return false
        }
    }

    private nonisolated static func diskInfo(for target: String) -> [String: Any]? {
        guard let data = runSync("/usr/sbin/diskutil", arguments: ["info", "-plist", target]),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return dict
    }

    private nonisolated struct VolumeInspectionResult {
        let osVersion: String?
        let osBuild: String?
        let isIntel: Bool
        let isOOBEReady: Bool
        let hasMDM: Bool
        let modelHint: String?
        let modelSource: String?
        let serialHint: String?
    }

    private nonisolated static func inspectMountedSystemVolume(at mountPoint: String) -> VolumeInspectionResult {
        let fm = FileManager.default
        let mountURL = URL(fileURLWithPath: mountPoint)
        let dataCompanionPath = mountPoint == "/" ? "/" : "\(mountPoint) - Data"
        let dataRoots = fm.fileExists(atPath: dataCompanionPath) && dataCompanionPath != mountPoint
            ? [mountPoint, dataCompanionPath]
            : [mountPoint]

        var hasMDM = false
        for root in dataRoots {
            let mdmMarkers = [
                "\(root)/private/var/db/ConfigurationProfiles/Settings/.cloudConfigHasActivationRecord",
                "\(root)/private/var/db/ConfigurationProfiles/Settings/.cloudConfigRecordFound",
                "\(root)/private/var/db/ConfigurationProfiles/Settings/.cloudConfigProfileInstalled"
            ]
            if mdmMarkers.contains(where: { fm.fileExists(atPath: $0) }) {
                hasMDM = true
                break
            }
        }

        var setupDoneExists = false
        for root in dataRoots {
            let setupMarkers = [
                "\(root)/var/db/.AppleSetupDone",
                "\(root)/private/var/db/.AppleSetupDone"
            ]
            if setupMarkers.contains(where: { fm.fileExists(atPath: $0) }) {
                setupDoneExists = true
                break
            }
        }

        let deepHit = IntelTDMModelDetector.inspectMountedVolume(at: mountPoint)
        let modelHint = deepHit.modelIdentifier
        let modelSource = deepHit.source
        let serialHint = deepHit.serialNumber

        let sysVerURL = mountURL.appendingPathComponent("System/Library/CoreServices/SystemVersion.plist")
        guard let data = try? Data(contentsOf: sysVerURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return VolumeInspectionResult(
                osVersion: nil,
                osBuild: nil,
                isIntel: false,
                isOOBEReady: false,
                hasMDM: hasMDM,
                modelHint: modelHint,
                modelSource: modelSource,
                serialHint: serialHint
            )
        }
        let version = dict["ProductVersion"] as? String
        let build = dict["ProductBuildVersion"] as? String

        let launchdPath = mountURL.appendingPathComponent("sbin/launchd").path
        let isIntel = fm.fileExists(atPath: launchdPath) && Self.binaryContainsX86_64Slice(atPath: launchdPath)

        return VolumeInspectionResult(
            osVersion: version,
            osBuild: build,
            isIntel: isIntel,
            isOOBEReady: version != nil && !setupDoneExists,
            hasMDM: hasMDM,
            modelHint: modelHint,
            modelSource: modelSource,
            serialHint: serialHint
        )
    }

    /// Captures a lightweight, read-only Hardware QC snapshot (SSD SMART health, media name, capacity)
    /// for a target disk using `diskutil info -plist /dev/<diskID>`.
    nonisolated func captureHardwareQCSnapshot(
        forDiskID diskID: String,
        activationLockSummary: String? = nil
    ) -> HardwareQCSnapshot? {
        Self.captureHardwareQCSnapshot(forDiskID: diskID, activationLockSummary: activationLockSummary)
    }

    /// Captures a lightweight, read-only Hardware QC snapshot (SSD SMART health, media name, capacity)
    /// for a target disk using `diskutil info -plist /dev/<diskID>`.
    nonisolated static func captureHardwareQCSnapshot(
        forDiskID diskID: String,
        activationLockSummary: String? = nil
    ) -> HardwareQCSnapshot? {
        let base = baseDiskIdentifier(from: diskID.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !base.isEmpty else { return nil }
        let deviceNode = base.hasPrefix("/dev/") ? base : "/dev/\(base)"
        guard let info = diskInfo(for: deviceNode) else { return nil }
        return parseHardwareQCSnapshot(fromDiskInfo: info, activationLockSummary: activationLockSummary)
    }

    /// Pure parser for a `diskutil info -plist` dictionary into a `HardwareQCSnapshot` (unit-testable).
    nonisolated static func parseHardwareQCSnapshot(
        fromDiskInfo info: [String: Any],
        activationLockSummary: String? = nil,
        capturedAt: Date = Date()
    ) -> HardwareQCSnapshot? {
        let rawSmart = (info["SMARTStatus"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let smartStatus = (rawSmart?.isEmpty == false) ? rawSmart! : "Not Supported"
        let rawMedia = ((info["MediaName"] as? String) ?? (info["IORegistryEntryName"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let mediaName = (rawMedia?.isEmpty == false) ? rawMedia : nil
        let totalSize: Int64? = {
            if let s = info["TotalSize"] as? Int64, s > 0 { return s }
            if let n = info["TotalSize"] as? NSNumber, n.int64Value > 0 { return n.int64Value }
            return nil
        }()
        return HardwareQCSnapshot(
            smartStatus: smartStatus,
            ssdMediaName: mediaName,
            ssdCapacityBytes: totalSize,
            batteryCycleCount: nil,
            batteryMaxCapacityPercent: nil,
            activationLockSummary: activationLockSummary,
            capturedAt: capturedAt
        )
    }

    nonisolated static func runSync(
        _ executable: String,
        arguments: [String],
        timeout: TimeInterval = 8.0
    ) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        let outBox = OSAllocatedUnfairLock(initialState: Data())
        let readGroup = DispatchGroup()
        let exitSem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSem.signal()
        }

        readGroup.enter()
        do {
            try process.run()
            try? outPipe.fileHandleForWriting.close()
        } catch {
            try? outPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            readGroup.leave()
            return nil
        }

        DispatchQueue.global(qos: .utility).async {
            let data = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            try? outPipe.fileHandleForReading.close()
            outBox.withLock { $0 = data }
            readGroup.leave()
        }

        var didTimeout = false
        if exitSem.wait(timeout: .now() + timeout) == .timedOut {
            didTimeout = true
            if process.isRunning {
                process.terminate()
                if exitSem.wait(timeout: .now() + 0.5) == .timedOut && process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                    _ = exitSem.wait(timeout: .now() + 0.5)
                }
            }
        }
        _ = readGroup.wait(timeout: .now() + 1.0)
        try? outPipe.fileHandleForReading.close()

        guard !didTimeout, process.terminationStatus == 0 else { return nil }
        return outBox.withLock { $0 }
    }
}
