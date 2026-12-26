//
//  TDMHardwareFingerprintEngine.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation
import IOKit
import os

// MARK: - TDM Confidence Tiers & Zero-Prohibitory-Sign (⊘) Compatibility Models

nonisolated enum TDMDetectionConfidenceTier: String, Codable, Hashable, Sendable {
    /// Exact single Intel Mac model confirmed (Volume, Preboot, EFI Capsule, iBridge2,x, T2 DFU Handoff, Hardware Cache, or Serial EEEE).
    case verifiedExact
    /// Blank SSD narrowed to a hardware generation where ALL candidate models share the EXACT same max macOS ceiling (100% safe, zero ⊘ risk).
    case hardwareUniformOS
    /// Blank SSD narrowed to a hardware generation spanning 2+ max macOS ceilings (e.g., APxxxxM = Air Sonoma 14 vs Pro Sequoia 15).
    /// App NEVER auto-selects the higher unsupported OS — prompts 1-click Quick-Confirm or Serial scan.
    case hardwareAmbiguousOS
    /// Generic third-party SSD / USB enclosure or unrecognized blank drive — manual model or A-Number/Serial required.
    case unknownExternal
}

nonisolated struct TDMOSBranchOption: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let label: String
    let representativeModelID: String
    let candidateModelIDs: [String]
    let maxOSName: String
    let maxOSMajor: Int
    let aNumbersSummary: String
}

