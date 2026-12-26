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

    private func terminateWithEscalation(_ proc: Process) {
        guard proc.isRunning else { return }
        let pid = proc.processIdentifier
        proc.terminate()
        if pid > 1 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                if proc.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
    }

    func cancel(id: UUID) -> Bool {
        let proc: Process? = lock.withLock { processes[id] }
        guard let proc, proc.isRunning else { return false }
        terminateWithEscalation(proc)
        return true
    }

    func cancelAll() {
        let active: [Process] = lock.withLock { Array(processes.values) }
        for proc in active where proc.isRunning {
            terminateWithEscalation(proc)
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

    nonisolated struct USBDFUHardwareProbe: Sendable {
        let ecidHex: String
        let cpid: String
        let bdid: String
        let productID: String
        let srtg: String
        let isTrueDFU: Bool
        let isRecovery: Bool
    }

    /// Known Apple Silicon Mac SoC CPIDs (M1/M1 Pro/Max/Ultra, M2/Pro/Max/Ultra, M3/Pro/Max/Ultra, M4/Pro/Max, M5/Pro/Max).
    private nonisolated static let knownAppleSiliconMacCPIDs: Set<String> = [
        "8103", "6000", "6001", "6002",
        "8112", "6020", "6021", "6022",
        "8122", "6030", "6031", "6034",
        "8132", "6040", "6041",
        "8142", "6050", "6051"
    ]

    /// Known non-Mac Apple SoC CPIDs (iPhone/iPad/Watch/Apple TV A-series & S-series, plus Intel T2 8012).
    private nonisolated static let knownNonMacAppleCPIDs: Set<String> = [
        "7000", "7001", "8000", "8001", "8002", "8003", "8004", "8006",
        "8010", "8011", "8012", "8015", "8020", "8027", "8030",
        "8101", "8110", "8120", "8130", "8140", "8301", "8960"
    ]

    nonisolated private static func extractUSBSerialToken(_ key: String, from serialNum: String) -> String {
        let pattern = #"(?i)\b"# + NSRegularExpression.escapedPattern(for: key) + #":([^\s]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return "" }
        let range = NSRange(serialNum.startIndex..<serialNum.endIndex, in: serialNum)
        guard let match = regex.firstMatch(in: serialNum, range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: serialNum) else {
            return ""
        }
        return String(serialNum[r]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    nonisolated private static func isAppleSiliconMacUSBEntry(
        vendor: String,
        product: String,
        name: String,
        serialNum: String,
        cpid: String
    ) -> Bool {
        let isAppleVendor = vendor.contains("0x05ac") || vendor.contains("apple")
        guard isAppleVendor else { return false }

        // Exclude Intel T2 (CPID:8012 / iBridge) and iOS / iPadOS / watchOS / tvOS / Vision devices
        let lowerSerial = serialNum.lowercased()
        let lowerName = name.lowercased()
        let lowerProduct = product.lowercased()
        let lowerCPID = cpid.lowercased().replacingOccurrences(of: "0x", with: "")
        if lowerCPID == "8012" || lowerSerial.contains("cpid:8012") || lowerName.contains("ibridge") {
            return false
        }
        let excludedSubstrings = ["iphone", "ipad", "watch", "apple tv", "appletv", "ipod", "vision", "audioaccessory", "homepod"]
        for excluded in excludedSubstrings {
            if lowerName.contains(excluded) || lowerSerial.contains(excluded) {
                return false
            }
        }

        // If CPID is reported in USB serial_num, exclude known iPhone/iPad/Watch/TV/T2 CPIDs
        // while allowing known Apple Silicon Mac CPIDs (and future unknown M-series CPIDs).
        if !lowerCPID.isEmpty {
            if knownNonMacAppleCPIDs.contains(lowerCPID) {
                return false
            }
            return knownAppleSiliconMacCPIDs.contains(lowerCPID) || lowerName.contains("mac")
        }

        // Fallback when serial_num lacks CPID: accept explicit Mac names or generic Apple DFU/Recovery USB PIDs (0x1227 / 0x1281).
        return lowerName.contains("mac") || lowerProduct.contains("0x1227") || lowerProduct.contains("0x1281")
    }

    nonisolated static func scanUSBDFUHardwareProbes() async -> [USBDFUHardwareProbe] {
        await Task.detached(priority: .utility) {
            let out = Self.runSyncCommand(
                executable: "/usr/sbin/system_profiler",
                arguments: ["SPUSBDataType", "-json"],
                timeout: 8
            )
            guard out.exitCode == 0, let data = out.stdout.data(using: .utf8) else {
                return []
            }
            return Self.parseUSBDFUHardwareProbes(fromJSONData: data)
        }.value
    }

    nonisolated static func parseUSBDFUHardwareProbes(fromJSONData data: Data) -> [USBDFUHardwareProbe] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let buses = root["SPUSBDataType"] as? [[String: Any]] else {
            return []
        }
        var probes: [USBDFUHardwareProbe] = []

        func walk(_ items: [[String: Any]]) {
            for item in items {
                let vendor = (item["vendor_id"] as? String ?? "").lowercased()
                let productRaw = (item["product_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let productLower = productRaw.lowercased()
                let name = (item["_name"] as? String ?? "")
                let nameLower = name.lowercased()
                let serialNum = (item["serial_num"] as? String ?? "")

                let cpid = extractUSBSerialToken("CPID", from: serialNum).uppercased()
                let bdid = extractUSBSerialToken("BDID", from: serialNum).uppercased()
                let rawECID = extractUSBSerialToken("ECID", from: serialNum)
                let srtg = extractUSBSerialToken("SRTG", from: serialNum)

                let isDFU = productLower.contains("0x1227") || nameLower.contains("dfu")
                let isRecovery = !isDFU && (productLower.contains("0x1281") || nameLower.contains("recovery"))

                if (isDFU || isRecovery) && isAppleSiliconMacUSBEntry(
                    vendor: vendor,
                    product: productLower,
                    name: nameLower,
                    serialNum: serialNum,
                    cpid: cpid
                ) {
                    let normalizedECID = rawECID.isEmpty ? "" : ECIDNormalizer.hex16(rawECID)
                    probes.append(
                        USBDFUHardwareProbe(
                            ecidHex: normalizedECID,
                            cpid: cpid,
                            bdid: bdid,
                            productID: productRaw,
                            srtg: srtg,
                            isTrueDFU: isDFU,
                            isRecovery: isRecovery
                        )
                    )
                }

                if let nested = item["_items"] as? [[String: Any]] {
                    walk(nested)
                }
            }
        }

        walk(buses)
        return probes
    }

    nonisolated static func scanNativeUSBDFUCounts() async -> (dfu: Int, recovery: Int) {
        let probes = await scanUSBDFUHardwareProbes()
        var dfu = 0
        var recovery = 0
        for probe in probes {
            if probe.isTrueDFU {
                dfu += 1
            } else if probe.isRecovery {
                recovery += 1
            }
        }
        return (dfu, recovery)
    }

    nonisolated static func parseNativeUSBDFUCounts(fromJSONData data: Data) -> (dfu: Int, recovery: Int) {
        let probes = parseUSBDFUHardwareProbes(fromJSONData: data)
        var dfu = 0
        var recovery = 0
        for probe in probes {
            if probe.isTrueDFU {
                dfu += 1
            } else if probe.isRecovery {
                recovery += 1
            }
        }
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
        let shellCmd = "\(Self.shellQuote(helperPath)) \(action.rawValue) --rid \(clampedRID)"
        let promptMsg = "Yes Restore & Backup needs administrator permission to send Apple USB-PD \(action == .enterDFU ? "DFU" : "Restart") signal over USB-C Port RID \(clampedRID)."
        let res: SyncCommandOutput
        if ZeroPromptAuthService.isActive(),
           ZeroPromptAuthService.currentBundleCompatibilityIssue() == nil {
            let zp = await Task.detached(priority: .userInitiated) {
                ZeroPromptAuthService.runWhitelisted(
                    mode: "--vdm",
                    arguments: [helperPath, action.rawValue, "--rid", "\(clampedRID)"]
                )
            }.value
            if zp.exitCode == 126 {
                res = await Self.runPrivilegedShellCommand(shellCmd, prompt: promptMsg)
            } else {
                res = SyncCommandOutput(exitCode: zp.exitCode, stdout: zp.output, stderr: "", rawStdoutData: Data(zp.output.utf8))
            }
        } else {
            res = await Self.runPrivilegedShellCommand(shellCmd, prompt: promptMsg)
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
        let usbProbes = await Self.scanUSBDFUHardwareProbes()
        let nativeCounts = (
            dfu: usbProbes.filter(\.isTrueDFU).count,
            recovery: usbProbes.filter(\.isRecovery).count
        )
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

            // Index native USB hardware probes by normalized ECID (H-19 / M-16)
            var probeByCanonicalECID: [String: USBDFUHardwareProbe] = [:]
            for probe in usbProbes {
                let key = ECIDNormalizer.canonicalKey(probe.ecidHex)
                if !key.isEmpty {
                    probeByCanonicalECID[key] = probe
                }
            }

            var devices: [AppleSiliconDevice] = []
            var seenCanonicalECIDs = Set<String>()
            var ignoredCount = 0

            for entry in rawEntries {
                let canonicalECID = ECIDNormalizer.canonicalKey(entry.ecid)
                if !canonicalECID.isEmpty && !seenCanonicalECIDs.insert(canonicalECID).inserted {
                    continue
                }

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
                let usbProbe = canonicalECID.isEmpty ? nil : probeByCanonicalECID[canonicalECID]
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
                        matchedModel: matched,
                        usbCPID: usbProbe?.cpid ?? "",
                        usbBDID: usbProbe?.bdid ?? "",
                        usbProductID: usbProbe?.productID ?? "",
                        usbSRTG: usbProbe?.srtg ?? ""
                    )
                )
            }

            devices.sort { ECIDNormalizer.canonicalKey($0.ecid) < ECIDNormalizer.canonicalKey($1.ecid) }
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
        } else if let normalized = outputMap.first(where: { ECIDNormalizer.matches($0.key, ecid) })?.value as? [String: Any] {
            deviceDict = normalized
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
                        isValidManifest: manifest != nil,
                        supportedBuildIdentities: manifest?.supportedBuildIdentities ?? []
                    )
                )
            }

            results.sort { lhs, rhs in
                let lv = lhs.productVersion ?? ""
                let rv = rhs.productVersion ?? ""
                if lv != rv {
                    return lv.compare(rv, options: .numeric) == .orderedDescending
                }
                let lb = lhs.buildVersion ?? ""
                let rb = rhs.buildVersion ?? ""
                if lb != rb {
                    return lb.compare(rb, options: .numeric) == .orderedDescending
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
        let supportedBuildIdentities: [IPSWBuildIdentity]

        init(
            productVersion: String,
            buildVersion: String,
            supportedProductTypes: [String],
            supportedBuildIdentities: [IPSWBuildIdentity] = []
        ) {
            self.productVersion = productVersion
            self.buildVersion = buildVersion
            self.supportedProductTypes = supportedProductTypes
            self.supportedBuildIdentities = supportedBuildIdentities
        }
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
        let identities = DFUFirmwareEngineService.parseBuildIdentities(fromBuildManifestData: data)
        guard !version.isEmpty || !build.isEmpty || !supported.isEmpty || !identities.isEmpty else {
            return nil
        }
        return IPSWManifestSummary(
            productVersion: version,
            buildVersion: build,
            supportedProductTypes: supported,
            supportedBuildIdentities: identities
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
            let expectedParent = Self.ipswDirectoryURL(forDrive: drivePath)
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            let targetPath = ipsw.fileURL
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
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
            guard let rawFwURL = dict["FirmwareURL"] as? String,
                  let fwURL = DFUFirmwareEngineService.normalizedAppleCDNURL(rawFwURL),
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
            let verCmp = lhs.productVersion.compare(rhs.productVersion, options: .numeric)
            if verCmp != .orderedSame {
                return verCmp == .orderedDescending
            }
            let buildCmp = lhs.buildVersion.compare(rhs.buildVersion, options: .numeric)
            if buildCmp != .orderedSame {
                return buildCmp == .orderedDescending
            }
            return lhs.fileName.localizedCaseInsensitiveCompare(rhs.fileName) == .orderedAscending
        }
    }

    nonisolated func downloadOfficialIPSW(
        entry: OfficialIPSWFeedEntry,
        toDrive drivePath: String,
        jobID: UUID,
        onLine: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async -> (success: Bool, finalURL: URL?, message: String) {
        guard let normalizedDownloadURL = DFUFirmwareEngineService.normalizedAppleCDNURL(entry.firmwareURL) else {
            let msg = "Refused download: URL is not an official Apple CDN firmware host (\(entry.firmwareURL))."
            onLine("[ERROR] \(msg)")
            return (false, nil, msg)
        }

        return await withTaskCancellationHandler {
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
                onLine("[INFO] Source: \(normalizedDownloadURL)")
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
                    normalizedDownloadURL
                ]
                proc.standardInput = FileHandle.nullDevice

                let stderrPipe = Pipe()
                let stdoutPipe = Pipe()
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                defer {
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                }

                let lastPercentLock = OSAllocatedUnfairLock(initialState: -1)

                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    guard let chunk = String(data: data, encoding: .utf8) else { return }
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
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    self.processRegistry.register(proc, for: jobID)
                    if Task.isCancelled {
                        _ = self.processRegistry.cancel(id: jobID)
                    }
                    proc.waitUntilExit()
                    self.processRegistry.unregister(for: jobID)
                } catch {
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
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
        } onCancel: {
            _ = self.processRegistry.cancel(id: jobID)
        }
    }

    nonisolated static func streamSHA1Hex(of fileURL: URL) -> String? {
        try? DFUFirmwareEngineService.computeSHA1Hex(of: fileURL)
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

    nonisolated static func diagnoseCfgutilError(
        exitCode: Int32,
        logText: String,
        reachedStep4AtPercent: Double? = nil,
        sawRestoreOSDisconnect: Bool = false,
        sawBootedOSConnect: Bool = false
    ) -> DFUErrorDiagnosis? {
        DFUForensicFaultAnalyzer.diagnose(
            exitCode: exitCode,
            fullEvidenceLog: logText,
            reachedStep4AtPercent: reachedStep4AtPercent,
            sawRestoreOSDisconnect: sawRestoreOSDisconnect,
            sawBootedOSConnect: sawBootedOSConnect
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

    /// Line-buffered byte accumulator preventing broken lines & split UTF-8 characters across pipe read chunks (M-22).
    private nonisolated struct PipeLineBuffer: Sendable {
        private var pending = Data()

        mutating func append(_ chunk: Data) -> [String] {
            guard !chunk.isEmpty else { return [] }
            pending.append(chunk)
            var lines: [String] = []
            var scanStart = pending.startIndex
            while scanStart < pending.endIndex {
                if let delimIdx = pending[scanStart...].firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                    let slice = pending[scanStart..<delimIdx]
                    if !slice.isEmpty {
                        lines.append(String(decoding: slice, as: UTF8.self))
                    }
                    scanStart = pending.index(after: delimIdx)
                } else {
                    break
                }
            }
            if scanStart > pending.startIndex {
                pending.removeSubrange(pending.startIndex..<scanStart)
            }
            // Safety cap for pathological delimiter-less streams
            if pending.count > 262_144 {
                lines.append(String(decoding: pending, as: UTF8.self))
                pending.removeAll(keepingCapacity: true)
            }
            return lines
        }

        mutating func flushRemaining() -> [String] {
            guard !pending.isEmpty else { return [] }
            let line = String(decoding: pending, as: UTF8.self)
            pending.removeAll(keepingCapacity: false)
            return line.isEmpty ? [] : [line]
        }
    }

    nonisolated func runDFUOperation(
        device: AppleSiliconDevice,
        operation: AppleSiliconOperationKind,
        ipsw: IPSWImageInfo?,
        dryRun: Bool,
        jobID: UUID,
        drivePath: String? = nil,
        onForensicLogReady: (@Sendable (String, DFUForensicLogSourceStatus) -> Void)? = nil,
        onRawBatch: (@Sendable ([String]) -> Void)? = nil,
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

        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                let forensicLogger = DFUForensicSessionLogger(
                    ecid: device.ecid,
                    drivePath: drivePath,
                    sessionLabel: operation.cfgutilSubcommand,
                    onBatchEmit: onRawBatch
                )
                onForensicLogReady?(forensicLogger.logFilePath, .cfgutilOnly)

                onLine("======================================================================")
                onLine("  Yes Restore & Backup — Apple Silicon (M-Series) Engine")
                onLine("  Developed by Muhammad Muzammal Ashraf")
                onLine("======================================================================")
                onLine("[INFO] Operation : \(operation.displayTitle)")
                onLine("[INFO] Target    : \(device.displayName) (\(device.displaySubtitle))")
                onLine("[INFO] State     : \(device.bootState.rawValue)")
                onLine("[INFO] IPSW      : \(ipsw?.fileURL.path ?? "Latest signed macOS from Apple")")
                onLine("[INFO] Forensic  : \(forensicLogger.logFilePath)")
                onLine("[INFO] Launching : \(cfgPath) \(args.joined(separator: " "))")
                forensicLogger.append(
                    "Operation=\(operation.cfgutilSubcommand) Target=\(device.deviceType) CPID=\(device.usbCPID) BDID=\(device.usbBDID) State=\(device.bootState.rawValue) IPSW=\(ipsw?.fileURL.path ?? "AppleCDN")",
                    tag: .guardEvent
                )
                onProgress(0.05, "Connecting to Apple Silicon Mac in \(device.bootState.rawValue)...")

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: cfgPath)
                proc.arguments = args
                proc.standardInput = FileHandle.nullDevice

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                defer {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                }

                let restoreStartedAt = Date()
                // M-15: Revive only flashes small boot/RecoveryOS payloads (~200-600 MB), NOT the full 15 GB IPSW.
                let expectedIPSWBytes: UInt64? = (operation == .dfuRevive)
                    ? nil
                    : ipsw.map { UInt64(max(0, $0.sizeBytes)) }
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
                        forensicSourceStatus: DFUForensicLogSourceStatus.cfgutilOnly,
                        lastANRILoggedBytes: UInt64(0),
                        lastANRILoggedAt: Date.distantPast,
                        lastTelemetryAt: restoreStartedAt
                    )
                )

                let stdoutLineBuf = OSAllocatedUnfairLock(initialState: PipeLineBuffer())
                let stderrLineBuf = OSAllocatedUnfairLock(initialState: PipeLineBuffer())

                let handleAMRestoreLine: @Sendable (String) -> Void = { rawLine in
                    forensicLogger.append(rawLine, tag: .amRestore)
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

                let handleRawUnifiedLine: @Sendable (String) -> Void = { rawLine in
                    forensicLogger.append(rawLine, tag: .unified)
                    let upgraded: DFUForensicLogSourceStatus? = progressLock.withLock { state in
                        if state.forensicSourceStatus == .cfgutilOnly {
                            state.forensicSourceStatus = .unifiedLogFallback
                            return .unifiedLogFallback
                        }
                        return nil
                    }
                    if let upgraded {
                        onForensicLogReady?(forensicLogger.logFilePath, upgraded)
                    }
                }

                let handleUnifiedLogLine: @Sendable (String) -> Void = { rawLine in
                    let update: AMRestoreProgressUpdate? = progressLock.withLock { state in
                        guard let parsed = state.unifiedParser.consumeLogLine(rawLine) else { return nil }
                        // Keep unified parser state transitions (sawRestoreOSDisconnect / sawBootedOSConnect) up to date
                        // even when Layer 1 AMRestore host.log is driving UI progress!
                        guard !state.liveAMRestoreActive else { return nil }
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
                    let shouldLogANRI: Bool = progressLock.withLock { state in
                        let now = Date()
                        let deltaBytes = txBytes >= state.lastANRILoggedBytes ? (txBytes - state.lastANRILoggedBytes) : txBytes
                        if deltaBytes >= 50_000_000 || now.timeIntervalSince(state.lastANRILoggedAt) >= 5.0 {
                            state.lastANRILoggedBytes = txBytes
                            state.lastANRILoggedAt = now
                            return true
                        }
                        return false
                    }
                    if shouldLogANRI {
                        forensicLogger.append(
                            "\(iface) tx=\(DeviceServiceUnifiedLogParser.formatGB(txBytes)) (\(txBytes) bytes) t=+\(String(format: "%.1f", elapsed))s",
                            tag: .anri
                        )
                    }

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
                        progressLock.withLock { state in
                            state.forensicSourceStatus = .hostLogUnredacted
                        }
                        onForensicLogReady?(forensicLogger.logFilePath, .hostLogUnredacted)
                        forensicLogger.append("Attached unredacted AMRestore stream: \(path)", tag: .guardEvent)
                        onLine("[LIVE] Attached to Apple AMRestore telemetry stream: \((path as NSString).lastPathComponent)")
                    },
                    onRawLogLine: handleAMRestoreLine
                )

                let unifiedMonitor = DeviceServiceLiveMonitor(
                    targetECID: device.ecid,
                    startedAt: restoreStartedAt,
                    onLogLine: handleUnifiedLogLine,
                    onInterfaceSample: handleInterfaceSample,
                    onRawUnifiedLine: handleRawUnifiedLine
                )

                let processCfgutilLine: @Sendable (String) -> Void = { raw in
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    forensicLogger.append(trimmed, tag: .cfgutil)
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
                        if state.allLogs.count > 400 {
                            state.allLogs.removeFirst(state.allLogs.count - 400)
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

                // H-22 & M-22: EOF check disables readabilityHandler immediately (preventing 100% CPU busy-loop)
                // and PipeLineBuffer preserves lines & UTF-8 code points split across arbitrary pipe chunks.
                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        let trailing = stdoutLineBuf.withLock { $0.flushRemaining() }
                        for line in trailing { processCfgutilLine(line) }
                        return
                    }
                    let lines = stdoutLineBuf.withLock { $0.append(data) }
                    for line in lines { processCfgutilLine(line) }
                }
                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        let trailing = stderrLineBuf.withLock { $0.flushRemaining() }
                        for line in trailing { processCfgutilLine(line) }
                        return
                    }
                    let lines = stderrLineBuf.withLock { $0.append(data) }
                    for line in lines { processCfgutilLine(line) }
                }

                var heartbeatTask: Task<Void, Never>?
                do {
                    let exitCode: Int32 = try await withCheckedThrowingContinuation { continuation in
                        let resumed = OSAllocatedUnfairLock(initialState: false)
                        proc.terminationHandler = { finishedProc in
                            let shouldResume = resumed.withLock { flag -> Bool in
                                if flag { return false }
                                flag = true
                                return true
                            }
                            if shouldResume {
                                continuation.resume(returning: finishedProc.terminationStatus)
                            }
                        }

                        do {
                            try proc.run()
                            try? stdoutPipe.fileHandleForWriting.close()
                            try? stderrPipe.fileHandleForWriting.close()
                            self.processRegistry.register(proc, for: jobID)
                            if Task.isCancelled {
                                _ = self.processRegistry.cancel(id: jobID)
                            }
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
                                        let hb = String(format: "[HEARTBEAT] Restore active (cfgutil PID %d • %dm %02ds elapsed%@) — %@ (Do NOT unplug USB-C)", runningPID, mins, secs, xferSuffix, stepLabel)
                                        forensicLogger.append(hb, tag: .guardEvent)
                                        onLine(hb)
                                        onProgress(prog, stepLabel)
                                    }
                                }
                            }
                        } catch {
                            try? stdoutPipe.fileHandleForWriting.close()
                            try? stderrPipe.fileHandleForWriting.close()
                            let shouldResume = resumed.withLock { flag -> Bool in
                                if flag { return false }
                                flag = true
                                return true
                            }
                            if shouldResume {
                                continuation.resume(throwing: error)
                            }
                        }
                    }

                    heartbeatTask?.cancel()
                    unifiedMonitor.stop()
                    liveTailer.stop()
                    self.processRegistry.unregister(for: jobID)

                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    let tailOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let tailErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    if !tailOut.isEmpty {
                        let lines = stdoutLineBuf.withLock { $0.append(tailOut) }
                        for line in lines { processCfgutilLine(line) }
                    }
                    if !tailErr.isEmpty {
                        let lines = stderrLineBuf.withLock { $0.append(tailErr) }
                        for line in lines { processCfgutilLine(line) }
                    }
                    for line in stdoutLineBuf.withLock({ $0.flushRemaining() }) { processCfgutilLine(line) }
                    for line in stderrLineBuf.withLock({ $0.flushRemaining() }) { processCfgutilLine(line) }

                    forensicLogger.append("cfgutil exited with code \(exitCode)", tag: .guardEvent)
                    forensicLogger.flush()
                    let fullEvidence = forensicLogger.buildFullEvidenceSnapshot()
                    forensicLogger.close()

                    let snapshot = progressLock.withLock { state in
                        (
                            lastError: state.lastError,
                            progress: state.progress,
                            sawRestoreOSDisconnect: state.unifiedParser.sawRestoreOSDisconnect,
                            sawBootedOSConnect: state.unifiedParser.sawBootedOSConnect
                        )
                    }

                    if exitCode == 0 {
                        onProgress(1.0, operation == .dfuRestore ? "Restored to clean 'Hello' screen" : "Revive completed")
                        let okMsg = operation == .dfuRestore
                            ? "DFU Restore succeeded for \(device.displayName) — Mac is booting into the clean 'Hello' Setup Assistant."
                            : "DFU Revive succeeded for \(device.displayName) — firmware & RecoveryOS repaired with user data preserved."
                        onLine("[OK] \(okMsg)")
                        return (0, okMsg, nil)
                    } else {
                        let failMsg = snapshot.lastError.isEmpty
                            ? "cfgutil \(operation.cfgutilSubcommand) failed with exit code \(exitCode)."
                            : snapshot.lastError
                        onLine("[ERROR] \(failMsg)")
                        let diag = Self.diagnoseCfgutilError(
                            exitCode: exitCode,
                            logText: fullEvidence + "\n" + failMsg,
                            reachedStep4AtPercent: snapshot.progress,
                            sawRestoreOSDisconnect: snapshot.sawRestoreOSDisconnect,
                            sawBootedOSConnect: snapshot.sawBootedOSConnect
                        )
                        return (exitCode, failMsg, diag)
                    }
                } catch {
                    heartbeatTask?.cancel()
                    unifiedMonitor.stop()
                    liveTailer.stop()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    self.processRegistry.unregister(for: jobID)
                    let msg = "Failed to start cfgutil: \(error.localizedDescription)"
                    forensicLogger.append(msg, tag: .guardEvent)
                    forensicLogger.flush()
                    forensicLogger.close()
                    onLine("[ERROR] \(msg)")
                    return (1, msg, Self.diagnoseCfgutilError(exitCode: 1, logText: msg))
                }
            }.value
        } onCancel: {
            _ = self.processRegistry.cancel(id: jobID)
        }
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

    static let defaultInternalAssetCacheDataPath = "/Library/Application Support/Apple/AssetCache/Data"
    static let minimumExternalCacheFreeBytes: Int64 = 40_000_000_000 // 40 GB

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

    nonisolated static func isValidIPv4String(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isNumber), UInt8(part) != nil else { return false }
        }
        return true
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

    /// Inspects `ifconfig <name>` carrier link status so idle bridges (`status: inactive`)
    /// are cleanly distinguished from interfaces with a real active peer/carrier (`status: active`).
    nonisolated static func checkInterfaceHasActiveLink(_ name: String, flags: Int32) -> Bool {
        let out = runSyncCommand(executable: "/sbin/ifconfig", arguments: [name], timeout: 3)
        if out.exitCode == 0 {
            let lower = out.stdout.lowercased()
            if lower.contains("status: active") {
                return true
            }
            if lower.contains("status: inactive") || lower.contains("status: no carrier") {
                return false
            }
        }
        // Bridges without an explicit `status: active` carrier line have no connected peer
        if name.lowercased().hasPrefix("bridge") {
            return false
        }
        return (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
    }

    /// Instant in-process `getifaddrs` + `ifconfig` carrier preflight detecting non-RFC 1918 IPs, VPNs,
    /// active vs idle Thunderbolt/Internet Sharing bridges BEFORE calling `AssetCacheManagerUtil activate`
    /// (prevents 60s Code=60 / HTTP 403 timeout mysteries!).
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
        var linkCache: [String: Bool] = [:]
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
            let hasActiveLink: Bool
            if let cached = linkCache[name] {
                hasActiveLink = cached
            } else {
                let checked = checkInterfaceHasActiveLink(name, flags: flags)
                linkCache[name] = checked
                hasActiveLink = checked
            }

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
                    isPrimaryRoute: name == primaryIfName,
                    hasActiveLink: hasActiveLink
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

    /// Safely extracts a top-level JSON dictionary even when macOS CLI tools prepend a human-readable status line.
    nonisolated private static func extractJSONObject(from data: Data) -> [String: Any]? {
        if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return dict
        }
        guard let text = String(data: data, encoding: .utf8),
              let firstBrace = text.firstIndex(of: "{"),
              let lastBrace = text.lastIndex(of: "}"),
              firstBrace < lastBrace else {
            return nil
        }
        let slice = String(text[firstBrace...lastBrace])
        guard let subData = slice.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: subData) as? [String: Any]
    }

    nonisolated static func parseAssetCacheCanActivateJSON(_ data: Data) -> Bool? {
        guard let root = extractJSONObject(from: data), let res = root["result"] else { return nil }
        if let dict = res as? [String: Any] {
            return parseBoolJSONValue(dict["canActivate"] ?? dict["can activate"] ?? dict["CanActivate"])
        }
        return parseBoolJSONValue(res)
    }

    nonisolated static func parseAssetCacheSettingsJSON(_ data: Data) -> [String: Any]? {
        guard let root = extractJSONObject(from: data) else { return nil }
        return root["result"] as? [String: Any]
    }

    nonisolated private static func parseAssetCacheListenRanges(_ raw: Any?) -> [ContentCacheIPRange] {
        guard let arr = raw as? [[String: Any]] else { return [] }
        return arr.compactMap { entry in
            guard let first = entry["first"] as? String,
                  let last = entry["last"] as? String,
                  !first.isEmpty, !last.isEmpty else { return nil }
            return ContentCacheIPRange(first: first, last: last)
        }
    }

    nonisolated static func parseAssetCacheAlerts(_ raw: Any?) -> [String] {
        guard let list = raw as? [Any] else { return [] }
        var out: [String] = []
        for item in list {
            if let s = item as? String {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { out.append(trimmed) }
            } else if let dict = item as? [String: Any] {
                if let msg = stringifyJSONValue(dict["localizedDescription"] ?? dict["message"] ?? dict["description"] ?? dict["alert"]),
                   !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    out.append(msg.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    let cls = stringifyJSONValue(dict["className"] ?? dict["type"] ?? dict["code"]) ?? "Alert"
                    var detailParts: [String] = []
                    if let details = dict["details"] as? [String: Any] {
                        for (k, v) in details.sorted(by: { $0.key < $1.key }) {
                            if let sv = stringifyJSONValue(v), !sv.isEmpty {
                                detailParts.append("\(k)=\(sv)")
                            }
                        }
                    } else if let detailStr = stringifyJSONValue(dict["details"]), !detailStr.isEmpty {
                        detailParts.append(detailStr)
                    }
                    if let pathStr = stringifyJSONValue(dict["path"]), !pathStr.isEmpty {
                        detailParts.append(pathStr)
                    }
                    let summary = detailParts.isEmpty ? cls : "\(cls): \(detailParts.joined(separator: ", "))"
                    out.append(summary)
                }
            }
        }
        return out
    }

    /// Reads world-readable `/Library/Preferences/SystemConfiguration/com.apple.nat.plist`
    /// to surface Internet Sharing NAT status without requiring root privileges.
    nonisolated static func inspectInternetSharingNAT() -> (enabled: Bool, primaryInterface: String?, devices: [String]) {
        let natURL = URL(fileURLWithPath: "/Library/Preferences/SystemConfiguration/com.apple.nat.plist")
        guard let data = try? Data(contentsOf: natURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let nat = plist["NAT"] as? [String: Any] else {
            return (false, nil, [])
        }
        let enabled = parseBoolJSONValue(nat["Enabled"]) ?? false
        let primaryDict = nat["PrimaryInterface"] as? [String: Any]
        let dev = (primaryDict?["Device"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let readable = (primaryDict?["PrimaryUserReadable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryLabel: String?
        if let dev, !dev.isEmpty {
            if let readable, !readable.isEmpty, readable != dev {
                primaryLabel = "\(readable) (\(dev))"
            } else {
                primaryLabel = dev
            }
        } else if let readable, !readable.isEmpty {
            primaryLabel = readable
        } else {
            primaryLabel = nil
        }
        let devices = (nat["SharingDevices"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return (enabled, primaryLabel, devices)
    }

    /// Distinguishes bridges with a live connected peer (`status: active`) from bridges that merely
    /// hold a static/NAT IPv4 address while idle (`status: inactive`).
    nonisolated static func inspectBridgeInterfaces() -> (active: [String], idle: [String]) {
        var active: [String] = []
        var idle: [String] = []
        for bName in ["bridge0", "bridge100"] {
            let bOut = runSyncCommand(executable: "/sbin/ifconfig", arguments: [bName], timeout: 3)
            guard bOut.exitCode == 0 else { continue }
            let lower = bOut.stdout.lowercased()
            if lower.contains("status: active") {
                active.append(bName)
            } else if lower.contains("inet ") {
                idle.append(bName)
            }
        }
        return (active, idle)
    }

    nonisolated private static func standardizedResolvedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    nonisolated private static func extractExternalVolumeRoot(for path: String) -> String {
        let normalized = standardizedResolvedPath(path)
        guard normalized.hasPrefix("/Volumes/") else { return normalized }
        let comps = normalized.split(separator: "/").map(String.init)
        if comps.count >= 2 && comps[0] == "Volumes" {
            return "/Volumes/\(comps[1])"
        }
        return normalized
    }

    nonisolated private static func statfsInfo(forPath path: String) -> (mountPoint: String, fsType: String, availableBytes: Int64)? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        let mountPoint = withUnsafePointer(to: &fs.f_mntonname) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        let fsType = withUnsafePointer(to: &fs.f_fstypename) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MFSNAMELEN)) { String(cString: $0) }
        }
        let avail = Int64(fs.f_bavail) * Int64(fs.f_bsize)
        return (mountPoint, fsType, avail)
    }

    nonisolated private static func checkVolumeOwnershipEnabled(mountPoint: String) -> Bool? {
        let out = runSyncCommand(
            executable: "/usr/sbin/diskutil",
            arguments: ["info", "-plist", mountPoint],
            timeout: 5
        )
        guard out.exitCode == 0, !out.rawStdoutData.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: out.rawStdoutData, format: nil) as? [String: Any] else {
            return nil
        }
        if let globalPerms = plist["GlobalPermissionsEnabled"] {
            return parseBoolJSONValue(globalPerms)
        }
        if let perms = plist["PermissionsEnabled"] {
            return parseBoolJSONValue(perms)
        }
        return nil
    }

    /// Validates an external target volume BEFORE moving Apple Content Cache storage onto it:
    /// verifies real mount point (rejects ghost `/Volumes/` folders), APFS or HFS+ filesystem
    /// (rejects ExFAT/FAT32/NTFS), POSIX ownership enabled, and >= 40 GB free space.
    nonisolated static func validateExternalCacheTarget(drivePath: String) -> (valid: Bool, reason: String?) {
        let trimmed = drivePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, "No external drive path was provided.")
        }
        let fm = FileManager.default
        let volRoot = extractExternalVolumeRoot(for: trimmed)
        guard fm.fileExists(atPath: volRoot) else {
            return (false, "External drive '\(volRoot)' is not mounted or does not exist.")
        }
        guard let fsInfo = statfsInfo(forPath: volRoot) else {
            return (false, "Unable to inspect filesystem mount status for '\(volRoot)'.")
        }
        if Self.standardizedResolvedPath(trimmed).hasPrefix("/Volumes/") && fsInfo.mountPoint == "/" {
            return (false, "'\(volRoot)' is a disconnected ghost folder on the internal boot SSD, not a mounted external volume. Reconnect the drive before moving Content Cache.")
        }

        let fsLower = fsInfo.fsType.lowercased()
        let isSupportedFS = (fsLower == "apfs" || fsLower == "hfs")
        if !isSupportedFS {
            return (false, "Unsupported filesystem '\(fsInfo.fsType)' on \(fsInfo.mountPoint). Apple Content Caching requires APFS or Mac OS Extended (HFS+) — ExFAT, FAT32, and NTFS are rejected by macOS AssetCache.")
        }

        if let ownershipEnabled = checkVolumeOwnershipEnabled(mountPoint: fsInfo.mountPoint), !ownershipEnabled {
            return (false, "POSIX ownership ('Ignore ownership on this volume') is disabled on \(fsInfo.mountPoint). Apple's _assetcache daemon requires ownership enabled. Uncheck 'Ignore ownership on this volume' in Finder Get Info or run: sudo diskutil enableOwnership \(shellQuote(fsInfo.mountPoint)).")
        }

        let volURL = URL(fileURLWithPath: fsInfo.mountPoint)
        let values = try? volURL.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        let standard = Int64(values?.volumeAvailableCapacity ?? 0)
        let important = values?.volumeAvailableCapacityForImportantUsage ?? 0
        let freeBytes: Int64
        if standard > 0 && important > 0 {
            freeBytes = min(standard, important)
        } else if standard > 0 {
            freeBytes = standard
        } else if important > 0 {
            freeBytes = important
        } else {
            freeBytes = fsInfo.availableBytes
        }

        if freeBytes < minimumExternalCacheFreeBytes {
            let fmtFree = ByteCountFormatter.string(fromByteCount: max(0, freeBytes), countStyle: .file)
            return (false, "Insufficient free space on \(fsInfo.mountPoint) (\(fmtFree) available). At least 40 GB free is required for Apple Content Caching.")
        }

        return (true, nil)
    }

    nonisolated func validateExternalCacheTarget(drivePath: String) -> (valid: Bool, reason: String?) {
        Self.validateExternalCacheTarget(drivePath: drivePath)
    }

    /// Validates the currently configured `DataPath` for health issues (unmounted external drive,
    /// ghost `/Volumes/` folder, ExFAT/FAT32/NTFS filesystem, or disabled POSIX ownership).
    nonisolated static func validateCurrentDataPathHealth(cachePath: String) -> (isExternal: Bool, error: String?) {
        let resolvedPath = standardizedResolvedPath(cachePath)
        let isExternal = resolvedPath.hasPrefix("/Volumes/")
        guard isExternal else { return (false, nil) }

        let volRoot = extractExternalVolumeRoot(for: cachePath)
        let fm = FileManager.default
        guard fm.fileExists(atPath: volRoot) else {
            return (true, "External Content Cache volume '\(volRoot)' is unmounted or disconnected (DataPath: \(cachePath)). Reconnect the drive or click 'Reset DataPath to Internal SSD'.")
        }
        guard let fsInfo = statfsInfo(forPath: volRoot) else {
            return (true, "Unable to verify mount status for external Content Cache path '\(cachePath)'.")
        }
        if fsInfo.mountPoint == "/" {
            return (true, "External Content Cache path '\(volRoot)' is a disconnected ghost folder on the internal SSD. Reconnect the external drive or click 'Reset DataPath to Internal SSD'.")
        }
        let fsLower = fsInfo.fsType.lowercased()
        if fsLower != "apfs" && fsLower != "hfs" {
            return (true, "External Content Cache DataPath is on unsupported filesystem '\(fsInfo.fsType)' (\(fsInfo.mountPoint)). Apple Content Caching requires APFS or HFS+.")
        }
        if let ownershipEnabled = checkVolumeOwnershipEnabled(mountPoint: fsInfo.mountPoint), !ownershipEnabled {
            return (true, "External Content Cache volume '\(fsInfo.mountPoint)' has ownership disabled ('Ignore ownership on this volume'). Enable ownership so _assetcache can operate.")
        }
        return (true, nil)
    }

    nonisolated private static func diagnoseCanActivateFailure(dataPath: String, dataPathHealthError: String?, cacheFreeBytes: Int64) -> String {
        let vmOut = runSyncCommand(executable: "/usr/sbin/sysctl", arguments: ["-n", "kern.hv_vmm_present"], timeout: 3)
        if vmOut.exitCode == 0 && vmOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
            return "Running inside a virtual machine (kern.hv_vmm_present = 1). Apple blocks Content Caching activation in VMs."
        }
        let mdmPath = "/Library/Managed Preferences/com.apple.AssetCache.plist"
        if FileManager.default.fileExists(atPath: mdmPath) {
            return "Restricted by MDM configuration profile (\(mdmPath)). Contact your MDM administrator to allow Content Caching."
        }
        if let dpErr = dataPathHealthError, !dpErr.isEmpty {
            return dpErr
        }
        if standardizedResolvedPath(dataPath).hasPrefix("/Volumes/") && !FileManager.default.fileExists(atPath: dataPath) {
            return "Configured external Content Cache DataPath is missing or unmounted: \(dataPath). Click 'Reset DataPath to Internal SSD'."
        }
        let effectiveFree = cacheFreeBytes > 0 ? cacheFreeBytes : hostBootVolumeFreeBytes()
        if effectiveFree > 0 && effectiveFree < 20_000_000_000 {
            let fmt = ByteCountFormatter.string(fromByteCount: effectiveFree, countStyle: .file)
            return "Insufficient free space on cache volume (\(fmt) free). Free at least 20–40 GB before activating Content Caching."
        }
        return "macOS AssetCacheManagerUtil reported canActivate=false (check MDM policies, DataPath mount, and free disk space)."
    }

    nonisolated func fetchContentCacheStatus() async -> ContentCacheStatus {
        async let statusTask = Task.detached(priority: .utility) {
            Self.runSyncCommand(
                executable: "/usr/bin/AssetCacheManagerUtil",
                arguments: ["status", "--json"],
                timeout: 8
            )
        }.value
        async let canActivateTask = Task.detached(priority: .utility) {
            Self.runSyncCommand(
                executable: "/usr/bin/AssetCacheManagerUtil",
                arguments: ["canActivate", "--json"],
                timeout: 6
            )
        }.value
        async let settingsTask = Task.detached(priority: .utility) {
            Self.runSyncCommand(
                executable: "/usr/bin/AssetCacheManagerUtil",
                arguments: ["settings", "--json"],
                timeout: 6
            )
        }.value
        async let envTask = Task.detached(priority: .utility) {
            let nat = Self.inspectInternetSharingNAT()
            let bridges = Self.inspectBridgeInterfaces()
            return (nat, bridges)
        }.value

        let (statusOut, canActivateOut, settingsOut, env) = await (statusTask, canActivateTask, settingsTask, envTask)
        let (natInfo, bridgeInfo) = env

        return await Task.detached(priority: .utility) {
            let settingsDict: [String: Any] = {
                if settingsOut.exitCode == 0, let parsed = Self.parseAssetCacheSettingsJSON(settingsOut.rawStdoutData) {
                    return parsed
                }
                let plistURL = URL(fileURLWithPath: "/Library/Preferences/com.apple.AssetCache.plist")
                if let data = try? Data(contentsOf: plistURL),
                   let parsed = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                    return parsed
                }
                return [:]
            }()

            let localSubnetsOnly: Bool? = {
                if let val = settingsDict["LocalSubnetsOnly"] {
                    return Self.parseBoolJSONValue(val)
                }
                let out = Self.runSyncCommand(
                    executable: "/usr/bin/defaults",
                    arguments: ["read", "/Library/Preferences/com.apple.AssetCache.plist", "LocalSubnetsOnly"],
                    timeout: 4
                )
                return out.exitCode == 0 ? Self.parseBoolJSONValue(out.stdout) : nil
            }()

            let allowSharedCaching: Bool = {
                if let val = settingsDict["AllowSharedCaching"] {
                    return Self.parseBoolJSONValue(val) ?? true
                }
                return true
            }()

            let cachePath: String = {
                if let raw = settingsDict["DataPath"] as? String, !raw.isEmpty {
                    return raw
                }
                return Self.defaultInternalAssetCacheDataPath
            }()

            let configuredInterfaceRaw = (settingsDict["Interface"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let configuredInterface = (configuredInterfaceRaw?.isEmpty == false) ? configuredInterfaceRaw : nil
            let configuredListenRangesOnly = settingsDict["ListenRangesOnly"].flatMap { Self.parseBoolJSONValue($0) }
            let configuredListenRanges = Self.parseAssetCacheListenRanges(settingsDict["ListenRanges"])
            let settingsCacheLimit = (settingsDict["CacheLimit"] as? NSNumber)?.int64Value ?? 0
            let reservedVolumeSpace = (settingsDict["ReservedVolumeSpace"] as? NSNumber)?.int64Value ?? 0

            let bridgeActive = !bridgeInfo.active.isEmpty
            let dpHealth = Self.validateCurrentDataPathHealth(cachePath: cachePath)

            let canActivate: Bool = {
                if let parsed = Self.parseAssetCacheCanActivateJSON(canActivateOut.rawStdoutData) {
                    return parsed
                }
                let combined = (canActivateOut.stdout + "\n" + canActivateOut.stderr)
                if let parsed = Self.parseAssetCacheCanActivateJSON(Data(combined.utf8)) {
                    return parsed
                }
                if combined.localizedCaseInsensitiveContains("cannot be activated") {
                    return false
                }
                return true
            }()

            guard statusOut.exitCode == 0, !statusOut.rawStdoutData.isEmpty else {
                let err = statusOut.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let canActReason = canActivate ? nil : Self.diagnoseCanActivateFailure(
                    dataPath: cachePath,
                    dataPathHealthError: dpHealth.error,
                    cacheFreeBytes: 0
                )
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
                    activeBridgeInterfaces: bridgeInfo.active,
                    canActivate: canActivate,
                    canActivateReason: canActReason,
                    allowSharedCaching: allowSharedCaching,
                    cacheLimitBytes: settingsCacheLimit,
                    reservedVolumeSpaceBytes: reservedVolumeSpace,
                    internetSharingEnabled: natInfo.enabled,
                    internetSharingPrimaryInterface: natInfo.primaryInterface,
                    internetSharingDevices: natInfo.devices,
                    configuredIdleBridgeInterfaces: bridgeInfo.idle,
                    dataPathHealthError: dpHealth.error,
                    dataPathIsExternal: dpHealth.isExternal
                )
            }

            let parsedPreliminary = Self.parseAssetCacheStatusJSON(statusOut.rawStdoutData)
            let canActReason = canActivate ? nil : Self.diagnoseCanActivateFailure(
                dataPath: cachePath,
                dataPathHealthError: dpHealth.error,
                cacheFreeBytes: parsedPreliminary.cacheFreeBytes
            )

            return Self.parseAssetCacheStatusJSON(
                statusOut.rawStdoutData,
                cachePath: cachePath,
                localSubnetsOnly: localSubnetsOnly,
                thunderboltBridgeActive: bridgeActive,
                configuredInterface: configuredInterface,
                configuredListenRangesOnly: configuredListenRangesOnly,
                configuredListenRanges: configuredListenRanges,
                activeBridgeInterfaces: bridgeInfo.active,
                canActivate: canActivate,
                canActivateReason: canActReason,
                allowSharedCaching: allowSharedCaching,
                cacheLimitBytes: settingsCacheLimit,
                reservedVolumeSpaceBytes: reservedVolumeSpace,
                internetSharingEnabled: natInfo.enabled,
                internetSharingPrimaryInterface: natInfo.primaryInterface,
                internetSharingDevices: natInfo.devices,
                configuredIdleBridgeInterfaces: bridgeInfo.idle,
                dataPathHealthError: dpHealth.error,
                dataPathIsExternal: dpHealth.isExternal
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
        activeBridgeInterfaces: [String] = [],
        canActivate: Bool = true,
        canActivateReason: String? = nil,
        allowSharedCaching: Bool = true,
        cacheLimitBytes: Int64 = 0,
        reservedVolumeSpaceBytes: Int64 = 0,
        internetSharingEnabled: Bool = false,
        internetSharingPrimaryInterface: String? = nil,
        internetSharingDevices: [String] = [],
        configuredIdleBridgeInterfaces: [String] = [],
        dataPathHealthError: String? = nil,
        dataPathIsExternal: Bool? = nil,
        locatorReachable: Bool? = nil,
        locatorDetail: String? = nil
    ) -> ContentCacheStatus {
        let effectiveIsExternal = dataPathIsExternal ?? standardizedResolvedPath(cachePath).hasPrefix("/Volumes/")
        guard let root = extractJSONObject(from: data),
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
                errorMessage: "Unable to parse AssetCacheManagerUtil status JSON.",
                configuredInterface: configuredInterface,
                configuredListenRangesOnly: configuredListenRangesOnly,
                configuredListenRanges: configuredListenRanges,
                activeBridgeInterfaces: activeBridgeInterfaces,
                canActivate: canActivate,
                canActivateReason: canActivateReason,
                allowSharedCaching: allowSharedCaching,
                cacheLimitBytes: cacheLimitBytes,
                reservedVolumeSpaceBytes: reservedVolumeSpaceBytes,
                internetSharingEnabled: internetSharingEnabled,
                internetSharingPrimaryInterface: internetSharingPrimaryInterface,
                internetSharingDevices: internetSharingDevices,
                configuredIdleBridgeInterfaces: configuredIdleBridgeInterfaces,
                dataPathHealthError: dataPathHealthError,
                dataPathIsExternal: effectiveIsExternal,
                locatorReachable: locatorReachable,
                locatorDetail: locatorDetail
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
        let cacheStatus = (res["CacheStatus"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let alerts = parseAssetCacheAlerts(res["Alerts"])
        let cacheDetails = res["CacheDetails"] as? [String: Any]
        let macSoftwareCachedBytes = (cacheDetails?["Mac Software"] as? NSNumber)?.int64Value ?? 0
        let totalBytesDropped = (res["TotalBytesDropped"] as? NSNumber)?.int64Value ?? 0
        let statusCacheLimit = (res["CacheLimit"] as? NSNumber)?.int64Value ?? 0
        let effectiveCacheLimit = cacheLimitBytes > 0 ? cacheLimitBytes : statusCacheLimit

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
            activeBridgeInterfaces: activeBridgeInterfaces,
            canActivate: canActivate,
            canActivateReason: canActivateReason,
            cacheStatus: cacheStatus,
            alerts: alerts,
            allowSharedCaching: allowSharedCaching,
            cacheLimitBytes: effectiveCacheLimit,
            reservedVolumeSpaceBytes: reservedVolumeSpaceBytes,
            macSoftwareCachedBytes: macSoftwareCachedBytes,
            totalBytesDropped: totalBytesDropped,
            internetSharingEnabled: internetSharingEnabled,
            internetSharingPrimaryInterface: internetSharingPrimaryInterface,
            internetSharingDevices: internetSharingDevices,
            configuredIdleBridgeInterfaces: configuredIdleBridgeInterfaces,
            dataPathHealthError: dataPathHealthError,
            dataPathIsExternal: effectiveIsExternal,
            locatorReachable: locatorReachable,
            locatorDetail: locatorDetail
        )
    }

    nonisolated private static func buildListenRangesDefaultsArrayArgs(_ ranges: [ContentCacheIPRange]) -> [String] {
        ranges.compactMap { range in
            guard isValidIPv4String(range.first), isValidIPv4String(range.last) else { return nil }
            let xml = "<dict><key>type</key><string>IPv4</string><key>first</key><string>\(range.first)</string><key>last</key><string>\(range.last)</string></dict>"
            return shellQuote(xml)
        }
    }

    private static let assetCachePlistPath = "/Library/Preferences/com.apple.AssetCache.plist"
    private static let assetCacheDefaultsCmd = "/usr/bin/sudo -u _assetcache /usr/bin/defaults"

    private static var assetCacheDeactivatePrefix: [String] {
        [
            "(/usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true)",
            "/bin/sleep 1"
        ]
    }

    private static var assetCachePlistPermsSuffix: [String] {
        [
            "(/usr/sbin/chown _assetcache:_assetcache \(assetCachePlistPath) 2>/dev/null || true)",
            "(/bin/chmod 644 \(assetCachePlistPath) 2>/dev/null || true)"
        ]
    }

    /// Post-write verification against `AssetCacheManagerUtil settings --json` / `status --json`
    /// to catch stale daemon preferences or mismatched bound interface addresses immediately.
    nonisolated static func verifyContentCacheBinding(
        postStatus: ContentCacheStatus,
        expectedInterface: String?,
        expectedIP: String? = nil
    ) -> String? {
        if let expected = expectedInterface, !expected.isEmpty {
            let actual = postStatus.configuredInterface?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if actual != expected {
                let actualLabel = actual.isEmpty ? "Auto/unset" : actual
                let privLabel = postStatus.privateAddresses.isEmpty
                    ? "none"
                    : postStatus.privateAddresses.joined(separator: ", ")
                return "Warning: AssetCache settings --json reports Interface=\(actualLabel) instead of expected '\(expected)' (PrivateAddresses: \(privLabel)). Ensure preferences were written as _assetcache and upgrade the Zero-Prompt runner if installed."
            }
            if let ip = expectedIP, !ip.isEmpty,
               !postStatus.privateAddresses.isEmpty,
               !postStatus.privateAddresses.contains(ip) {
                let privLabel = postStatus.privateAddresses.joined(separator: ", ")
                return "Warning: AssetCache bound Interface=\(expected), but PrivateAddresses reports [\(privLabel)] instead of \(ip)."
            }
            return nil
        } else {
            if let stale = postStatus.configuredInterface?.trimmingCharacters(in: .whitespacesAndNewlines),
               !stale.isEmpty {
                return "Warning: AssetCache settings --json still reports Interface=\(stale) instead of Auto."
            }
            return nil
        }
    }

    nonisolated private static func runAssetCacheAction(
        zeroPromptArgs: [String],
        fallbackShell: String,
        prompt: String,
        timeout: TimeInterval = 90
    ) async -> SyncCommandOutput {
        if ZeroPromptAuthService.isActive(),
           ZeroPromptAuthService.currentBundleCompatibilityIssue() == nil {
            let zpRes = await Task.detached(priority: .userInitiated) {
                Self.runSyncCommand(
                    executable: "/usr/bin/sudo",
                    arguments: ZeroPromptAuthService.zeroPromptSudoArguments(
                        mode: "--asset-cache",
                        arguments: zeroPromptArgs
                    ),
                    timeout: timeout
                )
            }.value
            if zpRes.exitCode != 126 {
                return zpRes
            }
        }
        return await runPrivilegedShellCommand(fallbackShell, prompt: prompt, timeout: timeout)
    }

    nonisolated func activateContentCache() async -> (success: Bool, message: String) {
        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["activate"],
            fallbackShell: "/usr/bin/AssetCacheManagerUtil activate",
            prompt: "Yes Restore & Backup needs administrator permission to activate macOS Content Caching.",
            timeout: 90
        )
        if res.exitCode == 0 {
            return (true, "Host macOS Content Caching activated.")
        }
        let rawErr = Self.formatPrivilegedError(res, fallback: "Failed to activate Content Caching.")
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
            prompt: "Yes Restore & Backup needs administrator permission to deactivate macOS Content Caching.",
            timeout: 90
        )
        if res.exitCode == 0 {
            return (true, "Host macOS Content Caching stopped.")
        }
        return (false, Self.formatPrivilegedError(res, fallback: "Failed to deactivate Content Caching."))
    }

    /// 1-click Adaptive USB-C / Bench Preset:
    /// - `.needsActiveRFC1918Interface`: fails fast with actionable guidance (never waits 60s for HTTP 403).
    /// - `.autoDefaultHost`: clears `Interface`/`ListenRanges*`/`PublicRanges`, enables shared + tethered + cross-subnet caching as `_assetcache`, and activates on Auto.
    /// - `.autoBindActiveRFC1918`: deactivates first, binds the active-carrier RFC 1918 interface + multi-bridge ListenRanges as `_assetcache`, enforces safe volume reserve (60 GB internal / 20 GB external), and activates cleanly.
    nonisolated func configureBenchContentCache(preflight: ContentCacheNetworkPreflight) async -> (success: Bool, message: String) {
        let mode = preflight.adaptiveMode
        if case .needsActiveRFC1918Interface = mode {
            return (false, mode.detailDescription)
        }

        let preStatus = await fetchContentCacheStatus()
        let currentDataPath = preStatus.cachePath.isEmpty ? Self.defaultInternalAssetCacheDataPath : preStatus.cachePath
        let isInternalSSD = !Self.standardizedResolvedPath(currentDataPath).hasPrefix("/Volumes/")
        let reservedBytes: Int64 = isInternalSSD ? 60_000_000_000 : 20_000_000_000
        let reserveGB = reservedBytes / 1_000_000_000
        let plist = Self.assetCachePlistPath
        let acDef = Self.assetCacheDefaultsCmd

        switch mode {
        case .needsActiveRFC1918Interface:
            return (false, mode.detailDescription)

        case .autoDefaultHost(let primaryIface, let primaryIP):
            var cmds: [String] = Self.assetCacheDeactivatePrefix
            cmds.append(contentsOf: [
                "(\(acDef) delete \(plist) Interface 2>/dev/null || true)",
                "(\(acDef) delete \(plist) ListenRangesOnly 2>/dev/null || true)",
                "(\(acDef) delete \(plist) ListenRanges 2>/dev/null || true)",
                "(\(acDef) delete \(plist) PublicRanges 2>/dev/null || true)",
                "\(acDef) write \(plist) AllowSharedCaching -bool true",
                "\(acDef) write \(plist) AllowTetheredCaching -bool true",
                "\(acDef) write \(plist) LocalSubnetsOnly -bool false",
                "\(acDef) write \(plist) PeerLocalSubnetsOnly -bool false",
                "\(acDef) write \(plist) ReservedVolumeSpace -int \(reservedBytes)"
            ])
            cmds.append(contentsOf: Self.assetCachePlistPermsSuffix)
            cmds.append(contentsOf: [
                "(/bin/mkdir -p \(Self.shellQuote(currentDataPath)) 2>/dev/null || true)",
                "(/usr/sbin/chown _assetcache:_assetcache \(Self.shellQuote(currentDataPath)) 2>/dev/null || true)",
                "(/usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true)",
                "/usr/bin/AssetCacheManagerUtil activate"
            ])

            let fallbackCmd = cmds.joined(separator: " && ")
            let res = await Self.runAssetCacheAction(
                zeroPromptArgs: ["configure-bench", "auto", "auto", "\(reservedBytes)"],
                fallbackShell: fallbackCmd,
                prompt: "Yes Restore & Backup needs administrator permission to apply the Adaptive Default Host Content Cache preset (\(primaryIface) = \(primaryIP)) and activate.",
                timeout: 90
            )

            let postStatus = await fetchContentCacheStatus()
            let verifyWarning = Self.verifyContentCacheBinding(postStatus: postStatus, expectedInterface: nil)
            let warnSuffix = verifyWarning.map { " \($0)" } ?? ""

            if res.exitCode == 0 {
                if postStatus.active {
                    return (true, "Adaptive Default Host Content Cache active on port \(postStatus.port) (Auto via \(primaryIface) / \(primaryIP), \(reserveGB) GB volume reserve).\(warnSuffix)")
                }
                if postStatus.lifecycleState == .registrationFailed, let diag = postStatus.humanReadableDiagnosis {
                    return (false, "\(diag)\(warnSuffix)")
                }
                return (true, "Applied Adaptive Default Host Content Cache preset (Auto via \(primaryIface) / \(primaryIP), \(reserveGB) GB reserve) — daemon starting.\(warnSuffix)")
            }

            let rawErr = Self.formatPrivilegedError(res, fallback: "Failed configuring Adaptive Default Host Content Cache preset.")
            if let diagnosis = postStatus.humanReadableDiagnosis, !diagnosis.isEmpty {
                return (false, "\(diagnosis)\(warnSuffix) [Raw: \(rawErr)]")
            }
            return (false, "\(rawErr)\(warnSuffix)")

        case .autoBindActiveRFC1918(let iface, let ifaceIP, _):
            guard iface.range(of: #"^[a-zA-Z0-9]+$"#, options: .regularExpression) != nil else {
                return (false, "Invalid RFC 1918 interface name: \(iface)")
            }

            var ranges: [ContentCacheIPRange] = []
            var seen = Set<String>()
            func addRange(_ first: String, _ last: String) {
                guard Self.isValidIPv4String(first), Self.isValidIPv4String(last) else { return }
                let key = "\(first)-\(last)"
                if seen.insert(key).inserted {
                    ranges.append(ContentCacheIPRange(first: first, last: last))
                }
            }
            // Always include standard macOS Internet Sharing (bridge100) + Thunderbolt Bridge (bridge0) RFC 1918 subnets
            addRange("192.168.2.1", "192.168.2.254")
            addRange("192.168.3.1", "192.168.3.254")
            for lan in preflight.rfc1918LANInterfaces where lan.hasActiveLink {
                addRange(lan.rangeStart, lan.rangeEnd)
            }
            for br in preflight.rfc1918BridgeInterfaces {
                addRange(br.rangeStart, br.rangeEnd)
            }
            for r in preflight.recommendedListenRanges {
                addRange(r.first, r.last)
            }

            let csvRanges = ranges.map { "\($0.first)-\($0.last)" }.joined(separator: ",")
            let xmlArgs = Self.buildListenRangesDefaultsArrayArgs(ranges).joined(separator: " ")

            var cmds: [String] = Self.assetCacheDeactivatePrefix
            cmds.append(contentsOf: [
                "\(acDef) write \(plist) Interface -string \(Self.shellQuote(iface))",
                "\(acDef) write \(plist) AllowSharedCaching -bool true",
                "\(acDef) write \(plist) AllowTetheredCaching -bool true",
                "\(acDef) write \(plist) LocalSubnetsOnly -bool false",
                "\(acDef) write \(plist) PeerLocalSubnetsOnly -bool false",
                "(\(acDef) delete \(plist) PublicRanges 2>/dev/null || true)",
                "\(acDef) write \(plist) ReservedVolumeSpace -int \(reservedBytes)"
            ])
            if !xmlArgs.isEmpty {
                cmds.append("\(acDef) write \(plist) ListenRangesOnly -bool true")
                cmds.append("\(acDef) write \(plist) ListenRanges -array \(xmlArgs)")
            }
            cmds.append(contentsOf: Self.assetCachePlistPermsSuffix)
            cmds.append(contentsOf: [
                "(/bin/mkdir -p \(Self.shellQuote(currentDataPath)) 2>/dev/null || true)",
                "(/usr/sbin/chown _assetcache:_assetcache \(Self.shellQuote(currentDataPath)) 2>/dev/null || true)",
                "(/usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true)",
                "/usr/bin/AssetCacheManagerUtil activate"
            ])

            let fallbackCmd = cmds.joined(separator: " && ")
            let res = await Self.runAssetCacheAction(
                zeroPromptArgs: ["configure-bench", iface, csvRanges, "\(reservedBytes)"],
                fallbackShell: fallbackCmd,
                prompt: "Yes Restore & Backup needs administrator permission to apply the USB-C / Bench Content Cache preset (\(iface) = \(ifaceIP), \(ranges.count) RFC 1918 subnet(s)) and activate.",
                timeout: 90
            )

            let postStatus = await fetchContentCacheStatus()
            let verifyWarning = Self.verifyContentCacheBinding(
                postStatus: postStatus,
                expectedInterface: iface,
                expectedIP: ifaceIP
            )
            let warnSuffix = verifyWarning.map { " \($0)" } ?? ""

            if res.exitCode == 0 {
                if postStatus.active {
                    return (true, "USB-C / Bench Content Cache preset active on port \(postStatus.port) (interface: \(iface) / \(ifaceIP), \(ranges.count) RFC 1918 range(s), \(reserveGB) GB volume reserve).\(warnSuffix)")
                }
                if postStatus.lifecycleState == .registrationFailed, let diag = postStatus.humanReadableDiagnosis {
                    return (false, "\(diag)\(warnSuffix)")
                }
                return (true, "Applied USB-C / Bench Content Cache preset (interface: \(iface) / \(ifaceIP), \(ranges.count) RFC 1918 range(s), \(reserveGB) GB reserve) — daemon starting.\(warnSuffix)")
            }

            let rawErr = Self.formatPrivilegedError(res, fallback: "Failed configuring USB-C / Bench Content Cache preset.")
            if let diagnosis = postStatus.humanReadableDiagnosis, !diagnosis.isEmpty {
                return (false, "\(diagnosis)\(warnSuffix) [Raw: \(rawErr)]")
            }
            return (false, "\(rawErr)\(warnSuffix)")
        }
    }

    nonisolated func configureThunderboltBridgeCaching(preflight: ContentCacheNetworkPreflight? = nil) async -> (success: Bool, message: String) {
        let effectivePreflight = preflight ?? Self.inspectContentCacheNetworkPreflight()
        switch effectivePreflight.adaptiveMode {
        case .autoBindActiveRFC1918:
            return await configureBenchContentCache(preflight: effectivePreflight)
        case .needsActiveRFC1918Interface(let badIface, let badIP):
            let plist = Self.assetCachePlistPath
            let acDef = Self.assetCacheDefaultsCmd
            var cmds: [String] = Self.assetCacheDeactivatePrefix
            cmds.append(contentsOf: [
                "\(acDef) write \(plist) AllowSharedCaching -bool true",
                "\(acDef) write \(plist) AllowTetheredCaching -bool true",
                "\(acDef) write \(plist) LocalSubnetsOnly -bool false",
                "\(acDef) write \(plist) PeerLocalSubnetsOnly -bool false"
            ])
            cmds.append(contentsOf: Self.assetCachePlistPermsSuffix)
            cmds.append("(/usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true)")
            let cmd = cmds.joined(separator: " && ")
            let res = await Self.runAssetCacheAction(
                zeroPromptArgs: ["stage-tb-bridge"],
                fallbackShell: cmd,
                prompt: "Yes Restore & Backup needs administrator permission to save Thunderbolt Bridge NAT settings (LocalSubnetsOnly = false, AllowSharedCaching = true).",
                timeout: 45
            )
            if res.exitCode == 0 {
                return (true, "Saved Thunderbolt Bridge NAT settings (LocalSubnetsOnly = false, AllowSharedCaching = true). Activation deferred because \(badIface) (\(badIP)) is non-RFC 1918 with no active RFC 1918 link — plug in a target Mac via USB-C/Thunderbolt (or arm Auto-Activate) to start cleanly.")
            }
            return (false, Self.formatPrivilegedError(res, fallback: "Failed saving AssetCache Thunderbolt Bridge settings."))
        case .autoDefaultHost:
            let plist = Self.assetCachePlistPath
            let acDef = Self.assetCacheDefaultsCmd
            var cmds: [String] = Self.assetCacheDeactivatePrefix
            cmds.append(contentsOf: [
                "\(acDef) write \(plist) AllowSharedCaching -bool true",
                "\(acDef) write \(plist) AllowTetheredCaching -bool true",
                "\(acDef) write \(plist) LocalSubnetsOnly -bool false",
                "\(acDef) write \(plist) PeerLocalSubnetsOnly -bool false"
            ])
            cmds.append(contentsOf: Self.assetCachePlistPermsSuffix)
            cmds.append(contentsOf: [
                "(/usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true)",
                "/usr/bin/AssetCacheManagerUtil activate"
            ])
            let cmd = cmds.joined(separator: " && ")
            let res = await Self.runAssetCacheAction(
                zeroPromptArgs: ["enable-tb-bridge"],
                fallbackShell: cmd,
                prompt: "Yes Restore & Backup needs administrator permission to enable Content Caching over Thunderbolt Bridge / Internet Sharing (AllowSharedCaching = true, AllowTetheredCaching = true, LocalSubnetsOnly = false).",
                timeout: 90
            )
            if res.exitCode == 0 {
                return (true, "Enabled Thunderbolt Bridge / NAT caching (AllowSharedCaching = true, AllowTetheredCaching = true, LocalSubnetsOnly = false, PeerLocalSubnetsOnly = false) and activated cleanly.")
            }
            let rawErr = Self.formatPrivilegedError(res, fallback: "Failed updating AssetCache Thunderbolt Bridge settings.")
            let diagStatus = await fetchContentCacheStatus()
            if let diagnosis = diagStatus.humanReadableDiagnosis(preflight: effectivePreflight), !diagnosis.isEmpty {
                return (false, "\(diagnosis) [Raw: \(rawErr)]")
            }
            return (false, rawErr)
        }
    }

    nonisolated func bindContentCacheToInterface(_ iface: HostIPv4InterfaceInfo) async -> (success: Bool, message: String) {
        guard iface.hasActiveLink else {
            return (false, "\(iface.interfaceName) (\(iface.ipAddress)) is currently idle with no active cable/carrier. Connect a target Mac via USB-C/Thunderbolt first (or arm 'Auto-Activate on USB-C Link'), or switch this Host to a 192.168.x / 10.x router.")
        }
        let plist = Self.assetCachePlistPath
        let acDef = Self.assetCacheDefaultsCmd
        let preStatus = await fetchContentCacheStatus()
        let currentDataPath = preStatus.cachePath.isEmpty ? Self.defaultInternalAssetCacheDataPath : preStatus.cachePath
        let range = ContentCacheIPRange(first: iface.rangeStart, last: iface.rangeEnd)
        let xmlArgs = Self.buildListenRangesDefaultsArrayArgs([range]).joined(separator: " ")

        var cmds: [String] = Self.assetCacheDeactivatePrefix
        cmds.append(contentsOf: [
            "\(acDef) write \(plist) Interface -string \(Self.shellQuote(iface.interfaceName))",
            "\(acDef) write \(plist) AllowSharedCaching -bool true",
            "\(acDef) write \(plist) AllowTetheredCaching -bool true",
            "\(acDef) write \(plist) LocalSubnetsOnly -bool false",
            "\(acDef) write \(plist) PeerLocalSubnetsOnly -bool false",
            "(\(acDef) delete \(plist) PublicRanges 2>/dev/null || true)"
        ])
        if !xmlArgs.isEmpty {
            cmds.append("\(acDef) write \(plist) ListenRangesOnly -bool true")
            cmds.append("\(acDef) write \(plist) ListenRanges -array \(xmlArgs)")
        } else {
            cmds.append("(\(acDef) delete \(plist) ListenRangesOnly 2>/dev/null || true)")
            cmds.append("(\(acDef) delete \(plist) ListenRanges 2>/dev/null || true)")
        }
        cmds.append(contentsOf: Self.assetCachePlistPermsSuffix)
        cmds.append(contentsOf: [
            "(/usr/sbin/chown _assetcache:_assetcache \(Self.shellQuote(currentDataPath)) 2>/dev/null || true)",
            "(/usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true)",
            "/usr/bin/AssetCacheManagerUtil activate"
        ])

        let fallbackCmd = cmds.joined(separator: " && ")

        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["bind-interface", iface.interfaceName, iface.rangeStart, iface.rangeEnd],
            fallbackShell: fallbackCmd,
            prompt: "Yes Restore & Backup needs administrator permission to bind macOS Content Caching to \(iface.interfaceName) (\(iface.ipAddress)) and activate.",
            timeout: 90
        )

        let postStatus = await fetchContentCacheStatus()
        let verifyWarning = Self.verifyContentCacheBinding(
            postStatus: postStatus,
            expectedInterface: iface.interfaceName,
            expectedIP: iface.ipAddress
        )
        let warnSuffix = verifyWarning.map { " \($0)" } ?? ""

        if res.exitCode == 0 {
            if postStatus.lifecycleState == .registrationFailed, let diag = postStatus.humanReadableDiagnosis {
                return (false, "\(diag)\(warnSuffix)")
            }
            return (true, "Bound Content Caching to \(iface.interfaceName) (\(iface.rangeStart)–\(iface.rangeEnd)) and activated cleanly.\(warnSuffix)")
        }
        let rawErr = Self.formatPrivilegedError(res, fallback: "Failed binding Content Caching to \(iface.interfaceName).")
        if let diagnosis = postStatus.humanReadableDiagnosis, !diagnosis.isEmpty {
            return (false, "\(diagnosis)\(warnSuffix) [Raw: \(rawErr)]")
        }
        return (false, "\(rawErr)\(warnSuffix)")
    }

    nonisolated func resetContentCacheConfigAndRetry(preflight: ContentCacheNetworkPreflight? = nil) async -> (success: Bool, message: String) {
        let effectivePreflight = preflight ?? Self.inspectContentCacheNetworkPreflight()
        switch effectivePreflight.adaptiveMode {
        case .autoBindActiveRFC1918:
            return await configureBenchContentCache(preflight: effectivePreflight)
        case .needsActiveRFC1918Interface(let badIface, let badIP):
            let plist = Self.assetCachePlistPath
            let acDef = Self.assetCacheDefaultsCmd
            var cmds: [String] = Self.assetCacheDeactivatePrefix
            cmds.append(contentsOf: [
                "(\(acDef) delete \(plist) Interface 2>/dev/null || true)",
                "(\(acDef) delete \(plist) ListenRangesOnly 2>/dev/null || true)",
                "(\(acDef) delete \(plist) ListenRanges 2>/dev/null || true)",
                "(\(acDef) delete \(plist) PublicRanges 2>/dev/null || true)",
                "\(acDef) write \(plist) AllowSharedCaching -bool true",
                "\(acDef) write \(plist) AllowTetheredCaching -bool true",
                "\(acDef) write \(plist) LocalSubnetsOnly -bool false",
                "\(acDef) write \(plist) PeerLocalSubnetsOnly -bool false"
            ])
            cmds.append(contentsOf: Self.assetCachePlistPermsSuffix)
            cmds.append("(/usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true)")
            let fallbackCmd = cmds.joined(separator: " && ")

            let res = await Self.runAssetCacheAction(
                zeroPromptArgs: ["reset-config-only"],
                fallbackShell: fallbackCmd,
                prompt: "Yes Restore & Backup needs administrator permission to clear stale macOS Content Caching network bindings.",
                timeout: 45
            )
            if res.exitCode == 0 {
                return (true, "Cleared stale Content Caching bindings and saved Bridge NAT defaults. Activation deferred because \(badIface) (\(badIP)) is non-RFC 1918 with no active RFC 1918 link.")
            }
            return (false, Self.formatPrivilegedError(res, fallback: "Failed clearing stale Content Caching configuration."))
        case .autoDefaultHost:
            let plist = Self.assetCachePlistPath
            let acDef = Self.assetCacheDefaultsCmd
            var cmds: [String] = Self.assetCacheDeactivatePrefix
            cmds.append(contentsOf: [
                "(\(acDef) delete \(plist) Interface 2>/dev/null || true)",
                "(\(acDef) delete \(plist) ListenRangesOnly 2>/dev/null || true)",
                "(\(acDef) delete \(plist) ListenRanges 2>/dev/null || true)",
                "(\(acDef) delete \(plist) PublicRanges 2>/dev/null || true)",
                "\(acDef) write \(plist) AllowSharedCaching -bool true",
                "\(acDef) write \(plist) AllowTetheredCaching -bool true",
                "\(acDef) write \(plist) LocalSubnetsOnly -bool false",
                "\(acDef) write \(plist) PeerLocalSubnetsOnly -bool false"
            ])
            cmds.append(contentsOf: Self.assetCachePlistPermsSuffix)
            cmds.append(contentsOf: [
                "(/usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true)",
                "/usr/bin/AssetCacheManagerUtil activate"
            ])
            let fallbackCmd = cmds.joined(separator: " && ")

            let res = await Self.runAssetCacheAction(
                zeroPromptArgs: ["reset-config"],
                fallbackShell: fallbackCmd,
                prompt: "Yes Restore & Backup needs administrator permission to reset macOS Content Caching configuration and retry activation.",
                timeout: 90
            )
            if res.exitCode == 0 {
                return (true, "Reset Content Caching network settings and activated cleanly.")
            }
            let rawErr = Self.formatPrivilegedError(res, fallback: "Failed resetting Content Caching.")
            let diagStatus = await fetchContentCacheStatus()
            if let diagnosis = diagStatus.humanReadableDiagnosis(preflight: effectivePreflight), !diagnosis.isEmpty {
                return (false, "\(diagnosis) [Raw: \(rawErr)]")
            }
            return (false, rawErr)
        }
    }

    nonisolated func moveContentCache(toDrive drivePath: String) async -> (success: Bool, message: String) {
        let validation = Self.validateExternalCacheTarget(drivePath: drivePath)
        guard validation.valid else {
            return (false, validation.reason ?? "External drive \(drivePath) failed Content Cache pre-flight validation.")
        }
        let targetDir = Self.canonicalAssetCacheDataPath(forDrive: drivePath)
        let cmd = [
            "/bin/mkdir -p \(Self.shellQuote(targetDir))",
            "(/usr/sbin/chown _assetcache:_assetcache \(Self.shellQuote(targetDir)) 2>/dev/null || true)",
            "/usr/bin/AssetCacheManagerUtil moveCacheTo \(Self.shellQuote(targetDir))"
        ].joined(separator: " && ")
        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["moveCacheTo", targetDir],
            fallbackShell: cmd,
            prompt: "Yes Restore & Backup needs administrator permission to move macOS Content Cache storage to \(targetDir).",
            timeout: 600
        )
        if res.exitCode == 0 {
            return (true, "Moved Host Content Cache storage to \(targetDir).")
        }
        return (false, Self.formatPrivilegedError(res, fallback: "Failed moving Content Cache to \(targetDir)."))
    }

    nonisolated func moveContentCacheToInternalSSD() async -> (success: Bool, message: String) {
        let currentStatus = await fetchContentCacheStatus()
        let currentCacheUsedBytes = max(Int64(0), currentStatus.cacheUsedBytes)
        let requiredFreeBytes = max(Int64(15_000_000_000), currentCacheUsedBytes + Int64(5_000_000_000))
        let hostFree = Self.hostBootVolumeFreeBytes()
        if hostFree > 0 && hostFree < requiredFreeBytes {
            let fmtFree = ByteCountFormatter.string(fromByteCount: hostFree, countStyle: .file)
            let fmtReq = ByteCountFormatter.string(fromByteCount: requiredFreeBytes, countStyle: .file)
            return (false, "Insufficient free space on internal boot SSD (\(fmtFree) free; need at least \(fmtReq) to safely migrate the current cache plus 5 GB headroom).")
        }
        let targetDir = Self.defaultInternalAssetCacheDataPath
        let cmd = [
            "/bin/mkdir -p \(Self.shellQuote(targetDir))",
            "(/usr/sbin/chown _assetcache:_assetcache \(Self.shellQuote(targetDir)) 2>/dev/null || true)",
            "/usr/bin/AssetCacheManagerUtil moveCacheTo \(Self.shellQuote(targetDir))"
        ].joined(separator: " && ")
        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["moveCacheTo", targetDir],
            fallbackShell: cmd,
            prompt: "Yes Restore & Backup needs administrator permission to move macOS Content Cache storage back to the internal SSD (\(targetDir)).",
            timeout: 600
        )
        if res.exitCode == 0 {
            return (true, "Moved Host Content Cache storage back to internal SSD (\(targetDir)).")
        }
        return (false, Self.formatPrivilegedError(res, fallback: "Failed moving Content Cache back to internal SSD."))
    }

    /// Resets a broken or unmounted external `DataPath` back to macOS's default internal SSD path
    /// without invoking `moveCacheTo` (which fails when the old external drive is disconnected).
    nonisolated func resetContentCacheDataPath() async -> (success: Bool, message: String) {
        let plist = Self.assetCachePlistPath
        let acDef = Self.assetCacheDefaultsCmd
        let defaultDir = Self.defaultInternalAssetCacheDataPath
        var cmds: [String] = Self.assetCacheDeactivatePrefix
        cmds.append(contentsOf: [
            "(\(acDef) delete \(plist) DataPath 2>/dev/null || true)",
            "/bin/mkdir -p \(Self.shellQuote(defaultDir))",
            "(/usr/sbin/chown _assetcache:_assetcache \(Self.shellQuote(defaultDir)) 2>/dev/null || true)",
            "\(acDef) write \(plist) ReservedVolumeSpace -int 60000000000"
        ])
        cmds.append(contentsOf: Self.assetCachePlistPermsSuffix)
        cmds.append("(/usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true)")
        let cmd = cmds.joined(separator: " && ")
        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["reset-datapath"],
            fallbackShell: cmd,
            prompt: "Yes Restore & Backup needs administrator permission to reset the Content Cache DataPath back to the internal SSD.",
            timeout: 90
        )
        if res.exitCode == 0 {
            return (true, "Reset Content Cache DataPath back to internal SSD (\(defaultDir)) with 60 GB volume reserve.")
        }
        return (false, Self.formatPrivilegedError(res, fallback: "Failed resetting Content Cache DataPath."))
    }

    nonisolated func flushSharedContentCache() async -> (success: Bool, message: String) {
        let res = await Self.runAssetCacheAction(
            zeroPromptArgs: ["flushSharedCache"],
            fallbackShell: "/usr/bin/AssetCacheManagerUtil flushSharedCache",
            prompt: "Yes Restore & Backup needs administrator permission to flush the shared macOS Content Cache.",
            timeout: 90
        )
        if res.exitCode == 0 {
            return (true, "Flushed shared Content Cache cleanly.")
        }
        return (false, Self.formatPrivilegedError(res, fallback: "Failed flushing shared Content Cache."))
    }

    /// Runs unprivileged `/usr/bin/AssetCacheLocatorUtil --json` (10s timeout) to verify that Apple's
    /// locator service actually discovers and can reach this Host's Content Cache.
    nonisolated func checkContentCacheReachability() async -> (reachable: Bool, detail: String) {
        await Task.detached(priority: .utility) {
            let out = Self.runSyncCommand(
                executable: "/usr/bin/AssetCacheLocatorUtil",
                arguments: ["--json"],
                timeout: 10
            )
            return Self.parseAssetCacheLocatorOutput(stdout: out.stdout, stderr: out.stderr, exitCode: out.exitCode)
        }.value
    }

    nonisolated static func parseAssetCacheLocatorOutput(stdout: String, stderr: String, exitCode: Int32) -> (reachable: Bool, detail: String) {
        if exitCode == -15 {
            return (false, "AssetCacheLocatorUtil timed out after 10s — check DNS/internet reachability to lcdn-locator.apple.com.")
        }
        let combined = stdout + "\n" + stderr

        // 1. Structured JSON output (when present)
        if let json = extractJSONObject(from: Data(combined.utf8)) {
            var endpoints: [String] = []
            func walkServers(_ node: Any) {
                if let dict = node as? [String: Any] {
                    if let addr = stringifyJSONValue(dict["hostport"] ?? dict["address"] ?? dict["ip"]) {
                        let healthy = parseBoolJSONValue(dict["healthy"]) ?? true
                        let valid = parseBoolJSONValue(dict["valid"]) ?? true
                        if healthy && valid {
                            if let port = stringifyJSONValue(dict["port"]), !addr.contains(":") {
                                endpoints.append("\(addr):\(port)")
                            } else {
                                endpoints.append(addr)
                            }
                        }
                    }
                    for v in dict.values { walkServers(v) }
                } else if let arr = node as? [Any] {
                    for el in arr { walkServers(el) }
                }
            }
            walkServers(json)
            let unique = Array(Set(endpoints)).sorted()
            if !unique.isEmpty {
                return (true, "Reachable via Apple Locator (\(unique.joined(separator: ", "))).")
            }
        }

        // 2. Plain-text output from macOS AssetCacheLocatorUtil
        var publicIP: String?
        var maxFoundCount = 0
        var reachableLines: [String] = []

        for rawLine in combined.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if let range = line.range(of: "public IP address is ") {
                publicIP = String(line[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            }
            if let regex = try? NSRegularExpression(pattern: #"Found\s+([0-9]+)\s+content\s+cache"#, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: line),
               let count = Int(line[r]) {
                maxFoundCount = max(maxFoundCount, count)
            }
            let lower = line.lowercased()
            let mentionsHealthy = lower.contains("healthy") && !lower.contains("unhealthy")
            if (lower.contains("guid=") || lower.contains("port=") || mentionsHealthy)
                && !lower.contains("found 0")
                && !lower.contains("unhealthy") {
                reachableLines.append(line)
            }
        }

        if maxFoundCount > 0 || !reachableLines.isEmpty {
            let ipNote = publicIP.map { " (Public IP \($0))" } ?? ""
            let sample = reachableLines.first.map { " • \($0)" } ?? ""
            return (true, "Apple Locator discovered \(max(1, maxFoundCount)) reachable content cache(s)\(ipNote)\(sample)")
        }

        let ipNote = publicIP.map { " for public IP \($0)" } ?? ""
        return (false, "Apple Locator found 0 reachable content caches\(ipNote). Ensure Content Caching is Active and registered cleanly.")
    }

    /// Verifies live caching end-to-end by checking Apple Locator reachability and running an unprivileged
    /// `/usr/sbin/softwareupdate --list` (30s timeout), then comparing cache byte counters before and after.
    nonisolated func warmContentCache() async -> (success: Bool, message: String) {
        let before = await fetchContentCacheStatus()
        guard before.active else {
            return (false, "Content Caching must be Active before running a cache warm-up / verification test.")
        }

        let locator = await checkContentCacheReachability()

        let suOut = await Task.detached(priority: .userInitiated) {
            Self.runSyncCommand(
                executable: "/usr/sbin/softwareupdate",
                arguments: ["--list"],
                timeout: 30
            )
        }.value

        try? await Task.sleep(for: .seconds(1))
        let after = await fetchContentCacheStatus()

        let deltaOrigin = max(0, after.bytesStoredFromOrigin - before.bytesStoredFromOrigin)
        let deltaReturned = max(0, after.bytesReturnedToClients - before.bytesReturnedToClients)
        let fmtOrigin = ByteCountFormatter.string(fromByteCount: deltaOrigin, countStyle: .file)
        let fmtReturned = ByteCountFormatter.string(fromByteCount: deltaReturned, countStyle: .file)
        let suNote = (suOut.exitCode == -15) ? "softwareupdate probe timed out (30s)" : "softwareupdate catalog probe complete"

        if deltaReturned > 0 || deltaOrigin > 0 {
            return (true, "Live cache verified! Locator: \(locator.reachable ? "Reachable" : "Pending") • \(suNote) (+\(fmtOrigin) stored from Apple CDN, +\(fmtReturned) served to clients).")
        }
        if locator.reachable {
            return (true, "Apple Locator verified cache reachability (\(locator.detail)) • \(suNote) (catalog metadata already current).")
        }
        return (false, "\(suNote), but Apple Locator did not find a reachable cache (\(locator.detail)) and 0 new cache bytes were observed.")
    }

    // MARK: - Shell & Privileged Execution Helpers

    nonisolated private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated private static func formatPrivilegedError(_ res: SyncCommandOutput, fallback: String) -> String {
        if res.exitCode == -128 {
            return "Administrator prompt canceled."
        }
        if res.exitCode == -15 {
            return "Privileged command timed out waiting for macOS AssetCache daemon."
        }
        let err = [res.stderr, res.stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if err.localizedCaseInsensitiveContains("user canceled") || err.contains("-128") {
            return "Administrator prompt canceled."
        }
        return err.isEmpty ? fallback : err
    }

    /// Executes a privileged shell command using TCC-preserving direct `/usr/bin/sudo -k -S`
    /// backed by `AdminElevationPrompt.requestValidatedAdminPassword(...)` (zero `osascript`).
    nonisolated static func runPrivilegedShellCommand(
        _ shellCommand: String,
        prompt: String,
        timeout: TimeInterval = 90
    ) async -> SyncCommandOutput {
        guard let adminPassword = await AdminElevationPrompt.requestValidatedAdminPassword(
            reason: prompt,
            offerEnableZeroPrompt: true
        ) else {
            return SyncCommandOutput(exitCode: -128, stdout: "", stderr: "User canceled.", rawStdoutData: Data())
        }

        return await Task.detached(priority: .userInitiated) {
            Self.runSudoScriptWithPassword(
                password: adminPassword,
                scriptBody: shellCommand,
                timeout: timeout
            )
        }.value
    }

    nonisolated private static func runSudoScriptWithPassword(
        password: String,
        scriptBody: String,
        timeout: TimeInterval
    ) -> SyncCommandOutput {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("YesRestorePriv-\(UUID().uuidString)", isDirectory: true)
        let scriptURL = tempDir.appendingPathComponent("action.sh")
        defer { try? fm.removeItem(at: tempDir) }

        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
            let body = """
            #!/bin/zsh -f
            set -euo pipefail
            export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
            \(scriptBody)
            """
            try body.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            return SyncCommandOutput(exitCode: 1, stdout: "", stderr: "Failed staging privileged script: \(error.localizedDescription)", rawStdoutData: Data())
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = AdminElevationPrompt.sudoArguments(forScriptPath: scriptURL.path)

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            try? inPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
        } catch {
            try? inPipe.fileHandleForReading.close()
            try? inPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
            return SyncCommandOutput(exitCode: -1, stdout: "", stderr: error.localizedDescription, rawStdoutData: Data())
        }

        if let pwData = (password + "\n").data(using: .utf8) {
            try? inPipe.fileHandleForWriting.write(contentsOf: pwData)
        }
        try? inPipe.fileHandleForWriting.close()

        let outDataBox = OSAllocatedUnfairLock(initialState: Data())
        let errDataBox = OSAllocatedUnfairLock(initialState: Data())

        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            try? outPipe.fileHandleForReading.close()
            outDataBox.withLock { $0 = data }
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            try? errPipe.fileHandleForReading.close()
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
        try? outPipe.fileHandleForReading.close()
        try? errPipe.fileHandleForReading.close()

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
        proc.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
        } catch {
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
            return SyncCommandOutput(exitCode: -1, stdout: "", stderr: error.localizedDescription, rawStdoutData: Data())
        }

        let outDataBox = OSAllocatedUnfairLock(initialState: Data())
        let errDataBox = OSAllocatedUnfairLock(initialState: Data())

        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            try? outPipe.fileHandleForReading.close()
            outDataBox.withLock { $0 = data }
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            try? errPipe.fileHandleForReading.close()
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
        try? outPipe.fileHandleForReading.close()
        try? errPipe.fileHandleForReading.close()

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
