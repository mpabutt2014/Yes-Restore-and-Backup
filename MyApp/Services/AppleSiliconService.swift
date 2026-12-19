//
//  AppleSiliconService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import CryptoKit
import Darwin
import Foundation
import os

nonisolated final class AppleSiliconProcessRegistry: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var processes: [UUID: Process] = [:]

    func register(_ process: Process, for id: UUID) {
        lock.withLock { processes[id] = process }
    }

    func unregister(for id: UUID) {
        _ = lock.withLock { processes.removeValue(forKey: id) }
    }

    func cancel(id: UUID) -> Bool {
        let proc: Process? = lock.withLock { processes[id] }
        guard let proc, proc.isRunning else { return false }
        proc.terminate()
        return true
    }

    func cancelAll() {
        let active: [Process] = lock.withLock { Array(processes.values) }
        for proc in active where proc.isRunning {
            proc.terminate()
        }
    }
}

nonisolated struct AppleSiliconService: Sendable {
    static let officialIPSWFeedURL = "https://mesu.apple.com/assets/macos/com_apple_macOSIPSW/com_apple_macOSIPSW.xml"
    static let appleTSSCheckURL = "https://gs.apple.com/"
    static let appleConfiguratorAppStoreURL = "macappstore://apps.apple.com/app/id1037126344"

    let processRegistry = AppleSiliconProcessRegistry()

    // MARK: - Catalog Loader

    nonisolated func loadCatalog() -> [AppleSiliconMacModel] {
        let candidateURLs: [URL] = [
            Bundle.main.url(forResource: "apple_silicon_models", withExtension: "json"),
            Bundle.main.url(forResource: "apple_silicon_models", withExtension: "json", subdirectory: "Resources")
        ].compactMap { $0 }

        for url in candidateURLs {
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode(AppleSiliconModelCatalogFile.self, from: data),
               !decoded.models.isEmpty {
                return decoded.models
            }
        }
        return Self.fallbackCatalog
    }

    // MARK: - Host Environment, cfgutil & Native VDM Helper Detection

    nonisolated static func isAppleSiliconHost() -> Bool {
        var arm64: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &arm64, &size, nil, 0) == 0 && arm64 == 1 {
            return true
        }
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// Returns the real immediately usable free space on the Host boot SSD (without letting
    /// macOS APFS purgeable snapshots mask a nearly-full internal drive during 20–24 GB IPSW restores).
    nonisolated static func hostBootVolumeFreeBytes() -> Int64 {
        let rootURL = URL(fileURLWithPath: "/")
        let values = try? rootURL.resourceValues(forKeys: [
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ])
        let standard = Int64(values?.volumeAvailableCapacity ?? 0)
        let important = values?.volumeAvailableCapacityForImportantUsage ?? 0
        if standard > 0 && important > 0 {
            return min(standard, important)
        }
        if standard > 0 {
            return standard
        }
        if important > 0 {
            return important
        }
        return 0
    }

    nonisolated static func configuratorFirmwareCacheDirectoryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/K36BKF7T3D.group.com.apple.configurator/Library/Caches/Firmware", isDirectory: true)
    }

    nonisolated static func inspectConfiguratorFirmwareCache(at directoryURL: URL? = nil) -> ConfiguratorFirmwareCacheInfo {
        let dir = directoryURL ?? configuratorFirmwareCacheDirectoryURL()
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ConfiguratorFirmwareCacheInfo(
                directoryPath: dir.path,
                totalBytes: 0,
                macIPSWCount: 0,
                otherFileCount: 0
            )
        }

        var totalBytes: Int64 = 0
        var macCount = 0
        var otherCount = 0

        for url in items {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let size = Int64(values?.fileSize ?? 0)
            totalBytes += max(0, size)
            let name = url.lastPathComponent
            if name.hasPrefix("UniversalMac_") && url.pathExtension.lowercased() == "ipsw" {
                macCount += 1
            } else {
                otherCount += 1
            }
        }

        return ConfiguratorFirmwareCacheInfo(
            directoryPath: dir.path,
            totalBytes: totalBytes,
            macIPSWCount: macCount,
            otherFileCount: otherCount
        )
    }

    nonisolated func moveConfiguratorMacIPSWsToDrive(
        drivePath: String,
        cacheDirectoryURL: URL? = nil
    ) async -> (movedCount: Int, freedBytes: Int64, message: String) {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let cacheDir = cacheDirectoryURL ?? Self.configuratorFirmwareCacheDirectoryURL()
            let destDir = Self.ipswDirectoryURL(forDrive: drivePath)

            guard let items = try? fm.contentsOfDirectory(
                at: cacheDir,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                return (0, 0, "Apple Configurator Firmware cache is empty or inaccessible.")
            }

            let macIPSWs = items.filter {
                $0.lastPathComponent.hasPrefix("UniversalMac_") && $0.pathExtension.lowercased() == "ipsw"
            }
            guard !macIPSWs.isEmpty else {
                return (0, 0, "No cached UniversalMac_*.ipsw files found in Apple Configurator cache.")
            }

            do {
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            } catch {
                return (0, 0, "Cannot create \(destDir.path): \(error.localizedDescription)")
            }

            var movedCount = 0
            var freedBytes: Int64 = 0

            for srcURL in macIPSWs {
                let size = Int64((try? srcURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                let dstURL = destDir.appendingPathComponent(srcURL.lastPathComponent)
                do {
                    if fm.fileExists(atPath: dstURL.path) {
                        // Already present on imaging drive; safely remove duplicate Host cache copy
                        try fm.removeItem(at: srcURL)
                        movedCount += 1
                        freedBytes += max(0, size)
                    } else {
                        try fm.copyItem(at: srcURL, to: dstURL)
                        try fm.removeItem(at: srcURL)
                        movedCount += 1
                        freedBytes += max(0, size)
                    }
                } catch {
                    return (
                        movedCount,
                        freedBytes,
                        "Failed moving \(srcURL.lastPathComponent) to \(destDir.path): \(error.localizedDescription)"
                    )
                }
            }

            let freedStr = ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .file)
            return (
                movedCount,
                freedBytes,
                "Moved \(movedCount) Mac IPSW\(movedCount == 1 ? "" : "s") to \(destDir.path) and freed \(freedStr) on Host SSD."
            )
        }.value
    }

    nonisolated func clearConfiguratorFirmwareCache(
        cacheDirectoryURL: URL? = nil
    ) async -> (removedCount: Int, freedBytes: Int64, message: String) {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let cacheDir = cacheDirectoryURL ?? Self.configuratorFirmwareCacheDirectoryURL()
            guard let items = try? fm.contentsOfDirectory(
                at: cacheDir,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                return (0, 0, "Apple Configurator Firmware cache is already empty.")
            }

            var removed = 0
            var freed: Int64 = 0
            for url in items {
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                let ext = url.pathExtension.lowercased()
                guard ext == "ipsw" || ext == "part" || ext == "tmp" || ext == "dmg" else { continue }
                let size = Int64(values?.fileSize ?? 0)
                if (try? fm.removeItem(at: url)) != nil {
                    removed += 1
                    freed += max(0, size)
                }
            }

            if removed == 0 {
                return (0, 0, "No cached firmware files to remove.")
            }
            let freedStr = ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)
            return (removed, freed, "Cleared \(removed) cached firmware file\(removed == 1 ? "" : "s") and freed \(freedStr) on Host SSD.")
        }.value
    }

    nonisolated static func findVDMHelperPath() -> String? {
        let fm = FileManager.default
        let bundleCandidates: [URL?] = [
            Bundle.main.url(forResource: "yes-vdm-helper", withExtension: nil),
            Bundle.main.url(forResource: "yes-vdm-helper", withExtension: nil, subdirectory: "Resources"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/yes-vdm-helper"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/yes-vdm-helper"),
            Bundle(for: AppController.self).url(forResource: "yes-vdm-helper", withExtension: nil)
        ]
        for url in bundleCandidates.compactMap({ $0 }) {
            if fm.isExecutableFile(atPath: url.path) {
                return url.path
            }
        }
        return nil
    }

    nonisolated static func findCfgutilPath() -> String? {
        let fm = FileManager.default
        let candidates = [
            "/Applications/Apple Configurator.app/Contents/MacOS/cfgutil",
            "/usr/local/bin/cfgutil",
            "/opt/homebrew/bin/cfgutil"
        ]
        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    nonisolated func checkReadiness() async -> AppleSiliconReadinessStatus {
        let cfgPath = Self.findCfgutilPath()
        let vdmPath = Self.findVDMHelperPath()
        let isArmHost = Self.isAppleSiliconHost()
        let hostFree = Self.hostBootVolumeFreeBytes()
        let cacheInfo = Self.inspectConfiguratorFirmwareCache()
        let appRunning = await MainActor.run { Self.isAppleConfiguratorGUIRunning() }

        async let versionTask: String? = {
            guard let cfgPath else { return nil }
            return await Self.queryCfgutilVersion(path: cfgPath)
        }()
        async let tssTask = Self.checkAppleTSSReachability()
        async let usbTask = Self.scanNativeUSBDFUCounts()

        let (version, tss, usb) = await (versionTask, tssTask, usbTask)
        return AppleSiliconReadinessStatus(
            cfgutilPath: cfgPath,
            cfgutilVersion: version,
            appleConfiguratorAppRunning: appRunning,
            tssReachable: tss.reachable,
            tssStatusDetail: tss.detail,
            nativeUSBDFUCount: usb.dfu,
            nativeUSBRecoveryCount: usb.recovery,
            hostFreeSpaceBytes: hostFree,
            isAppleSiliconHost: isArmHost,
            vdmHelperPath: vdmPath,
            configuratorCache: cacheInfo
        )
    }

    @MainActor
    static func isAppleConfiguratorGUIRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            if let bid = app.bundleIdentifier?.lowercased(),
               bid.contains("com.apple.configurator") {
                return true
            }
            if let name = app.localizedName?.lowercased(),
               name.contains("apple configurator") {
                return true
            }
            return false
        }
    }

    @MainActor
    static func quitAppleConfiguratorGUI() -> Bool {
        var terminated = false
        for app in NSWorkspace.shared.runningApplications {
            let isMatch = (app.bundleIdentifier?.lowercased().contains("com.apple.configurator") == true)
                || (app.localizedName?.lowercased().contains("apple configurator") == true)
            if isMatch {
                if app.terminate() {
                    terminated = true
                }
            }
        }
        return terminated
    }

    nonisolated private static func queryCfgutilVersion(path: String) async -> String? {
        await Task.detached(priority: .utility) {
            let output = Self.runSyncCommand(executable: path, arguments: ["help"], timeout: 5)
            let combined = output.stdout + "\n" + output.stderr
            for line in combined.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.lowercased().hasPrefix("cfgutil ") {
                    return trimmed
                }
            }
            return nil
        }.value
    }

    nonisolated private static func checkAppleTSSReachability() async -> (reachable: Bool, detail: String) {
        guard let url = URL(string: appleTSSCheckURL) else {
            return (false, "Invalid Apple TSS URL")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 5)
        request.httpMethod = "HEAD"
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                return (true, "Apple TSS signing server reachable (HTTP \(http.statusCode))")
            }
            return (true, "Apple TSS signing server reachable")
        } catch {
            return (false, "Host offline or gs.apple.com blocked (\(error.localizedDescription))")
        }
    }

    nonisolated static func scanNativeUSBDFUCounts() async -> (dfu: Int, recovery: Int) {
        await Task.detached(priority: .utility) {
            let out = Self.runSyncCommand(
                executable: "/usr/sbin/system_profiler",
                arguments: ["SPUSBDataType", "-json"],
                timeout: 8
            )
            guard out.exitCode == 0, let data = out.stdout.data(using: .utf8) else {
                return (0, 0)
            }
            return Self.parseNativeUSBDFUCounts(fromJSONData: data)
        }.value
    }

    nonisolated static func parseNativeUSBDFUCounts(fromJSONData data: Data) -> (dfu: Int, recovery: Int) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let buses = root["SPUSBDataType"] as? [[String: Any]] else {
            return (0, 0)
        }
        var dfu = 0
        var recovery = 0

        func walk(_ items: [[String: Any]]) {
            for item in items {
                let vendor = (item["vendor_id"] as? String ?? "").lowercased()
                let product = (item["product_id"] as? String ?? "").lowercased()
                let name = (item["_name"] as? String ?? "").lowercased()
                let serialNum = (item["serial_num"] as? String ?? "").lowercased()
                let isAppleVendor = vendor.contains("0x05ac") || vendor.contains("apple")
                // Exclude Intel T2 (CPID:8012) so T2 DFU Macs do not trigger M-Series DFU banners
                let isIntelT2 = serialNum.contains("cpid:8012") || name.contains("ibridge")

                if isAppleVendor && !isIntelT2 {
                    if product.contains("0x1227") || name.contains("dfu") {
                        dfu += 1
                    } else if product.contains("0x1281") || name.contains("recovery") {
                        recovery += 1
                    }
                }
                if let nested = item["_items"] as? [[String: Any]] {
                    walk(nested)
                }
            }
        }

        walk(buses)
        return (dfu, recovery)
    }

    // MARK: - Built-In Native USB-PD VDM DFU & Restart Engine (yes-vdm-helper)

    nonisolated func listHostUSBPorts() async -> HostVDMPortInventory {
        let isArm = Self.isAppleSiliconHost()
        guard let helperPath = Self.findVDMHelperPath() else {
            return HostVDMPortInventory(isAppleSiliconHost: isArm, hostBoard: "", ports: [])
        }
        return await Task.detached(priority: .utility) {
            let out = Self.runSyncCommand(executable: helperPath, arguments: ["list"], timeout: 6)
            if out.exitCode == 0,
               let parsed = Self.parseHostPortsJSON(out.rawStdoutData) {
                return parsed
            }
            return HostVDMPortInventory(isAppleSiliconHost: isArm, hostBoard: "", ports: [])
        }.value
    }

    nonisolated static func parseHostPortsJSON(_ data: Data) -> HostVDMPortInventory? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let isArm = parseBoolJSONValue(root["isAppleSiliconHost"]) ?? false
        let board = stringifyJSONValue(root["hostBoard"]) ?? ""
        var parsedPorts: [AppleSiliconHostPortInfo] = []

        if let rawPorts = root["ports"] as? [[String: Any]] {
            for item in rawPorts {
                guard let ridNum = item["rid"] as? NSNumber else { continue }
                let rid = ridNum.intValue
                let ioClass = stringifyJSONValue(item["ioClass"]) ?? "AppleHPM"
                let address = (item["address"] as? NSNumber)?.intValue ?? -1
                let connected = parseBoolJSONValue(item["connected"]) ?? false
                let desc = stringifyJSONValue(item["description"]) ?? ""
                parsedPorts.append(
                    AppleSiliconHostPortInfo(
                        rid: rid,
                        ioClass: ioClass,
                        address: address,
                        isConnected: connected,
                        portDescription: desc
                    )
                )
            }
        }

        parsedPorts.sort { $0.rid < $1.rid }
        return HostVDMPortInventory(isAppleSiliconHost: isArm, hostBoard: board, ports: parsedPorts)
    }

    nonisolated func runVDMAction(_ action: VDMActionKind, rid: Int) async -> (success: Bool, output: String) {
        guard Self.isAppleSiliconHost() else {
            return (
                false,
                "1-Click VDM DFU/Restart requires an Apple Silicon (M1–M4) Host Mac. On Intel Hosts, use the Interactive 10-Second Keyboard Countdown below."
            )
        }
        guard let helperPath = Self.findVDMHelperPath() else {
            return (
                false,
                "Bundled yes-vdm-helper binary not found inside app bundle. Rebuild the app or use the Interactive 10-Second Keyboard Countdown."
            )
        }
        let clampedRID = max(0, min(32, rid))
        let res: SyncCommandOutput
        if ZeroPromptAuthService.isActive() {
            let zp = await Task.detached(priority: .userInitiated) {
                ZeroPromptAuthService.runWhitelisted(
                    mode: "--vdm",
                    arguments: [helperPath, action.rawValue, "--rid", "\(clampedRID)"]
                )
            }.value
            res = SyncCommandOutput(exitCode: zp.exitCode, stdout: zp.output, stderr: "", rawStdoutData: Data(zp.output.utf8))
        } else {
            let shellCmd = "\(Self.shellQuote(helperPath)) \(action.rawValue) --rid \(clampedRID)"
            res = await Self.runPrivilegedShellCommand(
                shellCmd,
                prompt: "Yes Restore & Backup needs administrator permission to send Apple USB-PD \(action == .enterDFU ? "DFU" : "Restart") signal over USB-C Port RID \(clampedRID)."
            )
        }
        let combined = [res.stdout, res.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        if res.exitCode == 0 {
            return (true, combined.isEmpty ? "\(action.displayTitle) signal transmitted cleanly on RID \(clampedRID)." : combined)
        }
        if combined.localizedCaseInsensitiveContains("user canceled") || combined.contains("-128") {
            return (false, "Administrator prompt canceled.")
        }
        return (false, combined.isEmpty ? "\(action.displayTitle) failed (exit \(res.exitCode))." : combined)
    }

    // MARK: - Strict M-Series-Only Device Scanner (cfgutil)

    nonisolated func scanConnectedMSeriesDevices(catalog: [AppleSiliconMacModel]) async -> AppleSiliconScanResult {
        let nativeCounts = await Self.scanNativeUSBDFUCounts()
        guard let cfgPath = Self.findCfgutilPath() else {
            return AppleSiliconScanResult(
                devices: [],
                ignoredNonMSeriesCount: 0,
                nativeUSBDFUCount: nativeCounts.dfu,
                nativeUSBRecoveryCount: nativeCounts.recovery,
                errorMessage: "Apple Configurator (cfgutil) is not installed on this Host Mac."
            )
        }

        return await Task.detached(priority: .userInitiated) {
            let listRes = Self.runSyncCommand(
                executable: cfgPath,
                arguments: ["--format", "JSON", "list"],
                timeout: 12
            )
            guard listRes.exitCode == 0 else {
                let err = listRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return AppleSiliconScanResult(
                    devices: [],
                    ignoredNonMSeriesCount: 0,
                    nativeUSBDFUCount: nativeCounts.dfu,
                    nativeUSBRecoveryCount: nativeCounts.recovery,
                    errorMessage: err.isEmpty ? "cfgutil list exited with code \(listRes.exitCode)" : err
                )
            }

            let rawEntries = Self.parseCfgutilListJSON(listRes.stdout)
            let catalogByID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.modelIdentifier, $0) })
            let catalogIDs = Set(catalogByID.keys)

            var devices: [AppleSiliconDevice] = []
            var ignoredCount = 0

            for entry in rawEntries {
                var deviceType = entry.deviceType
                var deviceClass = entry.deviceClass
                var bootedState = entry.bootedState
                var locationID = entry.locationID
                var name = entry.name
                var serial = entry.serialNumber
                var firmware = entry.firmwareVersion
                var build = entry.buildVersion
                var isRestorable = entry.isRestorable

                // Query rich properties per ECID (global flags MUST precede `get`)
                let getRes = Self.runSyncCommand(
                    executable: cfgPath,
                    arguments: [
                        "--format", "JSON",
                        "--ecid", entry.ecid,
                        "get",
                        "deviceType", "deviceClass", "bootedState",
                        "locationID", "name", "serialNumber",
                        "firmwareVersion", "buildVersion", "isRestorable"
                    ],
                    timeout: 8
                )
                if getRes.exitCode == 0, let props = Self.parseCfgutilGetJSON(getRes.stdout, ecid: entry.ecid) {
                    if let v = props["deviceType"], !v.isEmpty { deviceType = v }
                    if let v = props["deviceClass"], !v.isEmpty { deviceClass = v }
                    if let v = props["bootedState"], !v.isEmpty { bootedState = v }
                    if let v = props["locationID"], !v.isEmpty { locationID = v }
                    if let v = props["name"], !v.isEmpty { name = v }
                    if let v = props["serialNumber"], !v.isEmpty { serial = v }
                    if let v = props["firmwareVersion"], !v.isEmpty { firmware = v }
                    if let v = props["buildVersion"], !v.isEmpty { build = v }
                    if let v = props["isRestorable"], !v.isEmpty {
                        isRestorable = (v.lowercased() == "true" || v == "1" || v.lowercased() == "yes")
                    }
                }

                // HOST MACBOOK PROTECTION — never list this Host MacBook itself
                if HostMachineProtection.isHostSerial(serial) {
                    ignoredCount += 1
                    continue
                }

                // STRICT M-SERIES FILTER — block iPhones, iPads, Watches, TVs, Intel T2 (iBridge)
                guard AppleSiliconDevice.isAllowedAppleSiliconMac(
                    deviceType: deviceType,
                    deviceClass: deviceClass,
                    catalogModelIDs: catalogIDs
                ) else {
                    ignoredCount += 1
                    continue
                }

                let matched = catalogByID[deviceType]
                devices.append(
                    AppleSiliconDevice(
                        ecid: entry.ecid,
                        deviceType: deviceType,
                        deviceClass: deviceClass,
                        locationID: locationID,
                        bootState: AppleSiliconBootState.parse(bootedState),
                        rawBootedState: bootedState,
                        name: name,
                        serialNumber: serial,
                        firmwareVersion: firmware,
                        buildVersion: build,
                        isRestorable: isRestorable,
                        matchedModel: matched
                    )
                )
            }

            devices.sort { $0.ecid < $1.ecid }
            return AppleSiliconScanResult(
                devices: devices,
                ignoredNonMSeriesCount: ignoredCount,
                nativeUSBDFUCount: nativeCounts.dfu,
                nativeUSBRecoveryCount: nativeCounts.recovery,
                errorMessage: nil
            )
        }.value
    }

    nonisolated struct RawCfgutilListEntry: Sendable {
        let ecid: String
        let deviceType: String
        let deviceClass: String
        let bootedState: String
        let locationID: String
        let name: String
        let serialNumber: String
        let firmwareVersion: String
        let buildVersion: String
        let isRestorable: Bool
    }

    nonisolated static func parseCfgutilListJSON(_ jsonText: String) -> [RawCfgutilListEntry] {
        guard let data = jsonText.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        var entries: [RawCfgutilListEntry] = []

        if let outputMap = root["Output"] as? [String: Any] {
            for (ecidKey, rawVal) in outputMap {
                guard let dict = rawVal as? [String: Any] else { continue }
                let ecid = stringifyJSONValue(dict["ECID"]) ?? ecidKey
                guard !ecid.isEmpty else { continue }
                entries.append(
                    RawCfgutilListEntry(
                        ecid: ecid,
                        deviceType: stringifyJSONValue(dict["Type"] ?? dict["deviceType"]) ?? "",
                        deviceClass: stringifyJSONValue(dict["deviceClass"]) ?? "",
                        bootedState: stringifyJSONValue(dict["bootedState"] ?? dict["State"]) ?? "",
                        locationID: stringifyJSONValue(dict["locationID"]) ?? "",
                        name: stringifyJSONValue(dict["Name"] ?? dict["name"]) ?? "",
                        serialNumber: stringifyJSONValue(dict["serialNumber"]) ?? "",
                        firmwareVersion: stringifyJSONValue(dict["firmwareVersion"]) ?? "",
                        buildVersion: stringifyJSONValue(dict["buildVersion"]) ?? "",
                        isRestorable: parseBoolJSONValue(dict["isRestorable"]) ?? true
                    )
                )
            }
        }

        if entries.isEmpty, let ecids = root["Devices"] as? [String] {
            for ecid in ecids where !ecid.isEmpty {
                entries.append(
                    RawCfgutilListEntry(
                        ecid: ecid,
                        deviceType: "",
                        deviceClass: "",
                        bootedState: "",
                        locationID: "",
                        name: "",
                        serialNumber: "",
                        firmwareVersion: "",
                        buildVersion: "",
                        isRestorable: true
                    )
                )
            }
        }

        return entries
    }

    nonisolated static func parseCfgutilGetJSON(_ jsonText: String, ecid: String) -> [String: String]? {
        guard let data = jsonText.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let outputMap = root["Output"] as? [String: Any] else {
            return nil
        }

        let deviceDict: [String: Any]?
        if let exact = outputMap[ecid] as? [String: Any] {
            deviceDict = exact
        } else {
            deviceDict = outputMap.values.compactMap { $0 as? [String: Any] }.first
        }

        guard let deviceDict else { return nil }
        var result: [String: String] = [:]
        for (k, v) in deviceDict {
            if let s = stringifyJSONValue(v) {
                result[k] = s
            }
        }
        return result
    }

    nonisolated private static func stringifyJSONValue(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let s = value as? String { return s }
        if let b = value as? Bool { return b ? "true" : "false" }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return n.boolValue ? "true" : "false"
            }
            return n.stringValue
        }
        return nil
    }

    nonisolated private static func parseBoolJSONValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return n.boolValue
            }
            return n.intValue != 0
        }
        if let s = value as? String {
            let lower = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower == "true" || lower == "yes" || lower == "1" { return true }
            if lower == "false" || lower == "no" || lower == "0" { return false }
        }
        return nil
    }

    // MARK: - Local /Volumes/<drive>/ipsw/ Library & BuildManifest.plist Inspector

    nonisolated static func ipswDirectoryURL(forDrive drivePath: String) -> URL {
        URL(fileURLWithPath: drivePath).appendingPathComponent("ipsw", isDirectory: true)
    }

    nonisolated func scanLocalIPSWLibrary(drivePath: String) async -> [IPSWImageInfo] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let dir = Self.ipswDirectoryURL(forDrive: drivePath)
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }

            let ipswURLs = urls.filter { $0.pathExtension.lowercased() == "ipsw" }
            var results: [IPSWImageInfo] = []

            for url in ipswURLs {
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = Int64(values?.fileSize ?? 0)
                let modified = values?.contentModificationDate
                let manifest = Self.inspectIPSWBuildManifest(at: url)
                results.append(
                    IPSWImageInfo(
                        id: url.path,
                        fileURL: url,
                        fileName: url.lastPathComponent,
                        sizeBytes: size,
                        modifiedDate: modified,
                        productVersion: manifest?.productVersion,
                        buildVersion: manifest?.buildVersion,
                        supportedProductTypes: manifest?.supportedProductTypes ?? [],
                        isValidManifest: manifest != nil
                    )
                )
            }

            results.sort { lhs, rhs in
                let lv = lhs.productVersion ?? ""
                let rv = rhs.productVersion ?? ""
                if lv != rv {
                    return lv.compare(rv, options: .numeric) == .orderedDescending
                }
                return lhs.fileName.localizedCaseInsensitiveCompare(rhs.fileName) == .orderedAscending
            }
            return results
        }.value
    }

    nonisolated struct IPSWManifestSummary: Sendable {
        let productVersion: String
        let buildVersion: String
        let supportedProductTypes: [String]
    }

    private nonisolated static let manifestCache = OSAllocatedUnfairLock(initialState: [String: IPSWManifestSummary]())

    nonisolated static func inspectIPSWBuildManifest(at ipswURL: URL) -> IPSWManifestSummary? {
        let vals = try? ipswURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = vals?.fileSize ?? 0
        let mtime = Int64(vals?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        let cacheKey = "\(ipswURL.standardizedFileURL.path)|\(size)|\(mtime)"
        if size > 0, let cached = manifestCache.withLock({ $0[cacheKey] }) {
            return cached
        }
        let res = runSyncCommand(
            executable: "/usr/bin/unzip",
            arguments: ["-p", ipswURL.path, "BuildManifest.plist"],
            timeout: 12
        )
        guard res.exitCode == 0, !res.rawStdoutData.isEmpty,
              let parsed = parseBuildManifestPlistData(res.rawStdoutData) else {
            return nil
        }
        if size > 0 {
            manifestCache.withLock { cache in
                if cache.count > 64 { cache.removeAll() }
                cache[cacheKey] = parsed
            }
        }
        return parsed
    }

    nonisolated static func parseBuildManifestPlistData(_ data: Data) -> IPSWManifestSummary? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        let version = (plist["ProductVersion"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let build = (plist["ProductBuildVersion"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let supported = (plist["SupportedProductTypes"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !version.isEmpty || !build.isEmpty || !supported.isEmpty else {
            return nil
        }
        return IPSWManifestSummary(
            productVersion: version,
            buildVersion: build,
            supportedProductTypes: supported
        )
    }

    nonisolated func importLocalIPSW(from sourceURL: URL, toDrive drivePath: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard sourceURL.pathExtension.lowercased() == "ipsw" else {
                throw NSError(domain: "AppleSiliconService", code: 10, userInfo: [
                    NSLocalizedDescriptionKey: "Only .ipsw restore image files can be imported into the M-Series IPSW library."
                ])
            }
            let destDir = Self.ipswDirectoryURL(forDrive: drivePath)
            try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            let destURL = destDir.appendingPathComponent(sourceURL.lastPathComponent)

            if sourceURL.standardizedFileURL.resolvingSymlinksInPath() == destURL.standardizedFileURL.resolvingSymlinksInPath() {
                return destURL
            }
            if fm.fileExists(atPath: destURL.path) {
                throw NSError(domain: "AppleSiliconService", code: 11, userInfo: [
                    NSLocalizedDescriptionKey: "\(sourceURL.lastPathComponent) already exists in \(destDir.path)."
                ])
            }
            try fm.copyItem(at: sourceURL, to: destURL)
            return destURL
        }.value
    }

    nonisolated func deleteLocalIPSW(_ ipsw: IPSWImageInfo, drivePath: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            let expectedParent = Self.ipswDirectoryURL(forDrive: drivePath).standardizedFileURL.path
            let targetPath = ipsw.fileURL.standardizedFileURL.path
            guard targetPath.hasPrefix(expectedParent + "/"),
                  ipsw.fileURL.pathExtension.lowercased() == "ipsw" else {
                throw NSError(domain: "AppleSiliconService", code: 12, userInfo: [
                    NSLocalizedDescriptionKey: "Refused to delete file outside \(expectedParent)."
                ])
            }
            try FileManager.default.removeItem(at: ipsw.fileURL)
        }.value
    }

    // MARK: - Official Apple IPSW XML Feed & Resumable Downloader

    nonisolated func fetchOfficialIPSWCatalog() async throws -> [OfficialIPSWFeedEntry] {
        guard let url = URL(string: Self.officialIPSWFeedURL) else {
            throw NSError(domain: "AppleSiliconService", code: 20, userInfo: [
                NSLocalizedDescriptionKey: "Invalid official Apple IPSW catalog URL."
            ])
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        request.setValue("YesRestoreBackup/\(AppMetadata.version)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "AppleSiliconService", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "Apple IPSW catalog returned HTTP \(http.statusCode)."
            ])
        }
        return Self.parseOfficialIPSWFeedXML(data)
    }

    nonisolated static func parseOfficialIPSWFeedXML(_ data: Data) -> [OfficialIPSWFeedEntry] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let versionMap = plist["MobileDeviceSoftwareVersionsByVersion"] as? [String: Any] else {
            return []
        }

        struct Accumulator {
            var productVersion: String
            var buildVersion: String
            var firmwareURL: String
            var firmwareSHA1: String
            var models: Set<String>
        }

        var byURL: [String: Accumulator] = [:]

        func collectRestoreDict(_ dict: [String: Any], modelKey: String) {
            guard let fwURL = dict["FirmwareURL"] as? String,
                  fwURL.contains("UniversalMac_"),
                  fwURL.hasSuffix(".ipsw"),
                  !fwURL.contains("protected") else {
                return
            }
            let ver = (dict["ProductVersion"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let build = (dict["BuildVersion"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let sha1 = (dict["FirmwareSHA1"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            if var existing = byURL[fwURL] {
                if !modelKey.isEmpty && modelKey != "VirtualMac2,1" {
                    existing.models.insert(modelKey)
                }
                byURL[fwURL] = existing
            } else {
                var models: Set<String> = []
                if !modelKey.isEmpty && modelKey != "VirtualMac2,1" {
                    models.insert(modelKey)
                }
                byURL[fwURL] = Accumulator(
                    productVersion: ver,
                    buildVersion: build,
                    firmwareURL: fwURL,
                    firmwareSHA1: sha1,
                    models: models
                )
            }
        }

        func walkNode(_ node: Any, currentModel: String) {
            guard let dict = node as? [String: Any] else { return }
            if dict["FirmwareURL"] != nil {
                collectRestoreDict(dict, modelKey: currentModel)
            }
            for (key, value) in dict {
                let nextModel: String
                if key.hasPrefix("Mac") || key.hasPrefix("iMac") || key.hasPrefix("VirtualMac") {
                    nextModel = key
                } else {
                    nextModel = currentModel
                }
                walkNode(value, currentModel: nextModel)
            }
        }

        walkNode(versionMap, currentModel: "")

        return byURL.values.map { acc in
            OfficialIPSWFeedEntry(
                id: acc.firmwareURL,
                productVersion: acc.productVersion,
                buildVersion: acc.buildVersion,
                firmwareURL: acc.firmwareURL,
                firmwareSHA1: acc.firmwareSHA1,
                supportedModels: acc.models.sorted()
            )
        }.sorted { lhs, rhs in
            lhs.productVersion.compare(rhs.productVersion, options: .numeric) == .orderedDescending
        }
    }

    nonisolated func downloadOfficialIPSW(
        entry: OfficialIPSWFeedEntry,
        toDrive drivePath: String,
        jobID: UUID,
        onLine: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async -> (success: Bool, finalURL: URL?, message: String) {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let destDir = Self.ipswDirectoryURL(forDrive: drivePath)
            do {
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            } catch {
                return (false, nil, "Cannot create \(destDir.path): \(error.localizedDescription)")
            }

            let finalURL = destDir.appendingPathComponent(entry.fileName)
            let partURL = destDir.appendingPathComponent(entry.fileName + ".part")

            if fm.fileExists(atPath: finalURL.path) {
                onLine("[INFO] \(entry.fileName) already exists in \(destDir.path).")
                onProgress(1.0, "Already downloaded")
                return (true, finalURL, "\(entry.fileName) already exists in \(destDir.path).")
            }

            onLine("[INFO] Downloading \(entry.displayLabel)")
            onLine("[INFO] Source: \(entry.firmwareURL)")
            onLine("[INFO] Target: \(finalURL.path)")
            onProgress(0.02, "Starting resumable download...")

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            proc.arguments = [
                "-L",
                "--fail",
                "--continue-at", "-",
                "--connect-timeout", "20",
                "--retry", "3",
                "--retry-delay", "3",
                "--progress-bar",
                "-o", partURL.path,
                entry.firmwareURL
            ]

            let stderrPipe = Pipe()
            let stdoutPipe = Pipe()
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe

            let lastPercentLock = OSAllocatedUnfairLock(initialState: -1)

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                let parts = chunk.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
                for raw in parts {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if let pct = Self.parseProgressPercent(from: trimmed) {
                        let shouldEmit: Bool = lastPercentLock.withLock { lastPercent in
                            let rounded = Int(pct * 100)
                            if rounded != lastPercent {
                                lastPercent = rounded
                                return true
                            }
                            return false
                        }
                        if shouldEmit {
                            let mapped = 0.02 + pct * 0.86
                            onProgress(mapped, "Downloading IPSW (\(Int(pct * 100))%)...")
                        }
                    } else if !trimmed.allSatisfy({ $0 == "#" || $0 == " " }) {
                        onLine(trimmed)
                    }
                }
            }

            do {
                try proc.run()
                self.processRegistry.register(proc, for: jobID)
                proc.waitUntilExit()
                self.processRegistry.unregister(for: jobID)
            } catch {
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                self.processRegistry.unregister(for: jobID)
                return (false, nil, "Failed to launch curl: \(error.localizedDescription)")
            }

            stderrPipe.fileHandleForReading.readabilityHandler = nil

            guard proc.terminationStatus == 0 else {
                return (false, nil, "Download interrupted or failed (exit \(proc.terminationStatus)). Partial file kept at \(partURL.lastPathComponent) for resume.")
            }

            if !entry.firmwareSHA1.isEmpty {
                onProgress(0.90, "Verifying Apple SHA-1 checksum...")
                onLine("[INFO] Verifying FirmwareSHA1 (\(entry.firmwareSHA1))...")
                guard let computed = Self.streamSHA1Hex(of: partURL) else {
                    return (false, nil, "Could not compute SHA-1 checksum of downloaded IPSW.")
                }
                if computed.lowercased() != entry.firmwareSHA1.lowercased() {
                    try? fm.removeItem(at: partURL)
                    return (false, nil, "SHA-1 mismatch! Expected \(entry.firmwareSHA1), got \(computed). Removed corrupt partial file.")
                }
                onLine("[OK] Apple FirmwareSHA1 verified cleanly.")
            }

            onProgress(0.97, "Validating BuildManifest.plist & finalizing...")
            if let manifest = Self.inspectIPSWBuildManifest(at: partURL) {
                onLine("[OK] Verified BuildManifest.plist: macOS \(manifest.productVersion) (\(manifest.buildVersion)), \(manifest.supportedProductTypes.count) supported models.")
            }

            do {
                if fm.fileExists(atPath: finalURL.path) {
                    try fm.removeItem(at: finalURL)
                }
                try fm.moveItem(at: partURL, to: finalURL)
            } catch {
                return (false, nil, "Failed finalizing IPSW file: \(error.localizedDescription)")
            }

            onProgress(1.0, "IPSW Ready")
            onLine("[OK] Saved ready-to-flash IPSW: \(finalURL.path)")
            return (true, finalURL, "Downloaded & verified \(entry.fileName).")
        }.value
    }

    nonisolated static func streamSHA1Hex(of fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = Insecure.SHA1()
        let chunkSize = 1_048_576
        while true {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Parallel ECID-Targeted DFU Restore / Revive Execution & Error Diagnosis

    nonisolated static func buildCfgutilArguments(
        ecid: String,
        operation: AppleSiliconOperationKind,
        ipswPath: String?
    ) -> [String] {
        var args = ["--ecid", ecid, "--progress", operation.cfgutilSubcommand]
        if let ipswPath, !ipswPath.isEmpty {
            args.append(contentsOf: ["-I", ipswPath])
        }
        return args
    }

    nonisolated static func diagnoseCfgutilError(exitCode: Int32, logText: String) -> DFUErrorDiagnosis? {
        guard exitCode != 0 else { return nil }
        let lower = logText.lowercased()

        let reachedStep4Install = lower.contains("step 4 of 4") || lower.contains("installing system")
        let hasDiskSpaceFailure = lower.contains("no space left") || lower.contains("enospc") || lower.contains("not enough space") || lower.contains("disk full")
        let hasHardInterrupt = lower.contains("4013") || lower.contains("tss") || lower.contains("not eligible") || hasDiskSpaceFailure
        let isPostFlashTransitionTimeout = reachedStep4Install && !hasHardInterrupt && (
            lower.contains("4042") ||
            lower.contains("gave up waiting for device to transition") ||
            lower.contains("bootedos") ||
            lower.contains("-402652943") ||
            lower.contains("timed out") ||
            lower.contains("failed with exit code 1")
        )

        if isPostFlashTransitionTimeout {
            return DFUErrorDiagnosis(
                code: "Post-Flash Timeout (Check Target Screen!)",
                title: "RestoreOS Reached Step 4/4 — Target Mac May Already Be Restored",
                cause: "Apple's cfgutil reached Step 4 of 4 (Installing System) and waited ~10 minutes for the rebooted Mac to reconnect over USB Ethernet (ncm / Code -402652943 / Error 4042). On macOS 15–27 Hosts, this commonly happens AFTER the OS flash already succeeded — especially when 'Allow accessories to connect' is not set to 'Always' or Host SSD free space is below 60 GB.",
                recommendedSteps: [
                    "CHECK THE TARGET MAC SCREEN FIRST: If it shows the 'Hello' / Language Selection screen (or is finishing its Apple-logo progress bar), your restore ALREADY SUCCEEDED 100%!",
                    "On this Host Mac, open System Settings → Privacy & Security → Allow accessories to connect → set to 'Always' so freshly restored Macs reconnect cleanly.",
                    "Ensure ≥ 60 GB free on this Host Mac's internal SSD (click 'Move Mac IPSW to Drive' or 'Clear Configurator Cache' above) and select a local IPSW in /Volumes/os/ipsw/."
                ],
                isLikelyPostFlashSuccess: true
            )
        }

        if lower.contains("4042") || lower.contains("gave up waiting for device to transition") {
            return DFUErrorDiagnosis(
                code: "Error 4042",
                title: "Target Mac Stuck Transitioning (! iBoot Recovery / USB Timeout)",
                cause: "The target Mac was in iBoot Recovery (!) or timed out while switching between DFU and RestoreOS stages, or macOS held the USB device behind an 'Allow accessory to connect?' prompt.",
                recommendedSteps: [
                    "Click 'Put Mac into DFU (1-Click)' to force the target Mac directly into True DFU mode over the USB-C cable.",
                    "If macOS shows 'Allow accessory to connect?', click Allow immediately.",
                    "Swap to a direct Apple USB-C charging/data cable (avoid hubs, docks, or active Thunderbolt cables) plugged into the exact Apple 120694 DFU port."
                ]
            )
        }

        if lower.contains("error 21") || lower.contains("(21)") || lower.contains("0x15") || lower.contains("amrestoreerrordomain error 21") {
            return DFUErrorDiagnosis(
                code: "Error 21 (0x15)",
                title: "USB Communication Dropped or Host Conflict",
                cause: "USB communication dropped during firmware handoff, Apple Configurator GUI competed for the device, or the cable/port disconnected.",
                recommendedSteps: [
                    "Ensure Apple Configurator GUI is completely quit before running cfgutil.",
                    "Reconnect directly using a standard Apple USB-C to USB-C cable (no hubs/docks) on the exact Apple 120694 DFU port.",
                    "Click 'Put Mac into DFU (1-Click)' and re-run DFU Restore."
                ]
            )
        }

        if lower.contains("4013") {
            return DFUErrorDiagnosis(
                code: "Error 4013",
                title: "Target Disconnected Mid-Flash (Cable / Power / NAND)",
                cause: "The target Mac disconnected unexpectedly during NAND flashing. Often caused by a loose/faulty USB-C cable, low battery on the target, or internal storage hardware failure.",
                recommendedSteps: [
                    "Plug MagSafe / external power into the target Mac so battery voltage cannot sag during restore.",
                    "Try a different known-good direct USB-C cable on another Host USB-C port.",
                    "Click 'Put Mac into DFU (1-Click)' and retry once; repeated Error 4013 on a known-good cable indicates internal NAND/logic board fault."
                ]
            )
        }

        if lower.contains("no space left") || lower.contains("enospc") || lower.contains("not enough space") || lower.contains("disk full") {
            return DFUErrorDiagnosis(
                code: "Host Disk Space",
                title: "Insufficient Free Space on Host Mac Boot SSD",
                cause: "Apple's restore daemon unpacks the 15–18 GB IPSW into temporary storage on the Host Mac's internal SSD before streaming it to the target.",
                recommendedSteps: [
                    "Free at least 60 GB on this Host Mac's internal startup disk.",
                    "Retry DFU Restore once the Host Free Space indicator turns green."
                ]
            )
        }

        if lower.contains("tss") || lower.contains("not eligible") || lower.contains("personaliz") || lower.contains("gs.apple.com") {
            return DFUErrorDiagnosis(
                code: "Apple TSS Signing",
                title: "IPSW Not Signed by Apple or Host Offline",
                cause: "Apple's TSS server (gs.apple.com) rejected the IPSW build or could not be reached to sign the firmware personalization ticket.",
                recommendedSteps: [
                    "Verify Host internet access and that gs.apple.com is reachable (green pill in Readiness card).",
                    "Download the latest officially signed UniversalMac IPSW from Apple's feed in the IPSW Library below."
                ]
            )
        }

        return DFUErrorDiagnosis(
            code: "Exit \(exitCode)",
            title: "DFU Restore / Revive Failed",
            cause: "cfgutil exited with status \(exitCode). Review the live console output above for the specific Apple MobileDevice error.",
            recommendedSteps: [
                "Verify the target Mac is in True DFU (black screen) — not ! iBoot Recovery.",
                "Use 'Put Mac into DFU (1-Click)' or 'Restart Target Mac', confirm a direct USB-C cable, and retry."
            ]
        )
    }

    /// Collapses noisy multi-line `cfgutil --progress` OpenStep plist blocks
    /// (`}{ Progress = "0.09375"; Step = "Step 4 of 4: Installing System"; Type = Progress; }`)
    /// into crisp, deduplicated single-line bench milestones while keeping all errors,
    /// warnings, and headers verbatim.
    nonisolated struct CfgutilLogFormatter: Sendable {
        private var pendingProgress: Double?
        private var pendingStep: String?
        private var inDevicesArray: Bool = false
        private var lastEmittedStep: String = ""
        private var lastEmittedPercent: Int = -1

        init() {}

        mutating func consume(_ rawLine: String, timestamp: String? = nil) -> String? {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }

            // Suppress OpenStep plist `Devices = ( 0x... );` array blocks completely
            if inDevicesArray {
                if trimmed == ");" || trimmed == ")" || trimmed.hasPrefix(");") {
                    inDevicesArray = false
                }
                return nil
            }
            if trimmed.range(of: #"^Devices\s*=\s*\("#, options: [.regularExpression, .caseInsensitive]) != nil {
                if !trimmed.contains(")") {
                    inDevicesArray = true
                }
                return nil
            }

            // Strip leading/trailing OpenStep plist braces (`}{`, `{`, `}`)
            if trimmed == "{" || trimmed == "}" || trimmed == "}{" {
                return flushPending(timestamp: timestamp)
            }

            let cleaned = trimmed
                .replacingOccurrences(of: #"^[{}]+\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*[{}]+$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                return flushPending(timestamp: timestamp)
            }

            // Suppress auxiliary OpenStep plist metadata lines (`Type = Step;`, `Type = StepComplete;`, `Progress = "-1";`, `Command = ...;`)
            if cleaned.range(of: #"^Type\s*=\s*(Progress|Step|StepComplete)\s*;?$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return flushPending(timestamp: timestamp)
            }
            if cleaned.range(of: #"^Progress\s*=\s*"?-1"?\s*;?$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                pendingProgress = nil
                return nil
            }
            if cleaned.range(of: #"^(Command|Output|Devices)\s*="#, options: [.regularExpression, .caseInsensitive]) != nil {
                return nil
            }
            if cleaned.range(of: #"^0x[0-9A-Fa-f]{8,20},?$"#, options: .regularExpression) != nil {
                return nil
            }

            if cleaned.range(of: #"^Progress\s*="#, options: [.regularExpression, .caseInsensitive]) != nil,
               let pct = AppleSiliconService.parseCfgutilPlistProgress(from: cleaned) {
                pendingProgress = pct
                return nil
            }
            if let stepMatch = cleaned.range(of: #"^Step\s*=\s*"?([^";]+)"?\s*;?$"#, options: [.regularExpression, .caseInsensitive]) {
                let rawVal = String(cleaned[stepMatch])
                if let eqIdx = rawVal.firstIndex(of: "=") {
                    let val = rawVal[rawVal.index(after: eqIdx)...]
                        .trimmingCharacters(in: CharacterSet(charactersIn: " \";"))
                    if !val.isEmpty {
                        pendingStep = val
                    }
                }
                return nil
            }

            // Inline compact `Step 4 of 4: Installing System [4/4] 33%` lines
            if let frac = AppleSiliconService.parseCfgutilStepFraction(from: cleaned),
               let pct = AppleSiliconService.parseProgressPercent(from: cleaned) {
                let pctInt = Int((pct * 100.0).rounded())
                let stepKey = "Step \(frac.current)/\(frac.total)"
                if stepKey == lastEmittedStep && abs(pctInt - lastEmittedPercent) < 2 && pctInt != 100 {
                    return nil
                }
                lastEmittedStep = stepKey
                lastEmittedPercent = pctInt
                let ts = timestamp ?? Self.nowTimestamp()
                return "[\(ts)] [STEP \(frac.current)/\(frac.total) • \(pctInt)%] \(cleaned)"
            }

            // Pass through all real logs, banners, errors, and warnings verbatim
            return cleaned
        }

        private mutating func flushPending(timestamp: String?) -> String? {
            guard pendingProgress != nil || pendingStep != nil else { return nil }
            // Ignore empty step-transition flushes that carry no progress value for an already-logged step
            if pendingProgress == nil, let stepText = pendingStep, stepText == lastEmittedStep {
                pendingStep = nil
                return nil
            }
            let pct = pendingProgress ?? 0.0
            let stepText = pendingStep ?? lastEmittedStep
            pendingProgress = nil
            pendingStep = nil

            let pctInt = Int((pct * 100.0).rounded())
            let displayStep = stepText.isEmpty ? "Working..." : stepText
            let stepChanged = displayStep != lastEmittedStep
            let pctChangedEnough = abs(pctInt - lastEmittedPercent) >= 2 || (pctInt == 100 && lastEmittedPercent != 100) || (pctInt == 33 && lastEmittedPercent != 33)
            guard stepChanged || pctChangedEnough else { return nil }

            lastEmittedStep = displayStep
            lastEmittedPercent = pctInt
            let ts = timestamp ?? Self.nowTimestamp()
            if let frac = AppleSiliconService.parseCfgutilStepFraction(from: displayStep) {
                let cleanedTitle = displayStep
                    .replacingOccurrences(of: #"^Step\s+[0-9]+\s+of\s+[0-9]+\s*:\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
                return "[\(ts)] [STEP \(frac.current)/\(frac.total) • \(pctInt)%] \(cleanedTitle)"
            }
            return "[\(ts)] [STEP • \(pctInt)%] \(displayStep)"
        }

        private static func nowTimestamp() -> String {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "HH:mm:ss"
            return df.string(from: Date())
        }

        /// Pure batch formatter for unit testing.
        static func formatLines(_ lines: [String], fixedTimestamp: String? = nil) -> [String] {
            var formatter = CfgutilLogFormatter()
            var out: [String] = []
            for line in lines {
                if let formatted = formatter.consume(line, timestamp: fixedTimestamp) {
                    out.append(formatted)
                }
            }
            if let tail = formatter.flushPending(timestamp: fixedTimestamp) {
                out.append(tail)
            }
            return out
        }
    }

    nonisolated func runDFUOperation(
        device: AppleSiliconDevice,
        operation: AppleSiliconOperationKind,
        ipsw: IPSWImageInfo?,
        dryRun: Bool,
        jobID: UUID,
        onLine: @escaping @Sendable (String) -> Void,
        onRawLine: (@Sendable (String) -> Void)? = nil,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async -> (exitCode: Int32, summary: String, diagnosis: DFUErrorDiagnosis?) {
        let cfgPath = Self.findCfgutilPath()
        let args = Self.buildCfgutilArguments(
            ecid: device.ecid,
            operation: operation,
            ipswPath: ipsw?.fileURL.path
        )

        if dryRun {
            let binaryLabel = cfgPath ?? "/Applications/Apple Configurator.app/Contents/MacOS/cfgutil"
            onLine("======================================================================")
            onLine("  [DRY-RUN] Apple Silicon \(operation.displayTitle)")
            onLine("  Target : \(device.displayName) (ECID \(device.ecid), State: \(device.bootState.rawValue))")
            onLine("  IPSW   : \(ipsw?.fileURL.path ?? "Latest signed macOS from Apple")")
            onLine("  Command: \"\(binaryLabel)\" \(args.joined(separator: " "))")
            onLine("======================================================================")
            onProgress(0.35, "[Dry-Run] Checking IPSW & Apple TSS pre-flight...")
            try? await Task.sleep(for: .milliseconds(350))
            onProgress(0.75, "[Dry-Run] Simulating cfgutil \(operation.cfgutilSubcommand)...")
            try? await Task.sleep(for: .milliseconds(350))
            onProgress(1.0, "[Dry-Run] Completed")
            onLine("[DRY-RUN] Complete — zero changes were written to \(device.displayName).")
            return (0, "[Dry-Run] Simulated \(operation.displayTitle) for ECID \(device.ecid).", nil)
        }

        guard let cfgPath else {
            let msg = "Apple Configurator (cfgutil) not found. Install Apple Configurator from the Mac App Store first."
            onLine("[ERROR] \(msg)")
            return (127, msg, Self.diagnoseCfgutilError(exitCode: 127, logText: msg))
        }

        return await Task.detached(priority: .userInitiated) {
            onLine("======================================================================")
            onLine("  Yes Restore & Backup — Apple Silicon (M-Series) Engine")
            onLine("  Developed by Muhammad Muzammal Ashraf")
            onLine("======================================================================")
            onLine("[INFO] Operation : \(operation.displayTitle)")
            onLine("[INFO] Target    : \(device.displayName) (\(device.displaySubtitle))")
            onLine("[INFO] State     : \(device.bootState.rawValue)")
            onLine("[INFO] IPSW      : \(ipsw?.fileURL.path ?? "Latest signed macOS from Apple")")
            onLine("[INFO] Launching : \(cfgPath) \(args.joined(separator: " "))")
            onProgress(0.05, "Connecting to Apple Silicon Mac in \(device.bootState.rawValue)...")

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: cfgPath)
            proc.arguments = args

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe

            let restoreStartedAt = Date()
            let expectedIPSWBytes: UInt64? = ipsw.map { UInt64(max(0, $0.sizeBytes)) }
            let progressLock = OSAllocatedUnfairLock(
                initialState: (
                    progress: 0.05,
                    stepIndex: 0,
                    stepTotal: 4,
                    pendingPlistPct: Double?.none,
                    lastStepLabel: "Connecting to Apple Silicon Mac...",
                    lastError: "",
                    allLogs: [String](),
                    formatter: CfgutilLogFormatter(),
                    amRestoreParser: AMRestoreLiveLogParser(
                        targetKind: .appleSiliconMac,
                        isRevive: operation == .dfuRevive
                    ),
                    unifiedParser: DeviceServiceUnifiedLogParser(
                        targetKind: .appleSiliconMac,
                        isRevive: operation == .dfuRevive,
                        expectedPayloadBytes: expectedIPSWBytes
                    ),
                    liveAMRestoreActive: false,
                    liveUnifiedActive: false,
                    lastTelemetryAt: restoreStartedAt
                )
            )

            let handleAMRestoreLine: @Sendable (String) -> Void = { rawLine in
                onRawLine?(rawLine)
                let update: AMRestoreProgressUpdate? = progressLock.withLock { state in
                    state.lastTelemetryAt = Date()
                    guard let parsed = state.amRestoreParser.consume(rawLine) else { return nil }
                    state.liveAMRestoreActive = true
                    let monotonic = max(state.progress, parsed.progress)
                    state.progress = monotonic
                    state.lastStepLabel = parsed.stepLabel
                    return AMRestoreProgressUpdate(
                        progress: monotonic,
                        stepLabel: parsed.stepLabel,
                        stageIndex: parsed.stageIndex,
                        consoleLine: parsed.consoleLine
                    )
                }
                if let update {
                    if let line = update.consoleLine {
                        onLine(line)
                    }
                    onProgress(update.progress, update.stepLabel)
                }
            }

            let handleUnifiedLogLine: @Sendable (String) -> Void = { rawLine in
                let update: AMRestoreProgressUpdate? = progressLock.withLock { state in
                    guard !state.liveAMRestoreActive else { return nil }
                    guard let parsed = state.unifiedParser.consumeLogLine(rawLine) else { return nil }
                    state.liveUnifiedActive = true
                    state.lastTelemetryAt = Date()
                    let monotonic = max(state.progress, parsed.progress)
                    state.progress = monotonic
                    state.lastStepLabel = parsed.stepLabel
                    return AMRestoreProgressUpdate(
                        progress: monotonic,
                        stepLabel: parsed.stepLabel,
                        stageIndex: parsed.stageIndex,
                        consoleLine: parsed.consoleLine
                    )
                }
                if let update {
                    if let line = update.consoleLine {
                        onLine(line)
                    }
                    onProgress(update.progress, update.stepLabel)
                }
            }

            let handleInterfaceSample: @Sendable (String, UInt64, TimeInterval) -> Void = { iface, txBytes, elapsed in
                let update: AMRestoreProgressUpdate? = progressLock.withLock { state in
                    guard !state.liveAMRestoreActive else { return nil }
                    guard let parsed = state.unifiedParser.consumeInterfaceSample(
                        interfaceName: iface,
                        txBytes: txBytes,
                        sampleTime: elapsed
                    ) else { return nil }
                    state.liveUnifiedActive = true
                    state.lastTelemetryAt = Date()
                    let monotonic = max(state.progress, parsed.progress)
                    state.progress = monotonic
                    state.lastStepLabel = parsed.stepLabel
                    return AMRestoreProgressUpdate(
                        progress: monotonic,
                        stepLabel: parsed.stepLabel,
                        stageIndex: parsed.stageIndex,
                        consoleLine: parsed.consoleLine
                    )
                }
                if let update {
                    if let line = update.consoleLine {
                        onLine(line)
                    }
                    onProgress(update.progress, update.stepLabel)
                }
            }

            let liveTailer = AMRestoreLiveLogTailer(
                ecid: device.ecid,
                targetKind: .appleSiliconMac,
                startedAt: restoreStartedAt,
                onAttachedPath: { path in
                    onLine("[LIVE] Attached to Apple AMRestore telemetry stream: \((path as NSString).lastPathComponent)")
                },
                onRawLogLine: handleAMRestoreLine
            )

            let unifiedMonitor = DeviceServiceLiveMonitor(
                targetECID: device.ecid,
                startedAt: restoreStartedAt,
                onLogLine: handleUnifiedLogLine,
                onInterfaceSample: handleInterfaceSample
            )

            let handleChunk: @Sendable (Data) -> Void = { data in
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                let lines = text.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
                for raw in lines {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    onRawLine?(trimmed)

                    let parsed = Self.parseCfgutilProgressLine(trimmed)
                    let stepMeta = Self.parseCfgutilStepFraction(from: trimmed)
                    let formattedLine: String? = progressLock.withLock { state in
                        state.formatter.consume(trimmed)
                    }
                    if let formattedLine {
                        onLine(formattedLine)
                    }

                    let updated: (Double, String)? = progressLock.withLock { state in
                        state.lastTelemetryAt = Date()
                        state.allLogs.append(trimmed)
                        if state.allLogs.count > 200 {
                            state.allLogs.removeFirst(state.allLogs.count - 200)
                        }
                        if trimmed.localizedCaseInsensitiveContains("error:") || trimmed.localizedCaseInsensitiveContains("failed") {
                            state.lastError = trimmed
                        }
                        if let stepMeta {
                            state.stepIndex = stepMeta.current
                            state.stepTotal = max(1, stepMeta.total)
                        }

                        // Once Layer 1 (AMRestore host.log) or Layer 2 (DeviceService unified stream + USB-C anri* telemetry)
                        // is driving granular live progress, do not let coarse cfgutil lines overwrite progress or step labels.
                        if state.liveAMRestoreActive || state.liveUnifiedActive {
                            return nil
                        }

                        if let step = parsed.step {
                            state.lastStepLabel = step
                        }
                        if let pct = parsed.progress {
                            // cfgutil plist prints `Progress = ...;` BEFORE `Step = ...;`, so defer until step arrives if stepIndex == 0
                            if state.stepIndex == 0 {
                                state.pendingPlistPct = pct
                                return nil
                            }
                            let mapped = Self.mapCfgutilOverallProgress(
                                stepIndex: state.stepIndex,
                                stepTotal: state.stepTotal,
                                stepFraction: pct
                            )
                            let clamped = max(state.progress, min(0.96, mapped))
                            state.progress = clamped
                            let displayLabel = parsed.step ?? state.lastStepLabel
                            return (clamped, displayLabel)
                        } else if let step = parsed.step {
                            let effectiveFrac = state.pendingPlistPct ?? 0.0
                            state.pendingPlistPct = nil
                            let baseForStep = Self.mapCfgutilOverallProgress(
                                stepIndex: state.stepIndex,
                                stepTotal: state.stepTotal,
                                stepFraction: effectiveFrac
                            )
                            state.progress = max(state.progress, min(0.94, baseForStep))
                            return (state.progress, step)
                        }
                        return nil
                    }
                    if let updated {
                        onProgress(updated.0, updated.1)
                    }
                }
            }

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                handleChunk(handle.availableData)
            }
            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                handleChunk(handle.availableData)
            }

            var heartbeatTask: Task<Void, Never>?
            do {
                try proc.run()
                self.processRegistry.register(proc, for: jobID)
                liveTailer.start()
                unifiedMonitor.start()
                let runningPID = proc.processIdentifier
                heartbeatTask = Task.detached(priority: .utility) {
                    while !Task.isCancelled && proc.isRunning {
                        try? await Task.sleep(for: .seconds(30))
                        if Task.isCancelled || !proc.isRunning { break }
                        let silentInfo: (Double, String, Int, UInt64)? = progressLock.withLock { state in
                            let silentSec = Int(Date().timeIntervalSince(state.lastTelemetryAt))
                            guard silentSec >= 45 else { return nil }
                            let totalSec = Int(Date().timeIntervalSince(restoreStartedAt))
                            return (state.progress, state.lastStepLabel, totalSec, state.unifiedParser.lastBytesTransferred)
                        }
                        if let (prog, stepLabel, totalSec, sentBytes) = silentInfo {
                            let mins = totalSec / 60
                            let secs = totalSec % 60
                            let xferSuffix = sentBytes > 10_000_000
                                ? " • \(DeviceServiceUnifiedLogParser.formatGB(sentBytes)) sent over USB-C"
                                : ""
                            onLine(String(format: "[HEARTBEAT] Restore active (cfgutil PID %d • %dm %02ds elapsed%@) — %@ (Do NOT unplug USB-C)", runningPID, mins, secs, xferSuffix, stepLabel))
                            onProgress(prog, stepLabel)
                        }
                    }
                }
                proc.waitUntilExit()
                heartbeatTask?.cancel()
                unifiedMonitor.stop()
                liveTailer.stop()
                self.processRegistry.unregister(for: jobID)
            } catch {
                heartbeatTask?.cancel()
                unifiedMonitor.stop()
                liveTailer.stop()
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                self.processRegistry.unregister(for: jobID)
                let msg = "Failed to start cfgutil: \(error.localizedDescription)"
                onLine("[ERROR] \(msg)")
                return (1, msg, Self.diagnoseCfgutilError(exitCode: 1, logText: msg))
            }

            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil

            let tailOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let tailErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            if !tailOut.isEmpty { handleChunk(tailOut) }
            if !tailErr.isEmpty { handleChunk(tailErr) }

            let code = proc.terminationStatus
            let snapshot = progressLock.withLock { ($0.lastError, $0.allLogs.joined(separator: "\n")) }

            if code == 0 {
                onProgress(1.0, operation == .dfuRestore ? "Restored to clean 'Hello' screen" : "Revive completed")
                let okMsg = operation == .dfuRestore
                    ? "DFU Restore succeeded for \(device.displayName) — Mac is booting into the clean 'Hello' Setup Assistant."
                    : "DFU Revive succeeded for \(device.displayName) — firmware & RecoveryOS repaired with user data preserved."
                onLine("[OK] \(okMsg)")
                return (0, okMsg, nil)
            } else {
                let failMsg = snapshot.0.isEmpty
                    ? "cfgutil \(operation.cfgutilSubcommand) failed with exit code \(code)."
                    : snapshot.0
                onLine("[ERROR] \(failMsg)")
                let diag = Self.diagnoseCfgutilError(exitCode: code, logText: snapshot.1 + "\n" + failMsg)
                return (code, failMsg, diag)
            }
        }.value
    }

    nonisolated static func parseProgressPercent(from line: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: #"([0-9]{1,3}(?:\.[0-9]+)?)\s*%"#) else {
            return nil
        }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              match.numberOfRanges > 1,
              let numRange = Range(match.range(at: 1), in: line),
              let val = Double(line[numRange]) else {
            return nil
        }
        return max(0.0, min(1.0, val / 100.0))
    }

    /// Parses OpenStep plist progress lines emitted by `cfgutil --progress`:
    /// e.g. `Progress = "0.33";` or `Progress = 0.09375;`
    nonisolated static func parseCfgutilPlistProgress(from line: String) -> Double? {
        guard let regex = try? NSRegularExpression(
            pattern: #"Progress\s*=\s*"?([0-9]+(?:\.[0-9]+)?)"?\s*;?"#,
            options: [.caseInsensitive]
        ) else {
            return nil
        }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              match.numberOfRanges > 1,
              let numRange = Range(match.range(at: 1), in: line),
              let val = Double(line[numRange]) else {
            return nil
        }
        if val > 1.0 && val <= 100.0 {
            return max(0.0, min(1.0, val / 100.0))
        }
        return max(0.0, min(1.0, val))
    }

    /// Parses step indicator from `Step 4 of 4: Installing System` or `[4/4]`.
    nonisolated static func parseCfgutilStepFraction(from line: String) -> (current: Int, total: Int)? {
        let patterns = [
            #"Step\s+([0-9]+)\s+of\s+([0-9]+)"#,
            #"\[([0-9]+)/([0-9]+)\]"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            if let match = regex.firstMatch(in: line, range: range),
               match.numberOfRanges > 2,
               let r1 = Range(match.range(at: 1), in: line),
               let r2 = Range(match.range(at: 2), in: line),
               let cur = Int(line[r1]),
               let tot = Int(line[r2]),
               cur >= 1, tot >= cur {
                return (cur, tot)
            }
        }
        return nil
    }

    /// Maps multi-step `cfgutil` progress (`Step 1..4 of 4`) cleanly across 0.05...0.96
    /// so `Step 4 of 4 [33%]` reflects real overall progress (~72%) instead of looking stuck at 33%.
    nonisolated static func mapCfgutilOverallProgress(stepIndex: Int, stepTotal: Int, stepFraction: Double) -> Double {
        let clampedFraction = max(0.0, min(1.0, stepFraction))
        guard stepIndex >= 1, stepTotal >= 2 else {
            return max(0.05, min(0.96, clampedFraction))
        }
        if stepTotal == 2 {
            // Local `-I` IPSW restore emits only 2 steps:
            // Step 1/2 (`Waiting for the device`) completes in <1s -> 5%..10%
            // Step 2/2 (`Installing System`) races 0%..49% in ~45s (DFU upload), then spends 11m+ flashing ->
            // map 0%..50% across 10%..25% so progress never jumps prematurely to ~73%, reserving 25%..96% for real restore work.
            if stepIndex == 1 {
                return 0.05 + clampedFraction * 0.05 // 0.05 .. 0.10
            }
            if clampedFraction <= 0.50 {
                return 0.10 + (clampedFraction / 0.50) * 0.15 // 0.10 .. 0.25
            }
            return 0.25 + ((clampedFraction - 0.50) / 0.50) * 0.71 // 0.25 .. 0.96
        }
        if stepTotal == 4 {
            switch stepIndex {
            case 1: return 0.05 + clampedFraction * 0.20 // 0.05 .. 0.25
            case 2: return 0.25 + clampedFraction * 0.20 // 0.25 .. 0.45
            case 3: return 0.45 + clampedFraction * 0.15 // 0.45 .. 0.60
            default: return 0.60 + clampedFraction * 0.36 // 0.60 .. 0.96
            }
        }
        let span = 0.91 / Double(stepTotal)
        let base = 0.05 + Double(stepIndex - 1) * span
        return max(0.05, min(0.96, base + clampedFraction * span))
    }

    nonisolated static func parseCfgutilProgressLine(_ line: String) -> (progress: Double?, step: String?) {
        let lower = line.lowercased()
        let pct = parseProgressPercent(from: line) ?? parseCfgutilPlistProgress(from: line)

        let step: String?
        if lower.contains("download") {
            step = "Downloading signed firmware / IPSW..."
        } else if lower.contains("unpack") || lower.contains("extract") {
            step = "Unpacking IPSW restore image..."
        } else if lower.contains("personaliz") || lower.contains("signing") || lower.contains("tss") {
            step = "Requesting Apple TSS personalization ticket..."
        } else if lower.contains("waiting for") || lower.contains("reconnect") {
            step = "Waiting for Apple Silicon Mac to reboot & reconnect..."
        } else if lower.contains("install") || lower.contains("restor") || lower.contains("flash") || lower.contains("writing") {
            step = "Flashing macOS & Apple Silicon firmware..."
        } else if lower.contains("verif") {
            step = "Verifying Sealed System Volume & firmware..."
        } else if lower.contains("reviv") {
            step = "Reviving firmware & RecoveryOS..."
        } else if pct != nil {
            step = "Progress: \(Int((pct ?? 0) * 100))%"
        } else {
            step = nil
        }

        return (pct, step)
    }

    // MARK: - Without-DFU Host OS Content Cache Accelerator (AssetCacheManagerUtil)

    /// Classifies an IPv4 address string into `(isRFC1918, isCGNAT, isLoopback, isLinkLocal)`.
    nonisolated static func classifyIPv4Address(_ ip: String) -> (isRFC1918: Bool, isCGNAT: Bool, isLoopback: Bool, isLinkLocal: Bool) {
        let parts = ip.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return (false, false, false, false) }
        let a = parts[0], b = parts[1]
        if a == 127 { return (false, false, true, false) }
        if a == 169 && b == 254 { return (false, false, false, true) }
        if a == 10 { return (true, false, false, false) }
        if a == 172 && (16...31).contains(b) { return (true, false, false, false) }
        if a == 192 && b == 168 { return (true, false, false, false) }
        if a == 100 && (64...127).contains(b) { return (false, true, false, false) }
        return (false, false, false, false)
    }

    nonisolated static func ipv4SubnetRange(ip: String, netmask: String) -> (first: String, last: String) {
        let ipOcts = ip.split(separator: ".").compactMap { UInt32($0) }
        let maskOcts = netmask.split(separator: ".").compactMap { UInt32($0) }
        guard ipOcts.count == 4, maskOcts.count == 4 else { return (ip, ip) }
        let ipVal = (ipOcts[0] << 24) | (ipOcts[1] << 16) | (ipOcts[2] << 8) | ipOcts[3]
        let maskVal = (maskOcts[0] << 24) | (maskOcts[1] << 16) | (maskOcts[2] << 8) | maskOcts[3]
        let network = ipVal & maskVal
        let broadcast = network | (~maskVal)
        let firstVal = (broadcast > network + 1) ? (network + 1) : network
        let lastVal = (broadcast > network + 1) ? (broadcast - 1) : broadcast
        func fmt(_ v: UInt32) -> String {
            "\((v >> 24) & 0xFF).\((v >> 16) & 0xFF).\((v >> 8) & 0xFF).\(v & 0xFF)"
        }
        return (fmt(firstVal), fmt(lastVal))
    }

    /// Instant in-process `getifaddrs` network preflight detecting non-RFC 1918 IPs, VPNs, and Thunderbolt bridges
    /// BEFORE calling `AssetCacheManagerUtil activate` (prevents 60s Code=60 timeout mysteries!).
    nonisolated static func inspectContentCacheNetworkPreflight() -> ContentCacheNetworkPreflight {
        var primaryIfName: String?
        let routeOut = runSyncCommand(executable: "/sbin/route", arguments: ["-n", "get", "default"], timeout: 3)
        if routeOut.exitCode == 0 {
            for line in routeOut.stdout.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("interface:") {
                    primaryIfName = trimmed.replacingOccurrences(of: "interface:", with: "")
                        .trimmingCharacters(in: .whitespaces)
                    break
                }
            }
        }

        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return .empty
        }
        defer { freeifaddrs(first) }

        var allIfaces: [HostIPv4InterfaceInfo] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let namePtr = current.pointee.ifa_name,
                  let addrPtr = current.pointee.ifa_addr,
                  addrPtr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            let name = String(cString: namePtr)
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sin = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            guard inet_ntop(AF_INET, &sin, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ipStr = String(cString: ipBuf)

            var maskStr = "255.255.255.0"
            if let maskPtr = current.pointee.ifa_netmask, maskPtr.pointee.sa_family == UInt8(AF_INET) {
                var mBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var mSin = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                if inet_ntop(AF_INET, &mSin, &mBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    maskStr = String(cString: mBuf)
                }
            }

            let cls = classifyIPv4Address(ipStr)
            if cls.isLoopback || cls.isLinkLocal { continue }

            let lowerName = name.lowercased()
            let isBridge = lowerName.hasPrefix("bridge")
            let isVPN = lowerName.hasPrefix("utun") || lowerName.hasPrefix("ipsec") || lowerName.hasPrefix("ppp")
            let range = ipv4SubnetRange(ip: ipStr, netmask: maskStr)

            allIfaces.append(
                HostIPv4InterfaceInfo(
                    interfaceName: name,
                    ipAddress: ipStr,
                    netmask: maskStr,
                    rangeStart: range.first,
                    rangeEnd: range.last,
                    isRFC1918Private: cls.isRFC1918,
                    isCGNAT: cls.isCGNAT,
                    isThunderboltBridge: isBridge,
                    isVPNTunnel: isVPN,
                    isPrimaryRoute: name == primaryIfName
                )
            )
        }

        let primary = allIfaces.first(where: \.isPrimaryRoute)
        let nonRFC1918 = allIfaces.filter { !$0.isRFC1918Private && !$0.isVPNTunnel && !$0.isThunderboltBridge }
        let bridges = allIfaces.filter { $0.isThunderboltBridge && $0.isRFC1918Private }
        let lanPrivate = allIfaces.filter { !$0.isThunderboltBridge && !$0.isVPNTunnel && $0.isRFC1918Private }
        let vpns = allIfaces.filter { $0.isVPNTunnel }

        return ContentCacheNetworkPreflight(
            interfaces: allIfaces,
            primaryInterface: primary,
            nonRFC1918Interfaces: nonRFC1918,
            rfc1918BridgeInterfaces: bridges,
            rfc1918LANInterfaces: lanPrivate,
            activeVPNInterfaces: vpns
        )
    }

    nonisolated static func canonicalAssetCacheDataPath(forDrive drivePath: String) -> String {
        let trimmed = drivePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = "Library/Application Support/Apple/AssetCache/Data"
        if trimmed.hasSuffix("/" + suffix) {
            return trimmed
        }
        return URL(fileURLWithPath: trimmed)
            .appendingPathComponent(suffix, isDirectory: true)
            .path
    }

    nonisolated func fetchContentCacheStatus() async -> ContentCacheStatus {
        await Task.detached(priority: .utility) {
            let statusOut = Self.runSyncCommand(
                executable: "/usr/bin/AssetCacheManagerUtil",
                arguments: ["status", "--json"],
                timeout: 6
            )

            let plistDict: [String: Any] = {
                let plistURL = URL(fileURLWithPath: "/Library/Preferences/com.apple.AssetCache.plist")
                if let data = try? Data(contentsOf: plistURL),
                   let parsed = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                    return parsed
                }
                return [:]
            }()

            let localSubnetsOnly: Bool? = {
                if let val = plistDict["LocalSubnetsOnly"] {
                    return Self.parseBoolJSONValue(val)
                }
                let out = Self.runSyncCommand(
                    executable: "/usr/bin/defaults",
                    arguments: ["read", "/Library/Preferences/com.apple.AssetCache.plist", "LocalSubnetsOnly"],
                    timeout: 4
                )
                return out.exitCode == 0 ? Self.parseBoolJSONValue(out.stdout) : nil
            }()

            let cachePath: String = {
                if let raw = plistDict["DataPath"] as? String, !raw.isEmpty {
                    return raw
                }
                return "/Library/Application Support/Apple/AssetCache/Data"
            }()

            let configuredInterface = (plistDict["Interface"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let configuredListenRangesOnly = plistDict["ListenRangesOnly"].flatMap { Self.parseBoolJSONValue($0) }
            let configuredListenRanges: [ContentCacheIPRange] = {
                guard let arr = plistDict["ListenRanges"] as? [[String: Any]] else { return [] }
                return arr.compactMap { entry in
                    guard let first = entry["first"] as? String, let last = entry["last"] as? String else { return nil }
                    return ContentCacheIPRange(first: first, last: last)
                }
            }()

            // Check BOTH bridge0 (Thunderbolt Bridge) AND bridge100 (Internet Sharing NAT)
            var activeBridges: [String] = []
            for bName in ["bridge0", "bridge100"] {
                let bOut = Self.runSyncCommand(executable: "/sbin/ifconfig", arguments: [bName], timeout: 3)
                if bOut.exitCode == 0 && (bOut.stdout.contains("status: active") || bOut.stdout.contains("inet ")) {
                    activeBridges.append(bName)
                }
            }
            let bridgeActive = !activeBridges.isEmpty

            guard statusOut.exitCode == 0, !statusOut.rawStdoutData.isEmpty else {
                let err = statusOut.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return ContentCacheStatus(
                    activated: false,
                    active: false,
                    port: 0,
                    cacheUsedBytes: 0,
                    cacheFreeBytes: 0,
                    bytesReturnedToClients: 0,
                    bytesStoredFromOrigin: 0,
                    cachePath: cachePath,
                    localSubnetsOnly: localSubnetsOnly,
                    thunderboltBridgeActive: bridgeActive,
                    errorMessage: err.isEmpty ? "AssetCacheManagerUtil unavailable on this macOS version." : err,
                    configuredInterface: configuredInterface,
                    configuredListenRangesOnly: configuredListenRangesOnly,
                    configuredListenRanges: configuredListenRanges,
                    activeBridgeInterfaces: activeBridges
                )
            }

            return Self.parseAssetCacheStatusJSON(
                statusOut.rawStdoutData,
                cachePath: cachePath,
                localSubnetsOnly: localSubnetsOnly,
                thunderboltBridgeActive: bridgeActive,
                configuredInterface: configuredInterface,
                configuredListenRangesOnly: configuredListenRangesOnly,
                configuredListenRanges: configuredListenRanges,
                activeBridgeInterfaces: activeBridges
            )
        }.value
    }

    nonisolated static func parseAssetCacheStatusJSON(
        _ data: Data,
        cachePath: String = "/Library/Application Support/Apple/AssetCache/Data",
        localSubnetsOnly: Bool? = nil,
        thunderboltBridgeActive: Bool = false,
        configuredInterface: String? = nil,
        configuredListenRangesOnly: Bool? = nil,
        configuredListenRanges: [ContentCacheIPRange] = [],
        activeBridgeInterfaces: [String] = []
    ) -> ContentCacheStatus {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let res = root["result"] as? [String: Any] else {
            return ContentCacheStatus(
                activated: false,
                active: false,
                port: 0,
                cacheUsedBytes: 0,
                cacheFreeBytes: 0,
                bytesReturnedToClients: 0,
                bytesStoredFromOrigin: 0,
                cachePath: cachePath,
                localSubnetsOnly: localSubnetsOnly,
                thunderboltBridgeActive: thunderboltBridgeActive,
                errorMessage: "Unable to parse AssetCacheManagerUtil status JSON."
            )
        }

        let activated = parseBoolJSONValue(res["Activated"]) ?? false
        let active = parseBoolJSONValue(res["Active"]) ?? false
        let port = (res["Port"] as? NSNumber)?.intValue ?? 0
        let used = (res["CacheUsed"] as? NSNumber)?.int64Value ?? 0
        let free = (res["CacheFree"] as? NSNumber)?.int64Value ?? 0
        let returned = (res["TotalBytesReturnedToClients"] as? NSNumber)?.int64Value ?? 0
        let origin = (res["TotalBytesStoredFromOrigin"] as? NSNumber)?.int64Value ?? 0
        let startupStatus = (res["StartupStatus"] as? String) ?? ""
        let registrationStatus = (res["RegistrationStatus"] as? NSNumber)?.intValue ?? 0
        let registrationResponseCode = (res["RegistrationResponseCode"] as? NSNumber)?.intValue
        let registrationError = (res["RegistrationError"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let privateAddresses = (res["PrivateAddresses"] as? [String]) ?? []
        let publicAddress = (res["PublicAddress"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        return ContentCacheStatus(
            activated: activated,
            active: active,
            port: port,
            cacheUsedBytes: used,
            cacheFreeBytes: free,
            bytesReturnedToClients: returned,
            bytesStoredFromOrigin: origin,
            cachePath: cachePath,
            localSubnetsOnly: localSubnetsOnly,
            thunderboltBridgeActive: thunderboltBridgeActive,
            errorMessage: nil,
            startupStatus: startupStatus,
            registrationStatus: registrationStatus,
            registrationResponseCode: registrationResponseCode,
            registrationError: (registrationError?.isEmpty == false) ? registrationError : nil,
            privateAddresses: privateAddresses,
            publicAddress: (publicAddress?.isEmpty == false) ? publicAddress : nil,
            configuredInterface: configuredInterface,
            configuredListenRangesOnly: configuredListenRangesOnly,
            configuredListenRanges: configuredListenRanges,
            activeBridgeInterfaces: activeBridgeInterfaces
        )
    }

    nonisolated private static func runAssetCacheAction(
        zeroPromptArgs: [String],
        fallbackShell: String,
        prompt: String
    ) async -> SyncCommandOutput {
        if ZeroPromptAuthService.isActive() {
            let zp = await Task.detached(priority: .userInitiated) {
                ZeroPromptAuthService.runWhitelisted(mode: "--asset-cache", arguments: zeroPromptArgs)
            }.value
            return SyncCommandOutput(exitCode: zp.exitCode, stdout: zp.output, stderr: "", rawStdoutData: Data(zp.output.utf8))
        }
        return await runPrivilegedShellCommand(fallbackShell, prompt: prompt)
    }

    nonisolated func activateContentCache() async -> (success: Bool, message: String) {
        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["activate"],
            fallbackShell: "/usr/bin/AssetCacheManagerUtil activate",
            prompt: "Yes Restore & Backup needs administrator permission to activate macOS Content Caching."
        )
        if res.exitCode == 0 {
            return (true, "Host macOS Content Caching activated.")
        }
        let rawErr = Self.formatPrivilegedError(res, fallback: "Failed to activate Content Caching.")
        // On Code=60 / Active=YES timeout, pull the live daemon registration error immediately so the technician sees the real cause!
        let diagStatus = await fetchContentCacheStatus()
        if let diagnosis = diagStatus.humanReadableDiagnosis, !diagnosis.isEmpty {
            return (false, "\(diagnosis) [Raw: \(rawErr)]")
        }
        return (false, rawErr)
    }

    nonisolated func deactivateContentCache() async -> (success: Bool, message: String) {
        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["deactivate"],
            fallbackShell: "/usr/bin/AssetCacheManagerUtil deactivate",
            prompt: "Yes Restore & Backup needs administrator permission to deactivate macOS Content Caching."
        )
        if res.exitCode == 0 {
            return (true, "Host macOS Content Caching stopped.")
        }
        return (false, Self.formatPrivilegedError(res, fallback: "Failed to deactivate Content Caching."))
    }

    nonisolated func configureThunderboltBridgeCaching() async -> (success: Bool, message: String) {
        let cmd = "/usr/bin/defaults write /Library/Preferences/com.apple.AssetCache.plist LocalSubnetsOnly -bool false && /usr/bin/AssetCacheManagerUtil reloadSettings"
        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["enable-tb-bridge"],
            fallbackShell: cmd,
            prompt: "Yes Restore & Backup needs administrator permission to enable Content Caching over Thunderbolt Bridge / Internet Sharing (LocalSubnetsOnly = false)."
        )
        if res.exitCode == 0 {
            return (true, "Enabled Thunderbolt Bridge / NAT caching (LocalSubnetsOnly = false) and reloaded AssetCache settings.")
        }
        return (false, Self.formatPrivilegedError(res, fallback: "Failed updating AssetCache Thunderbolt Bridge settings."))
    }

    nonisolated func bindContentCacheToInterface(_ iface: HostIPv4InterfaceInfo) async -> (success: Bool, message: String) {
        let plist = "/Library/Preferences/com.apple.AssetCache.plist"
        let fallbackCmd = [
            "/usr/bin/defaults write \(plist) Interface -string \(Self.shellQuote(iface.interfaceName))",
            "/usr/bin/defaults write \(plist) LocalSubnetsOnly -bool false",
            "(/usr/bin/defaults delete \(plist) PublicRanges 2>/dev/null || true)",
            "/usr/bin/defaults write \(plist) ListenRangesOnly -bool true",
            "(/usr/libexec/PlistBuddy -c 'Delete :ListenRanges' \(plist) 2>/dev/null || true)",
            "/usr/libexec/PlistBuddy -c 'Add :ListenRanges array' \(plist)",
            "/usr/libexec/PlistBuddy -c 'Add :ListenRanges:0 dict' \(plist)",
            "/usr/libexec/PlistBuddy -c 'Add :ListenRanges:0:type string IPv4' \(plist)",
            "/usr/libexec/PlistBuddy -c 'Add :ListenRanges:0:first string \(iface.rangeStart)' \(plist)",
            "/usr/libexec/PlistBuddy -c 'Add :ListenRanges:0:last string \(iface.rangeEnd)' \(plist)",
            "(/usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true)",
            "(/usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true)",
            "/usr/bin/AssetCacheManagerUtil activate"
        ].joined(separator: " && ")

        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["bind-interface", iface.interfaceName, iface.rangeStart, iface.rangeEnd],
            fallbackShell: fallbackCmd,
            prompt: "Yes Restore & Backup needs administrator permission to bind macOS Content Caching to \(iface.interfaceName) (\(iface.ipAddress)) and activate."
        )
        if res.exitCode == 0 {
            return (true, "Bound Content Caching to \(iface.interfaceName) (\(iface.rangeStart)–\(iface.rangeEnd)) and activated cleanly.")
        }
        let rawErr = Self.formatPrivilegedError(res, fallback: "Failed binding Content Caching to \(iface.interfaceName).")
        let diagStatus = await fetchContentCacheStatus()
        if let diagnosis = diagStatus.humanReadableDiagnosis, !diagnosis.isEmpty {
            return (false, "\(diagnosis) [Raw: \(rawErr)]")
        }
        return (false, rawErr)
    }

    nonisolated func resetContentCacheConfigAndRetry() async -> (success: Bool, message: String) {
        let plist = "/Library/Preferences/com.apple.AssetCache.plist"
        let fallbackCmd = [
            "(/usr/bin/defaults delete \(plist) Interface 2>/dev/null || true)",
            "(/usr/bin/defaults delete \(plist) ListenRangesOnly 2>/dev/null || true)",
            "(/usr/bin/defaults delete \(plist) ListenRanges 2>/dev/null || true)",
            "(/usr/bin/defaults delete \(plist) PublicRanges 2>/dev/null || true)",
            "/usr/bin/defaults write \(plist) LocalSubnetsOnly -bool false",
            "(/usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true)",
            "(/usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true)",
            "/usr/bin/AssetCacheManagerUtil activate"
        ].joined(separator: " && ")

        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["reset-config"],
            fallbackShell: fallbackCmd,
            prompt: "Yes Restore & Backup needs administrator permission to reset macOS Content Caching configuration and retry activation."
        )
        if res.exitCode == 0 {
            return (true, "Reset Content Caching network settings and activated cleanly.")
        }
        let rawErr = Self.formatPrivilegedError(res, fallback: "Failed resetting Content Caching.")
        let diagStatus = await fetchContentCacheStatus()
        if let diagnosis = diagStatus.humanReadableDiagnosis, !diagnosis.isEmpty {
            return (false, "\(diagnosis) [Raw: \(rawErr)]")
        }
        return (false, rawErr)
    }

    nonisolated func moveContentCache(toDrive drivePath: String) async -> (success: Bool, message: String) {
        let targetDir = Self.canonicalAssetCacheDataPath(forDrive: drivePath)
        let cmd = "/bin/mkdir -p \(Self.shellQuote(targetDir)) && /usr/bin/AssetCacheManagerUtil moveCacheTo \(Self.shellQuote(targetDir))"
        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["moveCacheTo", targetDir],
            fallbackShell: cmd,
            prompt: "Yes Restore & Backup needs administrator permission to move macOS Content Cache storage to \(targetDir)."
        )
        if res.exitCode == 0 {
            return (true, "Moved Host Content Cache storage to \(targetDir).")
        }
        return (false, Self.formatPrivilegedError(res, fallback: "Failed moving Content Cache to \(targetDir)."))
    }

    nonisolated func flushSharedContentCache() async -> (success: Bool, message: String) {
        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["flushSharedCache"],
            fallbackShell: "/usr/bin/AssetCacheManagerUtil flushSharedCache",
            prompt: "Yes Restore & Backup needs administrator permission to flush the shared macOS Content Cache."
        )
        if res.exitCode == 0 {
            return (true, "Flushed shared Content Cache cleanly.")
        }
        return (false, Self.formatPrivilegedError(res, fallback: "Failed flushing shared Content Cache."))
    }

    // MARK: - Shell & Privileged Execution Helpers

    nonisolated private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated private static func escapeForAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    nonisolated private static func formatPrivilegedError(_ res: SyncCommandOutput, fallback: String) -> String {
        let err = [res.stderr, res.stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if err.localizedCaseInsensitiveContains("user canceled") || err.contains("-128") {
            return "Administrator prompt canceled."
        }
        return err.isEmpty ? fallback : err
    }

    nonisolated static func runPrivilegedShellCommand(
        _ shellCommand: String,
        prompt: String
    ) async -> SyncCommandOutput {
        await Task.detached(priority: .userInitiated) {
            let escapedCmd = escapeForAppleScript(shellCommand)
            let escapedPrompt = escapeForAppleScript(prompt)
            let script = "do shell script \"\(escapedCmd)\" with prompt \"\(escapedPrompt)\" with administrator privileges"
            return Self.runSyncCommand(
                executable: "/usr/bin/osascript",
                arguments: ["-e", script],
                timeout: 60
            )
        }.value
    }

    nonisolated struct SyncCommandOutput: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let rawStdoutData: Data
    }

    nonisolated private static func runSyncCommand(
        executable: String,
        arguments: [String],
        timeout: TimeInterval
    ) -> SyncCommandOutput {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return SyncCommandOutput(exitCode: -1, stdout: "", stderr: error.localizedDescription, rawStdoutData: Data())
        }

        let outDataBox = OSAllocatedUnfairLock(initialState: Data())
        let errDataBox = OSAllocatedUnfairLock(initialState: Data())

        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            outDataBox.withLock { $0 = data }
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            errDataBox.withLock { $0 = data }
            readGroup.leave()
        }

        let waitSem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            proc.waitUntilExit()
            waitSem.signal()
        }

        var didTimeout = false
        if waitSem.wait(timeout: .now() + timeout) == .timedOut {
            didTimeout = true
            proc.terminate()
            if waitSem.wait(timeout: .now() + 1) == .timedOut && proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
                _ = waitSem.wait(timeout: .now() + 1)
            }
        }
        _ = readGroup.wait(timeout: .now() + 2)

        let outData = outDataBox.withLock { $0 }
        let errData = errDataBox.withLock { $0 }
        let exitCode: Int32 = proc.isRunning ? -15 : (didTimeout ? -15 : proc.terminationStatus)

        return SyncCommandOutput(
            exitCode: exitCode,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? "",
            rawStdoutData: outData
        )
    }

    // MARK: - Embedded Minimal Fallback Catalog (Apple Support 120694 Accurate)

    nonisolated static let fallbackCatalog: [AppleSiliconMacModel] = [
        AppleSiliconMacModel(
            modelIdentifier: "MacBookAir10,1",
            marketingName: "MacBook Air (M1, 2020)",
            family: "MacBook Air",
            chipFamily: "M1",
            year: 2020,
            minOSMajor: 11,
            formFactor: "laptop",
            dfuPortLocation: "Left side — back USB-C port (closest to screen hinge)",
            dfuEntrySteps: "Hold Power + Left Control + Left Option + Right Shift for 10s, then release the 3 keys and keep holding Power."
        ),
        AppleSiliconMacModel(
            modelIdentifier: "MacBookPro18,3",
            marketingName: "MacBook Pro (14-inch, M1 Pro, 2021)",
            family: "MacBook Pro",
            chipFamily: "M1 Pro",
            year: 2021,
            minOSMajor: 12,
            formFactor: "laptop",
            dfuPortLocation: "Left side — back USB-C port (closest to MagSafe 3 / screen hinge)",
            dfuEntrySteps: "Hold Power + Left Control + Left Option + Right Shift for 10s, then release the 3 keys and keep holding Power."
        ),
        AppleSiliconMacModel(
            modelIdentifier: "Macmini9,1",
            marketingName: "Mac mini (M1, 2020)",
            family: "Mac mini",
            chipFamily: "M1",
            year: 2020,
            minOSMajor: 11,
            formFactor: "desktop",
            dfuPortLocation: "Rear — leftmost USB-C port (closest to Ethernet)",
            dfuEntrySteps: "Unplug power 10s, hold Power while plugging power back in until amber LED / DFU detected."
        )
    ]
}
