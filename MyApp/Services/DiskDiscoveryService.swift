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
        let imagingWhole: String? = FileManager.default.fileExists(atPath: activeImagingDrivePath)
            ? (Self.diskInfo(for: activeImagingDrivePath)?["ParentWholeDisk"] as? String)
            : nil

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
            let isInternal = (info["Internal"] as? Bool) ?? false
            let isRemovable = (info["RemovableMediaOrExternalDevice"] as? Bool) ?? !isInternal
            let smartStatus = (info["SMARTStatus"] as? String) ?? "Not Supported"

            let synthIDs = physicalToSynthesized[wholeID] ?? []
            let isBootDisk = (wholeID == rootBootWhole) || synthIDs.contains(where: { $0 == rootBootWhole })
            let isImagingDrive = (wholeID == imagingWhole) || synthIDs.contains(where: { $0 == imagingWhole })

            var candidateChildren: [[String: Any]] = []
            candidateChildren.append(contentsOf: partitionMap[wholeID] ?? [])
            for synthID in synthIDs {
                candidateChildren.append(contentsOf: partitionMap[synthID] ?? [])
            }

            var isFileVaultLocked = false
            var encryptedVolumeCount = 0
            let isExternalPhysical = !isInternal && !isBootDisk && !isImagingDrive && !isDiskImage

            var mountedVolumes: [MountedVolumeInfo] = []
            for child in candidateChildren {
                guard let volID = child["DeviceIdentifier"] as? String else { continue }
                let mountPoint = (child["MountPoint"] as? String) ?? ""

                // Inspect FileVault / encryption lock state for external TDM target volumes
                if isExternalPhysical {
                    let directLock = Self.detectFileVaultLock(inVolumeInfo: child)
                    if directLock.isEncrypted { encryptedVolumeCount += 1 }
                    if directLock.isLocked { isFileVaultLocked = true }

                    // Unmounted APFS volumes on external TDM drives often hide FileVault lock in diskutil info
                    if mountPoint.isEmpty,
                       let volName = child["VolumeName"] as? String,
                       !["Preboot", "Recovery", "VM", "Update"].contains(volName),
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

                let volName = (child["VolumeName"] as? String) ?? volID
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
                        detectedSerialHint: inspection.serialHint
                    )
                )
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
                    encryptedVolumeCount: encryptedVolumeCount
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
            return lhs.deviceIdentifier < rhs.deviceIdentifier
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
        let stripped = identifier.replacingOccurrences(of: "/dev/", with: "")
        if let sRange = stripped.range(of: "s", options: .backwards),
           stripped.hasPrefix("disk") {
            let prefix = String(stripped[..<sRange.lowerBound])
            if prefix.count > 4 {
                return prefix
            }
        }
        return stripped
    }

    /// Extracts an Intel Mac model identifier (e.g., `MacBookPro16,1`) from any text/plist string.
    nonisolated static func extractIntelModelIdentifier(from text: String) -> String? {
        let pattern = #"\b(MacBookPro|MacBookAir|MacBook|iMacPro|iMac|Macmini|MacPro)\d+,\d+\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else {
            return nil
        }
        return String(text[range])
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

        var modelHint: String?
        var serialHint: String?
        for root in dataRoots {
            let profilerPath = "\(root)/Library/Preferences/SystemConfiguration/com.apple.SystemProfiler.plist"
            if let data = try? Data(contentsOf: URL(fileURLWithPath: profilerPath)),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                let dumped = String(describing: plist)
                if modelHint == nil {
                    modelHint = extractIntelModelIdentifier(from: dumped)
                }
            }
            let activationPlist = "\(root)/private/var/db/ConfigurationProfiles/Settings/.cloudConfigRecordFound"
            if serialHint == nil,
               let data = try? Data(contentsOf: URL(fileURLWithPath: activationPlist)),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let sn = plist["SerialNumber"] as? String, !sn.isEmpty {
                serialHint = sn
            }
        }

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
                serialHint: serialHint
            )
        }
        let version = dict["ProductVersion"] as? String
        let build = dict["ProductBuildVersion"] as? String

        let launchdPath = mountURL.appendingPathComponent("sbin/launchd").path
        var isIntel = false
        if fm.fileExists(atPath: launchdPath),
           let outData = runSync("/usr/bin/lipo", arguments: ["-archs", launchdPath]),
           let archs = String(data: outData, encoding: .utf8) {
            isIntel = archs.contains("x86_64")
        }

        return VolumeInspectionResult(
            osVersion: version,
            osBuild: build,
            isIntel: isIntel,
            isOOBEReady: !setupDoneExists,
            hasMDM: hasMDM,
            modelHint: modelHint,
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

/// Detects Apple Macs connected over the USB-C DFU / Recovery port using native `ioreg`
/// and optional Apple Configurator `cfgutil` (zero hard external dependencies).
nonisolated struct USBDFUDeviceService: Sendable {
    private static let dfuQueue = DispatchQueue(
        label: "com.yesrestorebackup.usbdfu",
        qos: .userInitiated
    )

    nonisolated static var cfgutilPath: String? {
        let candidates = [
            "/Applications/Apple Configurator.app/Contents/MacOS/cfgutil",
            "/Applications/Apple Configurator 2.app/Contents/MacOS/cfgutil",
            "/usr/local/bin/cfgutil"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated static var isCfgutilInstalled: Bool {
        cfgutilPath != nil
    }

    nonisolated func scanDFUDevices() async -> [USBDFUDeviceInfo] {
        await withCheckedContinuation { continuation in
            Self.dfuQueue.async {
                let hasCfgutil = Self.isCfgutilInstalled
                var discovered: [USBDFUDeviceInfo] = []

                // 1. Query Apple Configurator cfgutil if present (authoritative ECID & device type)
                if let cfgPath = Self.cfgutilPath,
                   let data = DiskDiscoveryService.runSync(cfgPath, arguments: ["list", "--format", "JSON"]),
                   let parsed = Self.parseCfgutilJSON(data) {
                    discovered.append(contentsOf: parsed)
                }

                // 2. Always scan native IORegistry IOUSB tree (works even without Apple Configurator)
                if let ioData = DiskDiscoveryService.runSync("/usr/sbin/ioreg", arguments: ["-p", "IOUSB", "-l", "-w", "0"]),
                   let ioText = String(data: ioData, encoding: .utf8) {
                    let ioDevices = Self.parseIORegUSBOutput(ioText, cfgutilAvailable: hasCfgutil)
                    for dev in ioDevices {
                        let alreadySeen = discovered.contains { existing in
                            if let e1 = existing.ecid, let e2 = dev.ecid, !e1.isEmpty, e1.caseInsensitiveCompare(e2) == .orderedSame {
                                return true
                            }
                            return existing.locationID == dev.locationID
                        }
                        if !alreadySeen {
                            discovered.append(dev)
                        }
                    }
                }

                continuation.resume(returning: discovered)
            }
        }
    }

    /// Parses `cfgutil list --format JSON` output (exposed for unit testing).
    nonisolated static func parseCfgutilJSON(_ data: Data) -> [USBDFUDeviceInfo]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = root["Output"] as? [String: Any] else {
            return nil
        }

        var devices: [USBDFUDeviceInfo] = []
        for (ecidKey, rawValue) in output {
            guard let info = rawValue as? [String: Any] else { continue }
            let ecid = (info["ECID"] as? String) ?? ecidKey
            let typeName = (info["Type"] as? String) ?? "Apple USB-C Mac"
            let locID: String
            if let locNum = info["locationID"] as? NSNumber {
                locID = String(format: "0x%08x", locNum.uint32Value)
            } else if let locStr = info["locationID"] as? String {
                locID = locStr
            } else {
                locID = ecid
            }

            let mode: USBDFUDeviceMode
            let lowerType = typeName.lowercased()
            if lowerType.contains("dfu") {
                mode = .dfu
            } else if lowerType.contains("recovery") || lowerType.contains("iboot") {
                mode = .recovery
            } else {
                mode = .dfu
            }

            devices.append(
                USBDFUDeviceInfo(
                    id: ecid,
                    ecid: ecid,
                    productName: typeName,
                    productIDHex: mode == .recovery ? "0x1281" : "0x1227",
                    locationID: locID,
                    mode: mode,
                    canUseCfgutil: true
                )
            )
        }
        return devices.sorted { $0.id < $1.id }
    }

    /// Parses `ioreg -p IOUSB -l -w 0` text for external Apple DFU (`0x1227`), Recovery (`0x1281`),
    /// and external T2 Bridge (`0x1881`) devices while ignoring the host's built-in internal T2 controller.
    nonisolated static func parseIORegUSBOutput(_ text: String, cfgutilAvailable: Bool) -> [USBDFUDeviceInfo] {
        var devices: [USBDFUDeviceInfo] = []
        let blocks = text.components(separatedBy: "+-o ")

        for block in blocks {
            // Apple Vendor ID = 0x05AC (1452)
            guard block.contains("\"idVendor\" = 1452") else { continue }

            let productID = extractIntField("idProduct", in: block) ?? 0
            // 0x1227 (4647) = DFU, 0x1281 (4737) = Recovery/iBoot, 0x1881 (6273) = External T2 Bridge DFU/Recovery
            let mode: USBDFUDeviceMode
            switch productID {
            case 0x1227:
                mode = .dfu
            case 0x1281:
                mode = .recovery
            case 0x1881:
                mode = .bridgeOS
            default:
                continue
            }

            let productName = extractStringField("USB Product Name", in: block)
                ?? (mode == .dfu ? "Apple Mobile Device (DFU Mode)" : "Apple Recovery Device")
            let serialStr = extractStringField("USB Serial Number", in: block) ?? ""
            let ecid = extractECID(from: serialStr)
            let locNum = extractIntField("locationID", in: block) ?? 0
            let locationHex = String(format: "0x%08x", UInt32(truncatingIfNeeded: locNum))
            let pidHex = String(format: "0x%04x", productID)
            let id = ecid ?? "\(pidHex)-\(locationHex)"

            devices.append(
                USBDFUDeviceInfo(
                    id: id,
                    ecid: ecid,
                    productName: productName,
                    productIDHex: pidHex,
                    locationID: locationHex,
                    mode: mode,
                    canUseCfgutil: cfgutilAvailable
                )
            )
        }
        return devices
    }

    private nonisolated static func extractIntField(_ key: String, in block: String) -> Int? {
        let pattern = "\"\(key)\"\\s*=\\s*(\\d+)"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: block, range: NSRange(block.startIndex..., in: block)),
              let range = Range(match.range(at: 1), in: block) else {
            return nil
        }
        return Int(block[range])
    }

    private nonisolated static func extractStringField(_ key: String, in block: String) -> String? {
        let pattern = "\"\(key)\"\\s*=\\s*\"([^\"]+)\""
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: block, range: NSRange(block.startIndex..., in: block)),
              let range = Range(match.range(at: 1), in: block) else {
            return nil
        }
        return String(block[range])
    }

    private nonisolated static func extractECID(from serial: String) -> String? {
        let pattern = #"ECID:([0-9A-Fa-f]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: serial, range: NSRange(serial.startIndex..., in: serial)),
              let range = Range(match.range(at: 1), in: serial) else {
            return nil
        }
        return "0x" + String(serial[range]).uppercased()
    }
}