nonisolated struct TDMHardwareFingerprint: Codable, Hashable, Sendable {
    let bsdDiskID: String
    let ssdModel: String?
    let ssdFirmwareRevision: String?
    let ssdHardwareSerial: String?
    let storageControllerClass: String?
    let pciVendorID: String?
    let pciDeviceID: String?
    let pciSubsystemID: String?
    let usbVendorID: String?
    let usbProductID: String?
    let usbProductName: String?
    let usbSerialNumber: String?
    let thunderboltDeviceName: String?
    let thunderboltVendorName: String?
    let thunderboltSwitchUID: String?
    let thunderboltLinkSpeedGbps: Int?
    let directBusIdentifiers: [String]
    var usbLinkSpeedMbps: Int? = nil

    var isAppleT2Storage: Bool {
        if let cls = storageControllerClass,
           cls.localizedCaseInsensitiveContains("ANS2") || cls.localizedCaseInsensitiveContains("AppleANS") {
            return true
        }
        if usbVendorID?.lowercased() == "0x05ac",
           usbProductID?.lowercased() == "0x1800" {
            return true
        }
        if let prod = usbProductName,
           prod.localizedCaseInsensitiveContains("target disk") || prod.localizedCaseInsensitiveContains("ibridge") {
            return true
        }
        if let series = appleSSDSeriesLetter, series == "M" || series == "N" {
            return true
        }
        return false
    }

    /// Extracts Apple SSD controller series letter from model strings like:
    /// `APPLE SSD AP0512N` -> `"N"`, `APPLE SSD AP0256M` -> `"M"`, `APPLE SSD AP0256J` -> `"J"`,
    /// `APPLE SSD SM0256G` -> `"G"`, `APPLE SSD SD0128F` -> `"F"`.
    var appleSSDSeriesLetter: String? {
        guard let raw = ssdModel?.uppercased(),
              raw.contains("APPLE") || raw.hasPrefix("AP0") || raw.hasPrefix("AP1") || raw.hasPrefix("AP2") || raw.hasPrefix("AP4") || raw.hasPrefix("AP8") || raw.hasPrefix("SM") || raw.hasPrefix("SD") || raw.hasPrefix("TS") else {
            return nil
        }
        let pattern = #"\b(?:AP|SM|SD|TS)\d{3,4}([A-Z])\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: raw) else {
            return nil
        }
        return String(raw[range])
    }

    /// Extracts inferred Mac family from parent Thunderbolt device name (e.g., "MacBook Air", "MacBook Pro", "iMac", "Mac mini", "Mac Pro").
    var inferredThunderboltFamily: String? {
        guard let tbName = thunderboltDeviceName?.lowercased(), !tbName.isEmpty else { return nil }
        if tbName.contains("macbook air") { return "MacBook Air" }
        if tbName.contains("macbook pro") { return "MacBook Pro" }
        if tbName.contains("imac pro") { return "iMac Pro" }
        if tbName.contains("imac") { return "iMac" }
        if tbName.contains("mac mini") { return "Mac mini" }
        if tbName.contains("mac pro") { return "Mac Pro" }
        if tbName.contains("macbook") { return "MacBook" }
        return nil
    }

    /// Compact multiline diagnostic summary for the technician "Copy Hardware Fingerprint" button.
    var diagnosticSummary: String {
        var lines: [String] = [
            "Yes Restore & Backup — TDM Hardware Fingerprint (v\(AppMetadata.version))",
            "Disk: /dev/\(bsdDiskID)"
        ]
        if let ssdModel { lines.append("SSD Model: \(ssdModel)") }
        if let series = appleSSDSeriesLetter { lines.append("Apple SSD Series: \(series)") }
        if let fw = ssdFirmwareRevision { lines.append("SSD Firmware: \(fw)") }
        if let sn = ssdHardwareSerial { lines.append("SSD HW Serial: \(sn)") }
        if let cls = storageControllerClass { lines.append("Storage Controller: \(cls)") }
        if pciVendorID != nil || pciDeviceID != nil {
            lines.append("PCI IDs: vendor=\(pciVendorID ?? "n/a") device=\(pciDeviceID ?? "n/a") subsys=\(pciSubsystemID ?? "n/a")")
        }
        if usbVendorID != nil || usbProductName != nil || usbLinkSpeedMbps != nil {
            let usbSpd = usbLinkSpeedMbps.map { USBLinkSpeedInfo.fromMbps($0).label } ?? "n/a"
            lines.append("USB TDM: vid=\(usbVendorID ?? "n/a") pid=\(usbProductID ?? "n/a") product=\(usbProductName ?? "n/a") serial=\(usbSerialNumber ?? "n/a") speed=\(usbSpd)")
        }
        if thunderboltDeviceName != nil || thunderboltSwitchUID != nil {
            let spd = thunderboltLinkSpeedGbps.map { "\($0) Gb/s" } ?? "n/a"
            lines.append("Thunderbolt: device=\(thunderboltDeviceName ?? "n/a") vendor=\(thunderboltVendorName ?? "n/a") uid=\(thunderboltSwitchUID ?? "n/a") speed=\(spd)")
        }
        if !directBusIdentifiers.isEmpty {
            lines.append("Direct Bus IDs: \(directBusIdentifiers.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }
}

nonisolated struct TDMHardwareCandidateResolution: Codable, Hashable, Sendable {
    let tier: TDMDetectionConfidenceTier
    let exactModelIdentifier: String?
    let candidateModelIDs: [String]
    let quickConfirmBranches: [TDMOSBranchOption]
    let safeCommonMaxOSMajor: Int?
    let safeCommonMaxOSName: String?
    let generationSummary: String?
    let sourceLabel: String?
}

// MARK: - Permanent Hardware Memory Cache (Survives Unlimited Disk Erases & DFU Restores)

nonisolated struct KnownHardwareRecord: Codable, Hashable, Sendable {
    let modelIdentifier: String
    let aNumber: String?
    let macSerial: String?
    let ssdHardwareSerial: String?
    let thunderboltSwitchUID: String?
    let source: String
    let updatedAt: Date
}

nonisolated final class KnownHardwareCacheService: @unchecked Sendable {
    static let shared = KnownHardwareCacheService()

    private let lock = OSAllocatedUnfairLock(initialState: [KnownHardwareRecord]())
    private let persistQueue = DispatchQueue(label: "com.yesrestorebackup.knownhardware.persist", qos: .utility)
    private let storageURL: URL

    init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            let dir = appSupport.appendingPathComponent("YesRestoreBackup", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.storageURL = dir.appendingPathComponent("known_hardware_cache.json")
        }
        loadFromDisk()
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([KnownHardwareRecord].self, from: data) else {
            return
        }
        lock.withLock { $0 = decoded }
    }

    private func persistLatest() {
        persistQueue.sync {
            let latest = lock.withLock { $0 }
            let dir = storageURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(latest) {
                try? data.write(to: storageURL, options: .atomic)
            }
        }
    }

    func lookup(ssdSerial: String?, switchUID: String?) -> (record: KnownHardwareRecord, matchedBy: String)? {
        let cleanSSD = Self.normalizeHardwareKey(ssdSerial)
        let cleanUID = Self.normalizeHardwareKey(switchUID)
        guard cleanSSD != nil || cleanUID != nil else { return nil }

        return lock.withLock { records in
            if let cleanSSD,
               let hit = records.first(where: { Self.normalizeHardwareKey($0.ssdHardwareSerial) == cleanSSD }) {
                return (hit, "Hardware Cache (SSD Serial)")
            }
            if let cleanUID,
               let hit = records.first(where: { Self.normalizeHardwareKey($0.thunderboltSwitchUID) == cleanUID }) {
                return (hit, "Hardware Cache (TB Switch UID)")
            }
            return nil
        }
    }

    func remember(
        modelIdentifier: String,
        macSerial: String?,
        ssdSerial: String?,
        switchUID: String?,
        source: String
    ) {
        let cleanModel = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty,
              !DiskDiscoveryService.isAppleSiliconModelIdentifier(cleanModel) else {
            return
        }
        let cleanSSD = Self.normalizeHardwareKey(ssdSerial)
        let cleanUID = Self.normalizeHardwareKey(switchUID)
        guard cleanSSD != nil || cleanUID != nil else { return }

        let aNum = IntelTDMModelDetector.aNumber(forModelIdentifier: cleanModel)
        let cleanMacSN = macSerial?.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = KnownHardwareRecord(
            modelIdentifier: cleanModel,
            aNumber: aNum,
            macSerial: (cleanMacSN?.isEmpty == false) ? cleanMacSN : nil,
            ssdHardwareSerial: cleanSSD,
            thunderboltSwitchUID: cleanUID,
            source: source,
            updatedAt: Date()
        )

        lock.withLock { records in
            var next = records.filter { existing in
                let sameSSD = cleanSSD != nil && Self.normalizeHardwareKey(existing.ssdHardwareSerial) == cleanSSD
                let sameUID = cleanUID != nil && Self.normalizeHardwareKey(existing.thunderboltSwitchUID) == cleanUID
                return !sameSSD && !sameUID
            }
            next.insert(entry, at: 0)
            if next.count > 500 {
                next = Array(next.prefix(500))
            }
            records = next
        }
        persistLatest()
    }

    func clearAll() {
        persistQueue.sync {
            lock.withLock { $0.removeAll() }
            try? FileManager.default.removeItem(at: storageURL)
        }
    }

    private static func normalizeHardwareKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count >= 6,
              trimmed != "00000000",
              trimmed != "000000000000",
              !trimmed.hasPrefix("UNKNOWN") else {
            return nil
        }
        return trimmed
    }
}

// MARK: - 12-Character Intel Serial Number (Last-4 EEEE Code) Model Auto-Decoder

