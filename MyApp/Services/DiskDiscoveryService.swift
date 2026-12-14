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
            // Ignore DiskArbitration's initial flood of already-attached disks on startup;
            // ContentView.task already performs the initial full refresh.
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
        // Called on `queue` by DiskArbitration callbacks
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
/// disks, Thunderbolt TDM targets, mounted macOS volumes, and safety locks.
nonisolated struct DiskDiscoveryService: Sendable {
    private static let discoveryQueue = DispatchQueue(
        label: "com.yesrestorebackup.diskdiscovery",
        qos: .userInitiated
    )

    nonisolated func discoverDisks(activeImagingDrivePath: String) async -> [ConnectedDiskInfo] {
        // Run blocking subprocess calls on a dedicated DispatchQueue instead of Swift's
        // cooperative thread pool so disk discovery can never starve actors or CLI execution.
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

        // Preserve full child dictionaries from `diskutil list -plist` so we only inspect mounted volumes
        // instead of spawning `diskutil info` for dozens of unmounted/helper partitions.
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

        // Map APFS synthesized containers back to their physical store whole disks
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

            // Skip synthesized APFS container pseudo-disks at the top level (we attach their volumes to their physical disk)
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

            var mountedVolumes: [MountedVolumeInfo] = []
            for child in candidateChildren {
                guard let volID = child["DeviceIdentifier"] as? String,
                      let mountPoint = child["MountPoint"] as? String,
                      !mountPoint.isEmpty else {
                    continue
                }

                let volName = (child["VolumeName"] as? String) ?? volID
                let fs = (child["Content"] as? String) ?? "APFS"
                let vSize = (child["Size"] as? Int64)
                    ?? Int64((child["Size"] as? NSNumber)?.int64Value ?? 0)

                // Read free space natively via URL resourceValues (instant, zero subprocesses)
                let mountURL = URL(fileURLWithPath: mountPoint)
                let capVals = try? mountURL.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
                let resolvedTotal = vSize > 0 ? vSize : Int64(capVals?.volumeTotalCapacity ?? 0)
                let resolvedFree = Int64(capVals?.volumeAvailableCapacity ?? 0)

                let (osVer, osBuild, isIntelOS) = Self.inspectMountedSystemVolume(at: mountPoint)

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
                        detectedOSVersion: osVer,
                        detectedOSBuild: osBuild,
                        isIntelSystemVolume: isIntelOS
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
                    volumes: mountedVolumes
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

    private nonisolated static func diskInfo(for target: String) -> [String: Any]? {
        guard let data = runSync("/usr/sbin/diskutil", arguments: ["info", "-plist", target]),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return dict
    }

    private nonisolated static func inspectMountedSystemVolume(at mountPoint: String) -> (String?, String?, Bool) {
        let sysVerURL = URL(fileURLWithPath: mountPoint)
            .appendingPathComponent("System/Library/CoreServices/SystemVersion.plist")
        guard let data = try? Data(contentsOf: sysVerURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return (nil, nil, false)
        }
        let version = dict["ProductVersion"] as? String
        let build = dict["ProductBuildVersion"] as? String

        // Verify Intel x86_64 binary presence via native /usr/bin/lipo
        let launchdPath = URL(fileURLWithPath: mountPoint).appendingPathComponent("sbin/launchd").path
        var isIntel = false
        if FileManager.default.fileExists(atPath: launchdPath),
           let outData = runSync("/usr/bin/lipo", arguments: ["-archs", launchdPath]),
           let archs = String(data: outData, encoding: .utf8) {
            isIntel = archs.contains("x86_64")
        }
        return (version, build, isIntel)
    }

    private nonisolated static func runSync(_ executable: String, arguments: [String]) -> Data? {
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
