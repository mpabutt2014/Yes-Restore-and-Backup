//
//  DiskDiscoveryService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import DiskArbitration
import Foundation

/// Watches for real-time Thunderbolt Target Disk Mode & external SSD hot-plug events
/// using Apple's native DiskArbitration framework (zero external dependencies).
///
/// Important: `DARegisterDiskAppearedCallback` fires immediately for every existing BSD
/// disk/partition node on startup (often 50+ events at once). We suppress the initial
/// enumeration burst and debounce subsequent events on our dedicated queue so hot-plug
/// monitoring never floods disk scans.
final class DiskHotPlugWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.yesrestorebackup.diskarbitration")
    private var session: DASession?
    private var onChange: (@Sendable () -> Void)?
    private var debounceWorkItem: DispatchWorkItem?
    private var readyAfterUptime: TimeInterval = 0

    func start(onChange: @escaping @Sendable () -> Void) {
        stop()
        queue.sync {
            self.onChange = onChange
            self.readyAfterUptime = ProcessInfo.processInfo.systemUptime + 2.0

            guard let session = DASessionCreate(kCFAllocatorDefault) else { return }
            self.session = session
            DASessionSetDispatchQueue(session, queue)

            let context = Unmanaged.passUnretained(self).toOpaque()

            let appearedCallback: DADiskAppearedCallback = { _, ctx in
                guard let ctx else { return }
                let watcher = Unmanaged<DiskHotPlugWatcher>.fromOpaque(ctx).takeUnretainedValue()
                watcher.scheduleDebouncedNotification()
            }

            let disappearedCallback: DADiskDisappearedCallback = { _, ctx in
                guard let ctx else { return }
                let watcher = Unmanaged<DiskHotPlugWatcher>.fromOpaque(ctx).takeUnretainedValue()
                watcher.scheduleDebouncedNotification()
            }

            DARegisterDiskAppearedCallback(session, nil, appearedCallback, context)
            DARegisterDiskDisappearedCallback(session, nil, disappearedCallback, context)
        }
    }

    private func scheduleDebouncedNotification() {
        guard ProcessInfo.processInfo.systemUptime >= readyAfterUptime else { return }
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onChange?()
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + .milliseconds(850), execute: work)
    }

    func stop() {
        queue.sync {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            if let session {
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

    nonisolated func discoverDisks(activeImagingDrivePath: String) async -> [ConnectedDiskInfo] {
        await withCheckedContinuation { continuation in
            Self.discoveryQueue.async {
                let disks = Self.discoverDisksSync(activeImagingDrivePath: activeImagingDrivePath)
                continuation.resume(returning: disks)
            }
        }
    }

    private nonisolated static func discoverDisksSync(activeImagingDrivePath: String) -> [ConnectedDiskInfo] {
        guard let listData = Self.runSync("/usr/sbin/diskutil", arguments: ["list", "-plist"]),
              let listPlist = try? PropertyListSerialization.propertyList(from: listData, format: nil) as? [String: Any],
              let wholeDisks = listPlist["WholeDisks"] as? [String],
              let allDisksAndPartitions = listPlist["AllDisksAndPartitions"] as? [[String: Any]] else {
            return []
        }

        let rootBootWhole = Self.diskInfo(for: "/")?["ParentWholeDisk"] as? String
        let normalizedDrivePath = URL(fileURLWithPath: activeImagingDrivePath).standardizedFileURL.path
        let resolvedDriveVolumePath: String? = {
            guard FileManager.default.fileExists(atPath: normalizedDrivePath) else { return nil }
            let url = URL(fileURLWithPath: normalizedDrivePath)
            if let volURL = (try? url.resourceValues(forKeys: [.volumeURLKey]))?.allValues[.volumeURLKey] as? URL {
                return volURL.standardizedFileURL.path
            }
            return normalizedDrivePath
        }()
        let imagingWhole: String? = {
            if let volPath = resolvedDriveVolumePath,
               let whole = Self.diskInfo(for: volPath)?["ParentWholeDisk"] as? String {
                return whole
            }
            if FileManager.default.fileExists(atPath: normalizedDrivePath) {
                return Self.diskInfo(for: normalizedDrivePath)?["ParentWholeDisk"] as? String
            }
            return nil
        }()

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
                partitionMap[devID] = children
            }
        }

        var physicalToSynthesized: [String: [String]] = [:]
        for entry in allDisksAndPartitions {
            if let synthID = entry["DeviceIdentifier"] as? String,
               let stores = entry["APFSPhysicalStores"] as? [[String: Any]] {
                for store in stores {
                    if let storeID = store["DeviceIdentifier"] as? String {
                        let basePhysical = Self.baseDiskIdentifier(from: storeID)
                        physicalToSynthesized[basePhysical, default: []].append(synthID)
                    }
                }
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
                // Fail closed if macOS omits Internal & DeviceLocation metadata
                isInternal = true
            }
            let isRemovable = (info["RemovableMediaOrExternalDevice"] as? Bool) ?? !isInternal
            let smartStatus = (info["SMARTStatus"] as? String) ?? "Not Supported"

            let synthIDs = physicalToSynthesized[wholeID] ?? []
            var isBootDisk = (wholeID == rootBootWhole) || synthIDs.contains(where: { $0 == rootBootWhole })
            var isImagingDrive = (wholeID == imagingWhole) || synthIDs.contains(where: { $0 == imagingWhole })

            var candidateChildren: [[String: Any]] = []
            candidateChildren.append(contentsOf: partitionMap[wholeID] ?? [])
            for synthID in synthIDs {
                candidateChildren.append(contentsOf: partitionMap[synthID] ?? [])
            }

            // Secondary mount-point safety checks so boot disk & subdirectory imaging paths never fail open
            for child in candidateChildren {
                guard let mp = child["MountPoint"] as? String, !mp.isEmpty else { continue }
                if mp == "/" || mp == "/System/Volumes/Data" {
                    isBootDisk = true
                }
                let normMP = URL(fileURLWithPath: mp).standardizedFileURL.path
                if normMP != "/" && (normalizedDrivePath == normMP || normalizedDrivePath.hasPrefix(normMP + "/")) {
                    isImagingDrive = true
                }
                if let volPath = resolvedDriveVolumePath, normMP != "/", volPath == normMP {
                    isImagingDrive = true
                }
            }

            var isFileVaultLocked = false
            var encryptedVolumeCount = 0
            let isExternalPhysical = !isInternal && !isBootDisk && !isImagingDrive && !isDiskImage
            var prebootCandidates: [(volID: String, mountPoint: String)] = []

            var mountedVolumes: [MountedVolumeInfo] = []
            for child in candidateChildren {
                guard let volID = child["DeviceIdentifier"] as? String else { continue }
                let mountPoint = (child["MountPoint"] as? String) ?? ""
                let rawVolName = child["VolumeName"] as? String

                if isExternalPhysical, rawVolName == "Preboot" {
                    prebootCandidates.append((volID: volID, mountPoint: mountPoint))
                }

                // Inspect FileVault / encryption lock state for external TDM target volumes
                if isExternalPhysical {
                    let directLock = Self.detectFileVaultLock(inVolumeInfo: child)
                    if directLock.isEncrypted { encryptedVolumeCount += 1 }
                    if directLock.isLocked { isFileVaultLocked = true }

                    // Unmounted APFS volumes (including nameless FileVault-locked volumes) often hide lock state in diskutil info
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

                let inspection = Self.inspectMountedSystemVolume(at: mountPoint)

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

            // Multi-layer Intel TDM Auto-Model Detection for eligible external/TDM disks when mounted volumes did not yield a model
            var hwModelHint: String?
            var hwModelSource: String?
            var hwSerialHint: String?
            let volumeAlreadyFoundModel = mountedVolumes.contains(where: { $0.detectedModelHint != nil })

            if isExternalPhysical && !volumeAlreadyFoundModel {
                // Layer 2: Unencrypted APFS Preboot Board-ID probe (works even when FileVault is locked!)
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

                // Layer 1: Thunderbolt & USB IORegistry hardware bus probe (works on wiped / '?' disks when advertised)
                if hwModelHint == nil {
                    let busHit = IntelTDMModelDetector.inspectHardwareBus(
                        forWholeDisk: wholeID,
                        busProtocol: busProtocol
                    )
                    hwModelHint = busHit.modelIdentifier
                    hwModelSource = busHit.source
                    if hwSerialHint == nil { hwSerialHint = busHit.serialNumber }
                }
            }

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
                    hardwareDetectedSerialHint: hwSerialHint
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

        let isEncrypted = fileVaultBool
            || encryptionBool
            || encStatus.localizedCaseInsensitiveContains("encrypted")
            || encStatus.localizedCaseInsensitiveContains("locked")

        let isLocked = lockedBool
            || apfsLockedBool
            || encStatus.localizedCaseInsensitiveContains("locked")
            || (isEncrypted && mountPoint.isEmpty)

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

    /// Extracts an Intel Mac model identifier (e.g., `MacBookPro16,1`) from any text/plist string,
    /// explicitly excluding Apple Silicon identifiers (`MacBookAir10,1`, `MacBookPro17,1`, `Mac13,*`+, etc.).
    nonisolated static func extractIntelModelIdentifier(from text: String) -> String? {
        let pattern = #"\b(MacBookPro|MacBookAir|MacBook|iMacPro|iMac|Macmini|MacPro)\d+,\d+\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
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

    /// Inspects a Mach-O or Fat/Universal binary header directly in pure Swift (zero external tools,
    /// never triggers macOS Xcode Command Line Tools `/usr/bin/lipo` install popups) to check for an `x86_64` slice.
    nonisolated static func binaryContainsX86_64Slice(atPath path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return false }

        let cpuTypeX86_64: UInt32 = 0x01000007 // CPU_TYPE_X86 | CPU_ARCH_ABI64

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
        case 0xFEEDFACF: // MH_MAGIC_64 (big-endian)
            return readUInt32BE(at: 4) == cpuTypeX86_64
        case 0xCFFAEDFE: // MH_CIGAM_64 (little-endian)
            return readUInt32LE(at: 4) == cpuTypeX86_64
        case 0xCAFEBABE: // FAT_MAGIC (big-endian 32-bit fat_arch, 20 bytes each)
            let nfat = Int(min(readUInt32BE(at: 4), 64))
            for i in 0..<nfat {
                let off = 8 + i * 20
                guard off + 4 <= header.count else { break }
                if readUInt32BE(at: off) == cpuTypeX86_64 { return true }
            }
            return false
        case 0xBEBAFECA: // FAT_CIGAM (little-endian 32-bit fat_arch, 20 bytes each)
            let nfat = Int(min(readUInt32LE(at: 4), 64))
            for i in 0..<nfat {
                let off = 8 + i * 20
                guard off + 4 <= header.count else { break }
                if readUInt32LE(at: off) == cpuTypeX86_64 { return true }
            }
            return false
        case 0xCAFEBABF: // FAT_MAGIC_64 (big-endian 64-bit fat_arch_64, 32 bytes each)
            let nfat = Int(min(readUInt32BE(at: 4), 64))
            for i in 0..<nfat {
                let off = 8 + i * 32
                guard off + 4 <= header.count else { break }
                if readUInt32BE(at: off) == cpuTypeX86_64 { return true }
            }
            return false
        case 0xBFBAFECA: // FAT_CIGAM_64 (little-endian 64-bit fat_arch_64, 32 bytes each)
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
                isOOBEReady: !setupDoneExists,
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
            isOOBEReady: !setupDoneExists,
            hasMDM: hasMDM,
            modelHint: modelHint,
            modelSource: modelSource,
            serialHint: serialHint
        )
    }

    nonisolated static func runSync(_ executable: String, arguments: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            try? outPipe.fileHandleForWriting.close()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            try? outPipe.fileHandleForReading.close()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        } catch {
            return nil
        }
    }
}