nonisolated final class IntelSerialModelDecoder: @unchecked Sendable {
    static let shared = IntelSerialModelDecoder()
    static let allowOnlineLookupDefaultsKey = "YesRestoreBackup.AllowAppleSerialLookup"

    /// Built-in offline table of common Apple Intel Mac 4-char EEEE model codes (works 100% offline).
    static let builtInEEEEToModel: [String: String] = [
        // 2020 MacBook Air Intel (A2179 — MacBookAir9,1)
        "MNHP": "MacBookAir9,1", "MNHQ": "MacBookAir9,1", "MNHR": "MacBookAir9,1",
        "M6KG": "MacBookAir9,1", "M6KH": "MacBookAir9,1", "M6KJ": "MacBookAir9,1",
        // 2018–2019 MacBook Air T2 (A1932 — Sonoma 14 max!)
        "JK77": "MacBookAir8,1", "JK78": "MacBookAir8,1", "JK79": "MacBookAir8,1",
        "LYWG": "MacBookAir8,2", "LYWH": "MacBookAir8,2", "LYWJ": "MacBookAir8,2",
        // 2019 16-inch MacBook Pro (A2141 — MacBookPro16,1)
        "MD6M": "MacBookPro16,1", "MD6N": "MacBookPro16,1", "MD6P": "MacBookPro16,1", "MD6R": "MacBookPro16,1",
        // 2020 13-inch MacBook Pro (A2251 / A2289)
        "ML7H": "MacBookPro16,2", "ML7J": "MacBookPro16,2",
        "P3XY": "MacBookPro16,3", "P3Y0": "MacBookPro16,3",
        // 2018–2019 15-inch & 13-inch MacBook Pro T2
        "JG5H": "MacBookPro15,1", "JG5J": "MacBookPro15,1", "LVCF": "MacBookPro15,1",
        "JHCD": "MacBookPro15,2", "JHCF": "MacBookPro15,2", "LVDR": "MacBookPro15,2",
        "L414": "MacBookPro15,4", "L415": "MacBookPro15,4",
        // 2017 MacBook Pro (Ventura 13 max)
        "HV29": "MacBookPro14,1", "HV2D": "MacBookPro14,1",
        "HV2J": "MacBookPro14,2", "HV2K": "MacBookPro14,2",
        "HTD5": "MacBookPro14,3", "HTD6": "MacBookPro14,3",
        // 2016 MacBook Pro (Monterey 12 max)
        "GVC1": "MacBookPro13,1", "GVC8": "MacBookPro13,1",
        "GTF1": "MacBookPro13,2", "GTFJ": "MacBookPro13,2",
        "GTFM": "MacBookPro13,3", "GTFN": "MacBookPro13,3",
        // 2015–2017 MacBook Air (A1466 — Monterey 12 max)
        "G940": "MacBookAir7,2", "G941": "MacBookAir7,2", "J1WK": "MacBookAir7,2", "J1WL": "MacBookAir7,2"
    ]

    private let lock = OSAllocatedUnfairLock(initialState: [String: String]())
    private let persistQueue = DispatchQueue(label: "com.yesrestorebackup.eeeedecoder.persist", qos: .utility)
    private let cacheURL: URL

    init(cacheURL: URL? = nil) {
        if let cacheURL {
            self.cacheURL = cacheURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            let dir = appSupport.appendingPathComponent("YesRestoreBackup", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.cacheURL = dir.appendingPathComponent("eeee_model_cache.json")
        }
        loadCache()
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        lock.withLock { $0 = decoded }
    }

    private func persistLatestCache() {
        persistQueue.sync {
            let latest = lock.withLock { $0 }
            let dir = cacheURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(latest) {
                try? data.write(to: cacheURL, options: .atomic)
            }
        }
    }

    /// Validates a 12-character pre-2021 Intel Mac serial number and returns its 4-character `EEEE` model code.
    /// Normalizes Apple retail box barcodes (`S` + 12-char serial) and hyphenated barcodes first,
    /// and rejects 10-character Apple Silicon randomized serials and the Host Mac's own serial.
    static func extractIntelEEEECode(from serial: String) -> String? {
        let cleaned = SerialBarcodeNormalizer.normalize(serial)
        guard cleaned.count == 12,
              cleaned.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return nil
        }
        let hostSN = SerialBarcodeNormalizer.normalize(HostMachineProtection.hostSerialNumber)
        if !hostSN.isEmpty && cleaned == hostSN {
            return nil
        }
        return String(cleaned.suffix(4))
    }

    /// Instant offline decode from built-in table + persistent local EEEE cache.
    func decodeOffline(serial: String) -> (modelID: String, source: String)? {
        guard let code = Self.extractIntelEEEECode(from: serial) else { return nil }
        if let cached = lock.withLock({ $0[code] }) {
            return (cached, "Serial EEEE Cache (\(code))")
        }
        if let builtIn = Self.builtInEEEEToModel[code] {
            return (builtIn, "Serial EEEE Offline (\(code))")
        }
        return nil
    }

    /// Saves a resolved 4-character `EEEE` code -> Intel model mapping to the persistent local cache.
    func cacheMapping(eeeeCode: String, modelIdentifier: String) {
        let code = eeeeCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let model = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count == 4,
              !model.isEmpty,
              !DiskDiscoveryService.isAppleSiliconModelIdentifier(model) else {
            return
        }
        lock.withLock { map in
            map[code] = model
        }
        persistLatestCache()
    }

    /// Parses Apple's public `support-sp.apple.com/sp/product?cc=<last4>` XML response (`<configCode>...</configCode>`).
    static func parseAppleProductXML(_ xmlData: Data) -> String? {
        guard let text = String(data: xmlData, encoding: .utf8) ?? String(data: xmlData, encoding: .isoLatin1) else {
            return nil
        }
        guard let regex = try? NSRegularExpression(pattern: #"<configCode>([^<]+)</configCode>"#, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let marketing = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !marketing.isEmpty else { return nil }
        return IntelTDMModelDetector.matchModelFromMarketingString(marketing)
    }

    /// Resolves a 12-char Intel Mac serial offline first, then optionally queries Apple's public 4-char `cc` endpoint
    /// (sending ONLY the last 4 model-code chars, NEVER the full serial) and caches the result locally forever.
    func resolveModel(forSerial serial: String, allowNetwork: Bool? = nil) async -> (modelID: String, source: String)? {
        if let offline = decodeOffline(serial: serial) {
            return offline
        }
        guard let code = Self.extractIntelEEEECode(from: serial) else { return nil }

        let networkAllowed: Bool
        if let allowNetwork {
            networkAllowed = allowNetwork
        } else if UserDefaults.standard.object(forKey: Self.allowOnlineLookupDefaultsKey) != nil {
            networkAllowed = UserDefaults.standard.bool(forKey: Self.allowOnlineLookupDefaultsKey)
        } else {
            networkAllowed = true
        }
        guard networkAllowed else { return nil }

        guard let url = URL(string: "https://support-sp.apple.com/sp/product?cc=\(code)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 4.5
        request.cachePolicy = .returnCacheDataElseLoad

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            if let modelID = Self.parseAppleProductXML(data) {
                cacheMapping(eeeeCode: code, modelIdentifier: modelID)
                return (modelID, "Apple Serial EEEE (\(code))")
            }
        } catch {
            return nil
        }
        return nil
    }
}

// MARK: - Native IOKit Per-Disk Ancestor Walker & Zero-⊘ Candidate Classifier

nonisolated enum TDMHardwareFingerprintEngine {

    /// Host-owned root IOKit classes where the upward parent walk MUST stop so Host Mac properties never leak into a TDM target.
    private static let hostRootStopClasses: Set<String> = [
        "IOPlatformExpertDevice",
        "AppleARMPE",
        "IOACPIPlatformDevice",
        "AppleACPIPCI",
        "AppleARMIODevice",
        "IOResources",
        "Root"
    ]

    /// Walks **UP** the native macOS IORegistry (`IOService` plane) starting from the specific target `IOMedia`
    /// node (`diskN`), collecting ONLY that target disk's own storage controller, SSD hardware model/serial,
    /// PCI IDs, USB TDM descriptors (`0x05AC:0x1800`), and parent Thunderbolt switch telemetry.
    ///
    /// - Fast (<5 ms, zero subprocess overhead)
    /// - 100% per-disk scoped (works simultaneously with 2–4 Macs in Parallel TDM without cross-talk)
    /// - Hard Host-Mac isolation (stops before Host root platform/ACPI/ARM nodes)
    static func captureFingerprint(forWholeDisk wholeDiskID: String) -> TDMHardwareFingerprint {
        let hostExclusions = HostMachineProtection.hostModelExclusionSet()
        let hostSerial = HostMachineProtection.hostSerialNumber.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        var ssdModel: String?
        var ssdFirmwareRevision: String?
        var ssdHardwareSerial: String?
        var storageControllerClass: String?
        var pciVendorID: String?
        var pciDeviceID: String?
        var pciSubsystemID: String?
        var usbVendorID: String?
        var usbProductID: String?
        var usbProductName: String?
        var usbSerialNumber: String?
        var usbLinkSpeedMbps: Int?
        var tbDeviceName: String?
        var tbVendorName: String?
        var tbSwitchUID: String?
        var tbLinkSpeedGbps: Int?
        var directIDs: Set<String> = []

        guard let matching = IOServiceMatching("IOMedia") as NSMutableDictionary? else {
            return emptyFingerprint(for: wholeDiskID)
        }
        matching[kIOBSDNameKey] = wholeDiskID

        let mediaEntry = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard mediaEntry != 0 else {
            return emptyFingerprint(for: wholeDiskID)
        }

        var current: io_registry_entry_t = mediaEntry
        defer {
            if current != IO_OBJECT_NULL {
                IOObjectRelease(current)
            }
        }
        var hop = 0

        while current != IO_OBJECT_NULL && hop < 22 {
            let className = ioClassName(of: current)
            if hostRootStopClasses.contains(className) {
                break
            }

            // Stop if we hit a Host Thunderbolt root controller or Host USB XHCI root controller
            let isHostBusRoot = className == "IOThunderboltController"
                || className == "AppleThunderboltNHI"
                || className == "AppleT8103USBXHCI"
                || className == "AppleUSBXHCIPCI"
                || className == "AppleT8112USBXHCI"
                || className == "AppleT6000USBXHCI"
                || className == "AppleT6020USBXHCI"
                || className == "AppleT6030USBXHCI"
                || className == "AppleT6040USBXHCI"
                || className.hasSuffix("USBXHCI")
            if isHostBusRoot {
                break
            }

            let props = ioProperties(of: current)

            // 1. Storage controller class detection
            if storageControllerClass == nil,
               (className.contains("NVMe") || className.contains("AHCI") || className.contains("SCSI") || className.contains("ANS2") || className.contains("BlockStorageDevice")) {
                storageControllerClass = className
            }

            // 2. SSD Model / Firmware / Permanent Hardware Serial
            if let deviceChars = props["Device Characteristics"] as? [String: Any] {
                if ssdModel == nil, let m = cleanedString(deviceChars["Product Name"]) {
                    ssdModel = m
                }
                if ssdFirmwareRevision == nil, let fw = cleanedString(deviceChars["Product Revision Level"]) {
                    ssdFirmwareRevision = fw
                }
                if ssdHardwareSerial == nil, let sn = cleanedString(deviceChars["Serial Number"]) {
                    ssdHardwareSerial = sn
                }
            }
            if ssdModel == nil, let m = cleanedString(props["Model Number"] ?? props["Product Identification"]) {
                ssdModel = m
            }
            if ssdFirmwareRevision == nil, let fw = cleanedString(props["Firmware Revision"] ?? props["Product Revision Level"]) {
                ssdFirmwareRevision = fw
            }
            if ssdHardwareSerial == nil, let sn = cleanedString(props["Serial Number"]) {
                ssdHardwareSerial = sn
            }

            // 3. PCI IDs (on target's NVMe / AHCI / SBP-2 PCI function)
            if pciVendorID == nil, let vid = hexFromProperty(props["vendor-id"]) {
                pciVendorID = vid
            }
            if pciDeviceID == nil, let did = hexFromProperty(props["device-id"]) {
                pciDeviceID = did
            }
            if pciSubsystemID == nil, let sub = hexFromProperty(props["subsystem-id"]) {
                pciSubsystemID = sub
            }

            // 4. USB Target Disk Mode Device (e.g., Apple T2 VID 0x05AC / PID 0x1800) & USB Link Speed
            if className.contains("USBHostDevice") || className.contains("USBDevice") || props["idVendor"] != nil {
                if usbVendorID == nil, let vid = hexFromProperty(props["idVendor"]) {
                    usbVendorID = vid
                }
                if usbProductID == nil, let pid = hexFromProperty(props["idProduct"]) {
                    usbProductID = pid
                }
                if usbProductName == nil,
                   let prod = cleanedString(props["USB Product Name"] ?? props["kUSBProductString"]) {
                    usbProductName = prod
                }
                if usbSerialNumber == nil,
                   let sn = cleanedString(props["USB Serial Number"] ?? props["kUSBSerialNumberString"]),
                   sn.uppercased() != hostSerial {
                    usbSerialNumber = sn
                }
                if usbLinkSpeedMbps == nil,
                   let rawSpd = (props["Device Speed"] as? NSNumber)?.intValue
                    ?? (props["USB Device Speed"] as? NSNumber)?.intValue
                    ?? (props["UsbDeviceSpeed"] as? NSNumber)?.intValue
                    ?? (props["USBSpeed"] as? NSNumber)?.intValue,
                   let mbps = Self.usbSpeedMbps(fromIOKitSpeedValue: rawSpd) {
                    usbLinkSpeedMbps = mbps
                }
            }

            // 5. Parent Thunderbolt Switch / Peer Device Node
            if className.contains("IOThunderboltSwitch") || className.contains("IOThunderboltDevice") || props["Device Model Name"] != nil || props["UID"] != nil {
                // Skip depth-0 Host root switch (Route String == 0)
                let routeString = (props["Route String"] as? NSNumber)?.uint64Value
                let isRemotePeer = (routeString == nil) || (routeString != 0)
                if isRemotePeer {
                    if tbDeviceName == nil,
                       let dName = cleanedString(props["Device Model Name"] ?? props["Device Name"]) {
                        tbDeviceName = dName
                    }
                    if tbVendorName == nil,
                       let vName = cleanedString(props["Vendor Name"]) {
                        tbVendorName = vName
                    }
                    if tbSwitchUID == nil {
                        if let uidNum = props["UID"] as? NSNumber {
                            let val = uidNum.uint64Value
                            if val != 0 {
                                tbSwitchUID = String(format: "0x%016llX", val)
                            }
                        } else if let uidStr = cleanedString(props["UID"]) {
                            tbSwitchUID = uidStr
                        }
                    }
                    if tbLinkSpeedGbps == nil {
                        if let spd = (props["Current Speed"] as? NSNumber)?.intValue ?? (props["Link Speed"] as? NSNumber)?.intValue {
                            // IOKit reports TB2 as 20 Gb/s (or code 2) and TB3 as 40 Gb/s (or code 3/4)
                            if spd >= 30 {
                                tbLinkSpeedGbps = 40
                            } else if spd >= 10 {
                                tbLinkSpeedGbps = 20
                            } else if spd == 3 || spd == 4 {
                                tbLinkSpeedGbps = 40
                            } else if spd == 1 || spd == 2 {
                                tbLinkSpeedGbps = 20
                            }
                        }
                    }
                }
            }

            // 6. Inspect target node's own scalar string properties for exact single-machine identifiers
            let scalarText = props.compactMap { key, value -> String? in
                guard let str = value as? String, !str.isEmpty else { return nil }
                return "\(key)=\(str)"
            }.joined(separator: "\n")
            if !scalarText.isEmpty,
               let unique = IntelTDMModelDetector.extractUniqueSingleModel(from: scalarText, excludingModels: hostExclusions) {
                directIDs.insert(unique.model)
            }

            var parent: io_registry_entry_t = IO_OBJECT_NULL
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            current = IO_OBJECT_NULL
            if kr != KERN_SUCCESS || parent == IO_OBJECT_NULL {
                break
            }
            current = parent
            hop += 1
        }

        return TDMHardwareFingerprint(
            bsdDiskID: wholeDiskID,
            ssdModel: ssdModel,
            ssdFirmwareRevision: ssdFirmwareRevision,
            ssdHardwareSerial: ssdHardwareSerial,
            storageControllerClass: storageControllerClass,
            pciVendorID: pciVendorID,
            pciDeviceID: pciDeviceID,
            pciSubsystemID: pciSubsystemID,
            usbVendorID: usbVendorID,
            usbProductID: usbProductID,
            usbProductName: usbProductName,
            usbSerialNumber: usbSerialNumber,
            thunderboltDeviceName: tbDeviceName,
            thunderboltVendorName: tbVendorName,
            thunderboltSwitchUID: tbSwitchUID,
            thunderboltLinkSpeedGbps: tbLinkSpeedGbps,
            directBusIdentifiers: Array(directIDs).sorted(),
            usbLinkSpeedMbps: usbLinkSpeedMbps
        )
    }

    /// Maps an IOKit `IOUSBHostDevice` / `IOUSBDevice` `"Device Speed"` enum (0–6) or raw Mb/s integer into Mb/s.
    /// - 0: Low Speed (1.5 Mb/s -> 2)
    /// - 1: Full Speed (12 Mb/s)
    /// - 2: High Speed USB 2.0 (480 Mb/s — slow cable!)
    /// - 3: SuperSpeed USB 3.0 (5,000 Mb/s)
    /// - 4: SuperSpeed+ USB 3.2 Gen 2 (10,000 Mb/s)
    /// - 5: SuperSpeed+ 20 Gb/s (20,000 Mb/s)
    /// - 6: USB4 40 Gb/s (40,000 Mb/s)
    static func usbSpeedMbps(fromIOKitSpeedValue raw: Int) -> Int? {
        switch raw {
        case 0: return 2
        case 1: return 12
        case 2: return 480
        case 3: return 5_000
        case 4: return 10_000
        case 5: return 20_000
        case 6: return 40_000
        case 12...120_000: return raw
        default: return nil
        }
    }

    static func emptyFingerprint(for wholeDiskID: String) -> TDMHardwareFingerprint {
        TDMHardwareFingerprint(
            bsdDiskID: wholeDiskID,
            ssdModel: nil,
            ssdFirmwareRevision: nil,
            ssdHardwareSerial: nil,
            storageControllerClass: nil,
            pciVendorID: nil,
            pciDeviceID: nil,
            pciSubsystemID: nil,
            usbVendorID: nil,
            usbProductID: nil,
            usbProductName: nil,
            usbSerialNumber: nil,
            thunderboltDeviceName: nil,
            thunderboltVendorName: nil,
            thunderboltSwitchUID: nil,
            thunderboltLinkSpeedGbps: nil,
            directBusIdentifiers: []
        )
    }

    // MARK: - Candidate-Set Zero-⊘ Compatibility Classifier (Pure & Unit-Testable!)

    /// Classifies a blank/OS-less TDM disk using its real hardware fingerprint against the official Intel catalog.
    ///
    /// **Zero-Prohibitory-Sign (`⊘`) Invariant:**
    /// - Returns `.verifiedExact` ONLY when hardware uniquely identifies 1 exact model.
    /// - Returns `.hardwareUniformOS` ONLY when EVERY candidate model in the narrowed hardware group shares
    ///   the **exact same `latestOSMajor`** (e.g., `APxxxxM` + `"MacBook Air"` -> 100% Sonoma 14; `SMxxxxG` -> 100% Monterey 12).
    /// - Returns `.hardwareAmbiguousOS` whenever the hardware group spans multiple max OS ceilings
    ///   (e.g., `APxxxxM` without Air/Pro family -> Sonoma 14 vs Sequoia 15; `APxxxxN` -> Sequoia 15 vs Tahoe 26;
    ///   `APxxxxJ` -> Monterey 12 vs Ventura 13). Never guesses the higher OS!
    static func classify(
        fingerprint: TDMHardwareFingerprint,
        catalog: [IntelMacModel]
    ) -> TDMHardwareCandidateResolution {
        let catalogByID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.modelIdentifier, $0) })

        // 1. Direct unique model identifier on the target's own IORegistry ancestor chain
        if fingerprint.directBusIdentifiers.count == 1,
           let exactID = fingerprint.directBusIdentifiers.first,
           let exactModel = catalogByID[exactID] {
            return TDMHardwareCandidateResolution(
                tier: .verifiedExact,
                exactModelIdentifier: exactID,
                candidateModelIDs: [exactID],
                quickConfirmBranches: [],
                safeCommonMaxOSMajor: exactModel.latestOSMajor,
                safeCommonMaxOSName: exactModel.latestOSName,
                generationSummary: exactModel.marketingName,
                sourceLabel: "IOKit Target Bus Descriptor"
            )
        }

        // 2. Narrow candidate pool using deterministic Apple SSD series + controller + TB link telemetry
        let series = fingerprint.appleSSDSeriesLetter
        let familyHint = fingerprint.inferredThunderboltFamily
        var candidateModels: [IntelMacModel] = []
        var generationLabel: String?
        var sourceLabel: String?

        switch series {
        case "N":
            // 2019–2020 Apple T2 Macs (N-series NVMe SSD)
            let nSeriesIDs: Set<String> = [
                "MacBookAir9,1", "MacBookPro16,1", "MacBookPro16,2", "MacBookPro16,3", "MacBookPro16,4",
                "iMac20,1", "iMac20,2", "MacPro7,1"
            ]
            candidateModels = catalog.filter { nSeriesIDs.contains($0.modelIdentifier) }
            generationLabel = "2019–2020 Apple T2 Mac (\(fingerprint.ssdModel ?? "APxxxxN"))"
            sourceLabel = "SSD Series N (T2 Hardware)"

        case "M":
            // 2017–2019 Apple T2 Macs (M-series NVMe SSD) — spans Sonoma 14 (Air8,x) AND Sequoia 15 (Pro15,x / Macmini8,1 / iMacPro1,1)!
            let mSeriesIDs: Set<String> = [
                "MacBookAir8,1", "MacBookAir8,2",
                "MacBookPro15,1", "MacBookPro15,2", "MacBookPro15,3", "MacBookPro15,4",
                "Macmini8,1", "iMacPro1,1"
            ]
            candidateModels = catalog.filter { mSeriesIDs.contains($0.modelIdentifier) }
            generationLabel = "2017–2019 Apple T2 Mac (\(fingerprint.ssdModel ?? "APxxxxM"))"
            sourceLabel = "SSD Series M (T2 Hardware)"

        case "L":
            // 2017–2019 Desktop iMac PCIe NVMe SSD (L-series) — spans Ventura 13 (iMac18,x) AND Sequoia 15 (iMac19,x)!
            let lSeriesIDs: Set<String> = [
                "iMac18,1", "iMac18,2", "iMac18,3",
                "iMac19,1", "iMac19,2"
            ]
            candidateModels = catalog.filter { lSeriesIDs.contains($0.modelIdentifier) }
            generationLabel = "2017–2019 Intel iMac (\(fingerprint.ssdModel ?? "APxxxxL"))"
            sourceLabel = "SSD Series L (iMac NVMe)"

        case "J":
            // 2016–2017 Non-T2 Apple NVMe Macs (J-series) — spans Monterey 12 (2016) AND Ventura 13 (2017)!
            let jSeriesIDs: Set<String> = [
                "MacBookPro13,1", "MacBookPro13,2", "MacBookPro13,3",
                "MacBookPro14,1", "MacBookPro14,2", "MacBookPro14,3",
                "MacBook10,1"
            ]
            candidateModels = catalog.filter { jSeriesIDs.contains($0.modelIdentifier) }
            generationLabel = "2016–2017 Intel Mac (\(fingerprint.ssdModel ?? "APxxxxJ"))"
            sourceLabel = "SSD Series J (NVMe Hardware)"

        case "G":
            // 2015–2017 PCIe Gen3 AHCI/NVMe Intel Macs — ALL max out at macOS Monterey 12!
            let gSeriesIDs: Set<String> = [
                "MacBookAir7,1", "MacBookAir7,2",
                "MacBookPro11,4", "MacBookPro11,5", "MacBookPro12,1",
                "iMac16,1", "iMac16,2", "iMac17,1"
            ]
            candidateModels = catalog.filter { gSeriesIDs.contains($0.modelIdentifier) }
            generationLabel = "2015–2017 Intel Mac (\(fingerprint.ssdModel ?? "SM/SDxxxxG"))"
            sourceLabel = "SSD Series G (PCIe Gen3)"

        case "F", "E":
            // 2013–2014 PCIe Gen2 Intel Macs (SM/SD/TSxxxE or F) — ALL max out at macOS Big Sur 11!
            let fSeriesIDs: Set<String> = [
                "MacBookAir6,1", "MacBookAir6,2",
                "MacBookPro11,1", "MacBookPro11,2", "MacBookPro11,3"
            ]
            candidateModels = catalog.filter { fSeriesIDs.contains($0.modelIdentifier) }
            generationLabel = "2013–2014 Intel Mac (\(fingerprint.ssdModel ?? "SM/SDxxxxF"))"
            sourceLabel = "SSD Series F (PCIe Gen2)"

        default:
            // No Apple SSD letter matched — check if storage controller / USB PID still proves Apple T2 hardware
            if fingerprint.isAppleT2Storage {
                candidateModels = catalog.filter { $0.hasT2 }
                generationLabel = "Apple T2 Intel Mac (2017–2020)"
                sourceLabel = "Apple T2 Storage Controller"
            }
        }

        // 3. Apply Thunderbolt family narrowing if parent switch reported family (e.g. "MacBook Air" vs "MacBook Pro")
        if let familyHint, !candidateModels.isEmpty {
            let familyFiltered = candidateModels.filter { $0.family.caseInsensitiveCompare(familyHint) == .orderedSame }
            if !familyFiltered.isEmpty {
                candidateModels = familyFiltered
                if let gen = generationLabel {
                    generationLabel = "\(familyHint) • \(gen)"
                }
            }
        } else if let familyHint, candidateModels.isEmpty {
            // Even without an Apple SSD series letter, Thunderbolt switch family + link speed narrows candidates
            var pool = catalog.filter { $0.family.caseInsensitiveCompare(familyHint) == .orderedSame }
            if let speed = fingerprint.thunderboltLinkSpeedGbps {
                if speed <= 20 && !fingerprint.isAppleT2Storage {
                    // Thunderbolt 2 (20 Gb/s) = pre-2016/2017 Air & Retina Macs (non-T2; never filter out T2 Macs on degraded cables)
                    pool = pool.filter { !$0.hasT2 && $0.year <= 2017 }
                } else if speed >= 40 {
                    // Thunderbolt 3 (40 Gb/s) = 2016+ Intel Macs
                    pool = pool.filter { $0.year >= 2016 }
                }
            }
            if !pool.isEmpty {
                candidateModels = pool
                let tbGen = (fingerprint.thunderboltLinkSpeedGbps ?? 0) >= 40 ? "TB3" : "TB2"
                generationLabel = "\(familyHint) (\(tbGen) Target Disk Mode)"
                sourceLabel = "Thunderbolt Peer Switch"
            }
        }

        guard !candidateModels.isEmpty else {
            return TDMHardwareCandidateResolution(
                tier: .unknownExternal,
                exactModelIdentifier: nil,
                candidateModelIDs: [],
                quickConfirmBranches: [],
                safeCommonMaxOSMajor: nil,
                safeCommonMaxOSName: nil,
                generationSummary: nil,
                sourceLabel: nil
            )
        }

        // 4. If narrowing yielded a single exact model!
        if candidateModels.count == 1, let only = candidateModels.first {
            return TDMHardwareCandidateResolution(
                tier: .verifiedExact,
                exactModelIdentifier: only.modelIdentifier,
                candidateModelIDs: [only.modelIdentifier],
                quickConfirmBranches: [],
                safeCommonMaxOSMajor: only.latestOSMajor,
                safeCommonMaxOSName: only.latestOSName,
                generationSummary: generationLabel ?? only.marketingName,
                sourceLabel: sourceLabel
            )
        }

        // 5. Evaluate OS ceilings across all candidates (Zero-⊘ Invariant!)
        let distinctMajors = Set(candidateModels.map(\.latestOSMajor))
        let minOSModel = candidateModels.min(by: { $0.latestOSMajor < $1.latestOSMajor })

        if distinctMajors.count == 1, let uniform = candidateModels.first {
            // ALL candidates share the EXACT same max official macOS -> 100% safe to auto-select!
            return TDMHardwareCandidateResolution(
                tier: .hardwareUniformOS,
                exactModelIdentifier: nil,
                candidateModelIDs: candidateModels.map(\.modelIdentifier),
                quickConfirmBranches: buildQuickConfirmBranches(from: candidateModels),
                safeCommonMaxOSMajor: uniform.latestOSMajor,
                safeCommonMaxOSName: uniform.latestOSName,
                generationSummary: generationLabel,
                sourceLabel: sourceLabel
            )
        }

        // 6. Candidates span 2+ different max macOS versions (Ambiguous OS Boundary -> NEVER guess higher OS!)
        return TDMHardwareCandidateResolution(
            tier: .hardwareAmbiguousOS,
            exactModelIdentifier: nil,
            candidateModelIDs: candidateModels.map(\.modelIdentifier),
            quickConfirmBranches: buildQuickConfirmBranches(from: candidateModels),
            safeCommonMaxOSMajor: minOSModel?.latestOSMajor,
            safeCommonMaxOSName: minOSModel?.latestOSName,
            generationSummary: generationLabel,
            sourceLabel: sourceLabel
        )
    }

    /// Cross-verifies whether a proposed Intel model (e.g., from a recent T2 DFU Handoff record)
    /// is hardware-compatible with a detected blank disk's IOKit fingerprint (prevents cross-Mac cache poisoning!).
    static func isModelCompatible(
        _ modelID: String,
        with fingerprint: TDMHardwareFingerprint,
        catalog: [IntelMacModel]
    ) -> Bool {
        guard let model = catalog.first(where: { $0.modelIdentifier == modelID }) else {
            return false
        }
        // A T2 DFU model must only bind to T2 storage or Thunderbolt/USB Apple SSD targets, never an older non-T2 series (E/F/G/J/L)
        if let series = fingerprint.appleSSDSeriesLetter {
            if model.hasT2 && !["M", "N"].contains(series) {
                return false
            }
            if !model.hasT2 && ["M", "N"].contains(series) {
                return false
            }
        }
        // If Thunderbolt peer explicitly reports a Mac family (e.g., "MacBook Air" vs "MacBook Pro"), enforce family match!
        if let tbFamily = fingerprint.inferredThunderboltFamily,
           tbFamily.caseInsensitiveCompare(model.family) != .orderedSame {
            return false
        }
        // If classification produced a non-empty candidate list, verify the proposed model belongs to it
        let resolution = classify(fingerprint: fingerprint, catalog: catalog)
        if !resolution.candidateModelIDs.isEmpty && !resolution.candidateModelIDs.contains(modelID) {
            return false
        }
        return true
    }

    /// Groups candidate models into clean 1-click technician disambiguation chips by `(Family, MaxOSMajor)`.
    private static func buildQuickConfirmBranches(from candidates: [IntelMacModel]) -> [TDMOSBranchOption] {
        struct BranchKey: Hashable {
            let family: String
            let maxOSMajor: Int
            let maxOSName: String
        }

        var grouped: [BranchKey: [IntelMacModel]] = [:]
        for model in candidates {
            let key = BranchKey(family: model.family, maxOSMajor: model.latestOSMajor, maxOSName: model.latestOSName)
            grouped[key, default: []].append(model)
        }

        return grouped
            .sorted { lhs, rhs in
                if lhs.key.maxOSMajor != rhs.key.maxOSMajor {
                    return lhs.key.maxOSMajor < rhs.key.maxOSMajor
                }
                return lhs.key.family < rhs.key.family
            }
            .compactMap { key, models in
                guard let rep = models.first else { return nil }
                let years = Set(models.map(\.year)).sorted()
                let yearLabel: String
                if let firstY = years.first, let lastY = years.last {
                    yearLabel = firstY == lastY ? "\(firstY)" : "\(firstY)–\(lastY)"
                } else {
                    yearLabel = ""
                }
                let aNums = Array(Set(models.compactMap { IntelTDMModelDetector.aNumber(forModelIdentifier: $0.modelIdentifier) })).sorted()
                let aSummary = aNums.isEmpty ? "" : aNums.joined(separator: "/")
                let detailParts = [aSummary, yearLabel].filter { !$0.isEmpty }.joined(separator: ", ")
                let label = detailParts.isEmpty
                    ? "\(key.family) → \(key.maxOSName) \(key.maxOSMajor)"
                    : "\(key.family) (\(detailParts)) → \(key.maxOSName) \(key.maxOSMajor)"
                return TDMOSBranchOption(
                    id: "\(key.family)-\(key.maxOSMajor)",
                    label: label,
                    representativeModelID: rep.modelIdentifier,
                    candidateModelIDs: models.map(\.modelIdentifier),
                    maxOSName: key.maxOSName,
                    maxOSMajor: key.maxOSMajor,
                    aNumbersSummary: aSummary
                )
            }
    }

    // MARK: - Private IOKit Helpers

    private static func ioClassName(of entry: io_registry_entry_t) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        let kr = IOObjectGetClass(entry, &buffer)
        guard kr == KERN_SUCCESS else { return "" }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func ioProperties(of entry: io_registry_entry_t) -> [String: Any] {
        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(entry, &unmanagedProps, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS, let dict = unmanagedProps?.takeRetainedValue() as? [String: Any] else {
            return [:]
        }
        return dict
    }

    private static func cleanedString(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func hexFromProperty(_ value: Any?) -> String? {
        if let num = value as? NSNumber {
            return String(format: "0x%04x", num.uint32Value)
        }
        if let data = value as? Data, data.count >= 2 {
            // PCI IDs in IORegistry are little-endian 2- or 4-byte buffers
            let val: UInt32
            if data.count >= 4 {
                val = data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian
            } else {
                val = UInt32(data.withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }.littleEndian)
            }
            return String(format: "0x%04x", val & 0xFFFF)
        }
        return nil
    }
}
