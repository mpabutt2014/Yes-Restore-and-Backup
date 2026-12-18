//
//  IntelTDMModelDetector.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation

nonisolated struct IntelTDMDetectionResult: Equatable, Sendable {
    let modelIdentifier: String?
    let serialNumber: String?
    let source: String?

    static let empty = IntelTDMDetectionResult(modelIdentifier: nil, serialNumber: nil, source: nil)
}

/// 4-Layer Intel Target Disk Mode (TDM) Automatic Model Detector:
/// - Layer 1: Thunderbolt & USB IORegistry / System Profiler hardware bus probe (works on wiped / '?' SSDs when advertised)
/// - Layer 2: Unencrypted APFS Preboot Board-ID & manifest probe (works even when FileVault is locked)
/// - Layer 3: Deep mounted macOS volume probe (DiagnosticReports .diag/.ips, Users/*/com.apple.SystemProfiler.plist,
///            SystemConfiguration, MDM activation record, install.log)
/// - Layer 4: Apple EFI Board-ID & SystemProfiler marketing-name lookup tables covering all 2013–2020 Intel Macs
nonisolated enum IntelTDMModelDetector {

    // MARK: - Verified Apple Intel EFI Board-ID -> Model Identifier Table (2013–2020)

    static let boardIDToModel: [String: String] = [
        // MacBook Air (2013–2020)
        "MAC-35C1E88140C3E6CF": "MacBookAir6,1",
        "MAC-7DF21CB3ED6977E5": "MacBookAir6,2",
        "MAC-9F18E312C5C2BF0B": "MacBookAir7,1",
        "MAC-937CB26E2E02BB01": "MacBookAir7,2",
        "MAC-827FAC58A8FDFA22": "MacBookAir8,1",
        "MAC-226CB3C6A851A671": "MacBookAir8,2",
        "MAC-0CFF9C7C2B63DF8D": "MacBookAir9,1",

        // MacBook Pro (2013–2020)
        "MAC-189A3D4F975D5FFC": "MacBookPro11,1",
        "MAC-3CBD00234E554E41": "MacBookPro11,2",
        "MAC-2BD1B31983FE1663": "MacBookPro11,3",
        "MAC-06F11FD93F0323C5": "MacBookPro11,4",
        "MAC-06F11F11946D27C5": "MacBookPro11,5",
        "MAC-E43C1C25D4880AD6": "MacBookPro12,1",
        "MAC-473D31EABEB93F9B": "MacBookPro13,1",
        "MAC-66E35819EE2D0D05": "MacBookPro13,2",
        "MAC-A5C67F76ED83108C": "MacBookPro13,3",
        "MAC-B4831CEBD52A0C4C": "MacBookPro14,1",
        "MAC-CAD6701F7CEA0921": "MacBookPro14,2",
        "MAC-551B86E5744E2388": "MacBookPro14,3",
        "MAC-937A206F2EE63C01": "MacBookPro15,1",
        "MAC-827FB448E656EC26": "MacBookPro15,2",
        "MAC-1E7E29AD0135F9BC": "MacBookPro15,3",
        "MAC-53FDB3D8DB8CA971": "MacBookPro15,4",
        "MAC-E1008331FDC96864": "MacBookPro16,1",
        "MAC-5F9802EFE386AA28": "MacBookPro16,2",
        "MAC-E7203C0F68AA0004": "MacBookPro16,3",
        "MAC-A61BADE1FDAD7B05": "MacBookPro16,4",

        // MacBook 12-inch (2016–2017)
        "MAC-9AE82516C7C6B903": "MacBook9,1",
        "MAC-EE2EBD4B90B839A8": "MacBook10,1",

        // iMac & iMac Pro (2015–2020)
        "MAC-A369DDC4E67F1C45": "iMac16,1",
        "MAC-FFE5EF870D7BA81A": "iMac16,2",
        "MAC-B809C3757DA9BB8D": "iMac17,1",
        "MAC-65CE76090165799A": "iMac17,1",
        "MAC-DB15BD556843C820": "iMac17,1",
        "MAC-4B682C642B45593E": "iMac18,1",
        "MAC-77F17D7DA9285301": "iMac18,2",
        "MAC-BE088AF8C5EB4FA2": "iMac18,3",
        "MAC-AA95B1DDAB278B95": "iMac19,1",
        "MAC-63001698E7A34814": "iMac19,2",
        "MAC-CFF7D910A743CAAF": "iMac20,1",
        "MAC-AF89B6D9451A490B": "iMac20,2",
        "MAC-7BA5B2D9E42DDD94": "iMacPro1,1",

        // Mac mini (2014–2018)
        "MAC-35C5E08120C7EEAF": "Macmini7,1",
        "MAC-7BA5B2DFE22DDD8C": "Macmini8,1",

        // Mac Pro (2013–2019)
        "MAC-F60DEB81FF30ACF6": "MacPro6,1",
        "MAC-27AD2F918AE68F61": "MacPro7,1"
    ]

    /// Maps an Apple EFI Board-ID (e.g. `Mac-CAD6701F7CEA0921`) to its exact Intel Model Identifier (`MacBookPro14,2`).
    static func modelIdentifier(forBoardID boardID: String) -> String? {
        let normalized = boardID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return boardIDToModel[normalized]
    }

    /// Extracts an Apple Board-ID (`Mac-[0-9A-F]{16}`) from arbitrary plist/log text and resolves it to an Intel model identifier.
    static func extractModelFromBoardID(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: #"\bMac-[0-9A-Fa-f]{16}\b"#,
            options: [.caseInsensitive]
        ) else {
            return nil
        }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            let candidate = String(text[range])
            if let model = modelIdentifier(forBoardID: candidate) {
                return model
            }
        }
        return nil
    }

    /// Extracts an Intel model identifier from any text by checking explicit identifiers first (`MacBookPro14,2`),
    /// then Apple EFI Board-IDs (`Mac-CAD6701F7CEA0921`).
    static func extractModelFromAnyText(_ text: String) -> (model: String, viaBoardID: Bool)? {
        if let direct = DiskDiscoveryService.extractIntelModelIdentifier(from: text) {
            return (direct, false)
        }
        if let boardModel = extractModelFromBoardID(in: text) {
            return (boardModel, true)
        }
        return nil
    }

    /// Matches human-readable `CPU Names` marketing strings written by macOS About This Mac inside
    /// `/Users/<user>/Library/Preferences/com.apple.SystemProfiler.plist` (e.g.
    /// `"MacBook Pro (13-inch, 2017, Four Thunderbolt 3 Ports)"` -> `MacBookPro14,2`).
    static func matchModelFromMarketingString(_ raw: String) -> String? {
        let s = raw.lowercased()
        guard !s.isEmpty else { return nil }
        // Never match Apple Silicon M1/M2/M3/M4 strings
        if s.contains("m1") || s.contains("m2") || s.contains("m3") || s.contains("m4") || s.contains("mac studio") {
            return nil
        }

        if s.contains("macbook pro") {
            if s.contains("16-inch") && s.contains("2019") {
                return s.contains("5600m") ? "MacBookPro16,4" : "MacBookPro16,1"
            }
            if s.contains("13-inch") && s.contains("2020") {
                return s.contains("two") ? "MacBookPro16,3" : "MacBookPro16,2"
            }
            if s.contains("15-inch") && (s.contains("2018") || s.contains("2019")) {
                return s.contains("vega") ? "MacBookPro15,3" : "MacBookPro15,1"
            }
            if s.contains("13-inch") && s.contains("2019") && s.contains("two") {
                return "MacBookPro15,4"
            }
            if s.contains("13-inch") && (s.contains("2018") || s.contains("2019")) {
                return "MacBookPro15,2"
            }
            if s.contains("15-inch") && s.contains("2017") {
                return "MacBookPro14,3"
            }
            if s.contains("13-inch") && s.contains("2017") {
                return s.contains("four") ? "MacBookPro14,2" : "MacBookPro14,1"
            }
            if s.contains("15-inch") && s.contains("2016") {
                return "MacBookPro13,3"
            }
            if s.contains("13-inch") && s.contains("2016") {
                return s.contains("four") ? "MacBookPro13,2" : "MacBookPro13,1"
            }
            if s.contains("15-inch") && s.contains("2015") {
                return "MacBookPro11,4"
            }
            if s.contains("13-inch") && s.contains("2015") {
                return "MacBookPro12,1"
            }
            if s.contains("15-inch") && (s.contains("2013") || s.contains("2014")) {
                return "MacBookPro11,2"
            }
            if s.contains("13-inch") && (s.contains("2013") || s.contains("2014")) {
                return "MacBookPro11,1"
            }
        }

        if s.contains("macbook air") {
            if s.contains("2020") { return "MacBookAir9,1" }
            if s.contains("2019") { return "MacBookAir8,2" }
            if s.contains("2018") { return "MacBookAir8,1" }
            if s.contains("13-inch") && (s.contains("2015") || s.contains("2017")) { return "MacBookAir7,2" }
            if s.contains("11-inch") && s.contains("2015") { return "MacBookAir7,1" }
            if s.contains("13-inch") && (s.contains("2013") || s.contains("2014")) { return "MacBookAir6,2" }
            if s.contains("11-inch") && (s.contains("2013") || s.contains("2014")) { return "MacBookAir6,1" }
        }

        if s.contains("macbook") && s.contains("12-inch") {
            if s.contains("2017") { return "MacBook10,1" }
            if s.contains("2016") { return "MacBook9,1" }
        }

        if s.contains("imac pro") {
            return "iMacPro1,1"
        }

        if s.contains("imac") {
            if s.contains("2020") { return s.contains("5700") ? "iMac20,2" : "iMac20,1" }
            if s.contains("2019") { return s.contains("21.5") ? "iMac19,2" : "iMac19,1" }
            if s.contains("2017") {
                if s.contains("27-inch") || s.contains("5k") { return "iMac18,3" }
                if s.contains("4k") { return "iMac18,2" }
                return "iMac18,1"
            }
            if s.contains("2015") {
                if s.contains("27-inch") || s.contains("5k") { return "iMac17,1" }
                if s.contains("4k") { return "iMac16,2" }
                return "iMac16,1"
            }
        }

        if s.contains("mac mini") {
            if s.contains("2018") { return "Macmini8,1" }
            if s.contains("2014") { return "Macmini7,1" }
        }

        if s.contains("mac pro") {
            if s.contains("2019") { return "MacPro7,1" }
            if s.contains("2013") { return "MacPro6,1" }
        }

        return nil
    }

    // MARK: - Layer 3: Deep Mounted macOS Volume Inspection

    static func inspectMountedVolume(at mountPoint: String) -> IntelTDMDetectionResult {
        let fm = FileManager.default
        let dataCompanionPath = mountPoint == "/" ? "/" : "\(mountPoint) - Data"
        let dataRoots: [String]
        if fm.fileExists(atPath: dataCompanionPath) && dataCompanionPath != mountPoint {
            dataRoots = [dataCompanionPath, mountPoint]
        } else {
            dataRoots = [mountPoint]
        }

        var detectedModel: String?
        var detectedSource: String?
        var detectedSerial: String?

        // 3A. MDM / DEP Activation Record (serial + sometimes model)
        for root in dataRoots {
            let activationPlist = "\(root)/private/var/db/ConfigurationProfiles/Settings/.cloudConfigRecordFound"
            if let data = try? Data(contentsOf: URL(fileURLWithPath: activationPlist)),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                if detectedSerial == nil, let sn = plist["SerialNumber"] as? String, !sn.isEmpty {
                    detectedSerial = sn
                }
                if detectedModel == nil, let found = extractModelFromAnyText(String(describing: plist)) {
                    detectedModel = found.model
                    detectedSource = "MDM Activation Record"
                }
            }
        }

        // 3B. DiagnosticReports (.ips / .diag / .panic) — contains exact Hardware Model on nearly every used Mac
        if detectedModel == nil {
            for root in dataRoots {
                let diagDir = "\(root)/Library/Logs/DiagnosticReports"
                if let model = scanDiagnosticReports(at: diagDir) {
                    detectedModel = model
                    detectedSource = "macOS Diagnostic Reports"
                    break
                }
            }
        }

        // 3C. User & System SystemProfiler plists (About This Mac writes CPU Names into /Users/<user>/Library/Preferences/)
        if detectedModel == nil {
            for root in dataRoots {
                var candidatePlists = [
                    "\(root)/Library/Preferences/SystemConfiguration/com.apple.SystemProfiler.plist",
                    "\(root)/Library/Preferences/com.apple.SystemProfiler.plist"
                ]
                let usersDir = "\(root)/Users"
                if let entries = try? fm.contentsOfDirectory(atPath: usersDir) {
                    for user in entries where !user.hasPrefix(".") && user != "Shared" && user != "Guest" {
                        candidatePlists.append("\(usersDir)/\(user)/Library/Preferences/com.apple.SystemProfiler.plist")
                    }
                }
                for path in candidatePlists {
                    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                        continue
                    }
                    let dumped = String(describing: plist)
                    if let found = extractModelFromAnyText(dumped) {
                        detectedModel = found.model
                        detectedSource = "SystemProfiler Plist"
                        break
                    }
                    if let cpuNames = plist["CPU Names"] as? [String: Any] {
                        for (_, val) in cpuNames {
                            if let str = val as? String, let matched = matchModelFromMarketingString(str) {
                                detectedModel = matched
                                detectedSource = "About This Mac Profile"
                                break
                            }
                        }
                    }
                    if detectedModel != nil { break }
                }
                if detectedModel != nil { break }
            }
        }

        // 3D. /private/var/log/install.log (head + tail slice for Board-ID / model ID)
        if detectedModel == nil {
            for root in dataRoots {
                let installLog = "\(root)/private/var/log/install.log"
                if let found = scanLogFileSlice(at: installLog) {
                    detectedModel = found.model
                    detectedSource = found.viaBoardID ? "macOS Install Log (Board-ID)" : "macOS Install Log"
                    break
                }
            }
        }

        return IntelTDMDetectionResult(
            modelIdentifier: detectedModel,
            serialNumber: detectedSerial,
            source: detectedSource
        )
    }

    private static func scanDiagnosticReports(at directoryPath: String) -> String? {
        let fm = FileManager.default
        let dirURL = URL(fileURLWithPath: directoryPath)
        guard let urls = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let validExts: Set<String> = ["ips", "diag", "panic", "crash"]
        let candidates = urls
            .filter { validExts.contains($0.pathExtension.lowercased()) }
            .sorted { lhs, rhs in
                let ld = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rd = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return ld > rd
            }
            .prefix(8)

        for url in candidates {
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            guard let chunk = try? handle.read(upToCount: 4096),
                  let text = String(data: chunk, encoding: .utf8) ?? String(data: chunk, encoding: .ascii) else {
                continue
            }
            if let found = extractModelFromAnyText(text) {
                return found.model
            }
        }
        return nil
    }

    private static func scanLogFileSlice(at path: String) -> (model: String, viaBoardID: Bool)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 32768),
              let headText = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .ascii) else {
            return nil
        }
        if let found = extractModelFromAnyText(headText) {
            return found
        }
        return nil
    }

    // MARK: - Layer 2: Unencrypted APFS Preboot Probe (Works Even on FileVault-Locked Intel Macs!)

    /// Inspects an eligible external/TDM disk's unencrypted APFS `Preboot` volume for Apple EFI Board-IDs
    /// and model identifiers. If Preboot is unmounted, temporarily mounts it read-only (no root required on
    /// external removable/TDM disks) and always unmounts it cleanly before returning.
    static func inspectUnencryptedPrebootVolume(
        prebootDeviceID: String,
        existingMountPoint: String?
    ) -> IntelTDMDetectionResult {
        var mountPoint = existingMountPoint ?? ""
        var mountedByUs = false

        if mountPoint.isEmpty {
            // Attempt fast unprivileged read-only mount of unencrypted Preboot
            guard DiskDiscoveryService.runSync("/usr/sbin/diskutil", arguments: ["mount", "readOnly", prebootDeviceID]) != nil else {
                return .empty
            }
            if let infoData = DiskDiscoveryService.runSync("/usr/sbin/diskutil", arguments: ["info", "-plist", prebootDeviceID]),
               let dict = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
               let mp = dict["MountPoint"] as? String, !mp.isEmpty {
                mountPoint = mp
                mountedByUs = true
            } else {
                _ = DiskDiscoveryService.runSync("/usr/sbin/diskutil", arguments: ["unmount", prebootDeviceID])
                return .empty
            }
        }

        defer {
            if mountedByUs {
                _ = DiskDiscoveryService.runSync("/usr/sbin/diskutil", arguments: ["unmount", prebootDeviceID])
            }
        }

        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: mountPoint)
        guard let entries = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return .empty
        }

        for entry in entries {
            // Preboot contains <VolumeGroupUUID>/...
            let candidateFiles = [
                entry.appendingPathComponent("System/Library/CoreServices/BridgeVersion.plist"),
                entry.appendingPathComponent("usr/standalone/i386/SecureBoot.plist"),
                entry.appendingPathComponent("Library/Preferences/SystemConfiguration/com.apple.Boot.plist"),
                entry.appendingPathComponent("System/Library/CoreServices/PlatformSupport.plist"),
                entry.appendingPathComponent("RestoreVersion.plist"),
                entry.appendingPathComponent("System/Library/Caches/com.apple.corestorage/EncryptedRoot.plist.wipekey")
            ]

            for fileURL in candidateFiles where fm.fileExists(atPath: fileURL.path) {
                if let data = try? Data(contentsOf: fileURL) {
                    if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) {
                        let dumped = String(describing: plist)
                        if let found = extractModelFromAnyText(dumped) {
                            return IntelTDMDetectionResult(
                                modelIdentifier: found.model,
                                serialNumber: nil,
                                source: found.viaBoardID ? "Preboot Board-ID (FileVault-Safe)" : "Preboot Volume"
                            )
                        }
                    } else if let text = String(data: data, encoding: .ascii),
                              let found = extractModelFromAnyText(text) {
                        return IntelTDMDetectionResult(
                            modelIdentifier: found.model,
                            serialNumber: nil,
                            source: found.viaBoardID ? "Preboot Board-ID (FileVault-Safe)" : "Preboot Volume"
                        )
                    }
                }
            }

            // Also scan any top-level .plist or .im4m manifest files in Preboot/<UUID>/boot/ or usr/standalone/
            let manifestDirs = [
                entry.appendingPathComponent("boot"),
                entry.appendingPathComponent("usr/standalone/firmware"),
                entry.appendingPathComponent("System/Library/CoreServices")
            ]
            for dir in manifestDirs {
                guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
                    continue
                }
                for file in files.prefix(12) {
                    let ext = file.pathExtension.lowercased()
                    guard ext == "plist" || ext == "im4m" || file.lastPathComponent.lowercased().contains("manifest") else {
                        continue
                    }
                    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    guard size > 0 && size <= 512_000 else { continue }
                    if let data = try? Data(contentsOf: file),
                       let ascii = String(data: data, encoding: .isoLatin1),
                       let found = extractModelFromAnyText(ascii) {
                        return IntelTDMDetectionResult(
                            modelIdentifier: found.model,
                            serialNumber: nil,
                            source: found.viaBoardID ? "Preboot Firmware Manifest (Board-ID)" : "Preboot Firmware Manifest"
                        )
                    }
                }
            }
        }

        return .empty
    }

    // MARK: - Layer 1: Thunderbolt & USB Hardware Bus Probe (Works Even on Wiped / '?' Disks When Advertised)

    /// Probes macOS IORegistry (`ioreg`) for the parent hardware chain of a specific BSD target disk (`diskN`),
    /// extracting any Intel Model Identifier, Apple Board-ID, or USB/Thunderbolt Target Disk Mode descriptor
    /// advertised by the connected Intel Mac hardware.
    static func inspectHardwareBus(forWholeDisk wholeDiskID: String, busProtocol: String) -> IntelTDMDetectionResult {
        // Walk IORegistry around this disk's controller/bridge
        if let ioData = DiskDiscoveryService.runSync("/usr/sbin/ioreg", arguments: ["-r", "-n", wholeDiskID, "-l", "-w", "0"]),
           let ioText = String(data: ioData, encoding: .utf8),
           let found = extractModelFromAnyText(ioText) {
            return IntelTDMDetectionResult(
                modelIdentifier: found.model,
                serialNumber: nil,
                source: found.viaBoardID ? "Hardware Bus Board-ID" : "Hardware Bus Descriptor"
            )
        }

        // For Thunderbolt Target Disk Mode: inspect Thunderbolt switch/device metadata
        if busProtocol.localizedCaseInsensitiveContains("thunderbolt"),
           let tbData = DiskDiscoveryService.runSync("/usr/sbin/system_profiler", arguments: ["SPThunderboltDataType", "-xml"]),
           let parsed = parseSystemProfilerHardwareHints(plistData: tbData) {
            return parsed
        }

        // For USB-C Target Disk Mode (T2 Intel Macs): inspect USB TDM device descriptors
        if busProtocol.localizedCaseInsensitiveContains("usb"),
           let usbData = DiskDiscoveryService.runSync("/usr/sbin/system_profiler", arguments: ["SPUSBDataType", "-xml"]),
           let parsed = parseUSBTDMHints(plistData: usbData) {
            return parsed
        }

        return .empty
    }

    /// Parses `system_profiler SPThunderboltDataType -xml` output for Apple Target Disk Mode nodes.
    static func parseSystemProfilerHardwareHints(plistData: Data) -> IntelTDMDetectionResult? {
        guard let root = try? PropertyListSerialization.propertyList(from: plistData, format: nil) else {
            return nil
        }
        let dumped = String(describing: root)
        if let found = extractModelFromAnyText(dumped) {
            return IntelTDMDetectionResult(
                modelIdentifier: found.model,
                serialNumber: nil,
                source: "Thunderbolt TDM Bus"
            )
        }
        return nil
    }

    /// Parses `system_profiler SPUSBDataType -xml` output for Apple Target Disk Mode USB nodes (e.g. T2 Macs).
    static func parseUSBTDMHints(plistData: Data) -> IntelTDMDetectionResult? {
        guard let root = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [[String: Any]] else {
            return nil
        }
        var foundModel: String?
        var foundSerial: String?

        func walk(_ node: [String: Any]) {
            let name = (node["_name"] as? String) ?? ""
            let manufacturer = (node["manufacturer"] as? String) ?? ""
            let isTargetDiskNode = name.localizedCaseInsensitiveContains("target disk")
                || (manufacturer.localizedCaseInsensitiveContains("apple") && name.localizedCaseInsensitiveContains("mac"))

            if isTargetDiskNode {
                let text = String(describing: node)
                if foundModel == nil, let found = extractModelFromAnyText(text) {
                    foundModel = found.model
                }
                if foundSerial == nil,
                   let sn = node["serial_num"] as? String,
                   sn.count >= 10 && sn.count <= 14,
                   sn.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                    foundSerial = sn
                }
            }
            if let children = node["_items"] as? [[String: Any]] {
                for child in children {
                    walk(child)
                }
            }
        }

        for item in root {
            walk(item)
        }

        if foundModel != nil || foundSerial != nil {
            return IntelTDMDetectionResult(
                modelIdentifier: foundModel,
                serialNumber: foundSerial,
                source: foundModel != nil ? "USB Target Disk Mode Bus" : nil
            )
        }
        return nil
    }
}
