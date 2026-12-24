//
//  IntelTDMModelDetector.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation
import os

nonisolated enum IntelTDMDetectionConfidence: String, Equatable, Sendable {
    case verifiedVolume = "Verified: macOS Volume"
    case verifiedPreboot = "Verified: Single-Board Preboot"
    case verifiedHardwareBus = "Verified: Hardware Bus"
    case none = "Blank / Wiped SSD"
}

nonisolated struct IntelTDMDetectionResult: Equatable, Sendable {
    let modelIdentifier: String?
    let serialNumber: String?
    let source: String?
    let confidence: IntelTDMDetectionConfidence

    init(
        modelIdentifier: String?,
        serialNumber: String?,
        source: String?,
        confidence: IntelTDMDetectionConfidence = .none
    ) {
        self.modelIdentifier = modelIdentifier
        self.serialNumber = serialNumber
        self.source = source
        self.confidence = confidence
    }

    static let empty = IntelTDMDetectionResult(
        modelIdentifier: nil,
        serialNumber: nil,
        source: nil,
        confidence: .none
    )
}

nonisolated struct AppleANumberEntry: Identifiable, Hashable, Sendable {
    let aNumber: String
    let modelIdentifiers: [String]
    let summary: String

    var id: String { aNumber }
}

/// High-Precision Intel Target Disk Mode (TDM) Automatic Model Detector (v2.5.1):
/// - Strict Single-Model Invariant: refuses multi-model compatibility lists (`PlatformSupport.plist`,
///   `BuildManifest.plist`, universal `.im4m` manifests) so blank or restored SSDs NEVER guess a wrong model.
/// - Host Mac Exclusion: never returns the Host Mac's own model identifier or Board-ID from bus dumps.
/// - Layer 1: Target-scoped Thunderbolt & USB TDM IORegistry / System Profiler hardware probe
/// - Layer 2: Unencrypted APFS Preboot single-board probe (FileVault-safe, strictly excludes PlatformSupport.plist)
/// - Layer 3: Deep mounted macOS volume probe (MDM record, DiagnosticReports, SystemProfiler plists, hardware lines of install.log)
/// - Layer 4: Verified Apple EFI Board-ID, Marketing String & Bottom-Case `A-Number` lookup tables (2013–2020 Intel Macs)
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

        // MacBook 12-inch (2015–2017)
        "MAC-BE0E8AC46FE800CC": "MacBook8,1",
        "MAC-9AE82516C7C6B903": "MacBook9,1",
        "MAC-EE2EBD4B90B839A8": "MacBook10,1",

        // iMac & iMac Pro (2014–2020)
        "MAC-81E3E92DD6088272": "iMac14,4",
        "MAC-42FD25EABCABB274": "iMac15,1",
        "MAC-FA842E06C61E91C5": "iMac15,1",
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

    // MARK: - Verified Apple T2 iBridge2,x & Internal Board-Config (JxxxAP) -> Intel Mac Model Tables

    static let iBridgeToModel: [String: String] = [
        "IBRIDGE2,1": "iMacPro1,1",
        "IBRIDGE2,3": "MacBookPro15,1",
        "IBRIDGE2,4": "MacBookPro15,2",
        "IBRIDGE2,5": "Macmini8,1",
        "IBRIDGE2,6": "MacPro7,1",
        "IBRIDGE2,7": "MacBookPro15,3",
        "IBRIDGE2,8": "MacBookAir8,1",
        "IBRIDGE2,10": "MacBookPro15,4",
        "IBRIDGE2,12": "MacBookAir8,2",
        "IBRIDGE2,14": "MacBookPro16,1",
        "IBRIDGE2,15": "MacBookAir9,1",
        "IBRIDGE2,16": "MacBookPro16,2",
        "IBRIDGE2,19": "iMac20,1",
        "IBRIDGE2,20": "iMac20,2",
        "IBRIDGE2,21": "MacBookPro16,3",
        "IBRIDGE2,22": "MacBookPro16,4"
    ]

    static let boardConfigToModel: [String: String] = [
        "J137AP": "iMacPro1,1",
        "J680AP": "MacBookPro15,1",
        "J132AP": "MacBookPro15,2",
        "J174AP": "Macmini8,1",
        "J160AP": "MacPro7,1",
        "J780AP": "MacBookPro15,3",
        "J140KAP": "MacBookAir8,1",
        "J213AP": "MacBookPro15,4",
        "J140AAP": "MacBookAir8,2",
        "J152FAP": "MacBookPro16,1",
        "J230KAP": "MacBookAir9,1",
        "J214KAP": "MacBookPro16,2",
        "J185AP": "iMac20,1",
        "J185FAP": "iMac20,2",
        "J223AP": "MacBookPro16,3",
        "J215AP": "MacBookPro16,4"
    ]

    static let efiCapsulePrefixToModel: [String: String] = [
        "MBA61": "MacBookAir6,1", "MBA62": "MacBookAir6,2",
        "MBA71": "MacBookAir7,1", "MBA72": "MacBookAir7,2",
        "MBA81": "MacBookAir8,1", "MBA82": "MacBookAir8,2",
        "MBA91": "MacBookAir9,1",
        "MBP111": "MacBookPro11,1", "MBP112": "MacBookPro11,2", "MBP113": "MacBookPro11,3",
        "MBP114": "MacBookPro11,4", "MBP115": "MacBookPro11,5",
        "MBP121": "MacBookPro12,1",
        "MBP131": "MacBookPro13,1", "MBP132": "MacBookPro13,2", "MBP133": "MacBookPro13,3",
        "MBP141": "MacBookPro14,1", "MBP142": "MacBookPro14,2", "MBP143": "MacBookPro14,3",
        "MBP151": "MacBookPro15,1", "MBP152": "MacBookPro15,2", "MBP153": "MacBookPro15,3", "MBP154": "MacBookPro15,4",
        "MBP161": "MacBookPro16,1", "MBP162": "MacBookPro16,2", "MBP163": "MacBookPro16,3", "MBP164": "MacBookPro16,4",
        "MB81": "MacBook8,1", "MB91": "MacBook9,1", "MB101": "MacBook10,1",
        "IM144": "iMac14,4", "IM151": "iMac15,1", "IM161": "iMac16,1", "IM162": "iMac16,2", "IM171": "iMac17,1",
        "IM181": "iMac18,1", "IM182": "iMac18,2", "IM183": "iMac18,3",
        "IM191": "iMac19,1", "IM192": "iMac19,2", "IM201": "iMac20,1", "IM202": "iMac20,2",
        "IMP11": "iMacPro1,1",
        "MM71": "Macmini7,1", "MM81": "Macmini8,1",
        "MP61": "MacPro6,1", "MP71": "MacPro7,1"
    ]

    // MARK: - Verified Apple Bottom-Case A-Number -> Intel Model Identifier Table (2013–2020)

    static let aNumberCatalog: [AppleANumberEntry] = [
        // MacBook Air (Intel)
        AppleANumberEntry(aNumber: "A1465", modelIdentifiers: ["MacBookAir7,1", "MacBookAir6,1"], summary: "MacBook Air 11-inch (2013–2015)"),
        AppleANumberEntry(aNumber: "A1466", modelIdentifiers: ["MacBookAir7,2", "MacBookAir6,2"], summary: "MacBook Air 13-inch (2013–2017)"),
        AppleANumberEntry(aNumber: "A1932", modelIdentifiers: ["MacBookAir8,2", "MacBookAir8,1"], summary: "MacBook Air Retina 13-inch (2018–2019, T2)"),
        AppleANumberEntry(aNumber: "A2179", modelIdentifiers: ["MacBookAir9,1"], summary: "MacBook Air Retina 13-inch (2020 Intel, T2)"),

        // MacBook Pro 13-inch (Intel)
        AppleANumberEntry(aNumber: "A1502", modelIdentifiers: ["MacBookPro12,1", "MacBookPro11,1"], summary: "MacBook Pro Retina 13-inch (2013–2015)"),
        AppleANumberEntry(aNumber: "A1708", modelIdentifiers: ["MacBookPro14,1", "MacBookPro13,1"], summary: "MacBook Pro 13-inch (2016–2017, 2 TB3 Ports)"),
        AppleANumberEntry(aNumber: "A1706", modelIdentifiers: ["MacBookPro14,2", "MacBookPro13,2"], summary: "MacBook Pro 13-inch (2016–2017, 4 TB3 Ports)"),
        AppleANumberEntry(aNumber: "A1989", modelIdentifiers: ["MacBookPro15,2"], summary: "MacBook Pro 13-inch (2018–2019, 4 TB3 Ports, T2)"),
        AppleANumberEntry(aNumber: "A2159", modelIdentifiers: ["MacBookPro15,4"], summary: "MacBook Pro 13-inch (2019, 2 TB3 Ports, T2)"),
        AppleANumberEntry(aNumber: "A2251", modelIdentifiers: ["MacBookPro16,2"], summary: "MacBook Pro 13-inch (2020, 4 TB3 Ports, T2)"),
        AppleANumberEntry(aNumber: "A2289", modelIdentifiers: ["MacBookPro16,3"], summary: "MacBook Pro 13-inch (2020, 2 TB3 Ports, T2)"),

        // MacBook Pro 15-inch & 16-inch (Intel)
        AppleANumberEntry(aNumber: "A1398", modelIdentifiers: ["MacBookPro11,4", "MacBookPro11,5", "MacBookPro11,2", "MacBookPro11,3"], summary: "MacBook Pro Retina 15-inch (2013–2015)"),
        AppleANumberEntry(aNumber: "A1707", modelIdentifiers: ["MacBookPro14,3", "MacBookPro13,3"], summary: "MacBook Pro 15-inch (2016–2017)"),
        AppleANumberEntry(aNumber: "A1990", modelIdentifiers: ["MacBookPro15,1", "MacBookPro15,3"], summary: "MacBook Pro 15-inch (2018–2019, T2)"),
        AppleANumberEntry(aNumber: "A2141", modelIdentifiers: ["MacBookPro16,1", "MacBookPro16,4"], summary: "MacBook Pro 16-inch (2019, T2)"),

        // MacBook 12-inch
        AppleANumberEntry(aNumber: "A1534", modelIdentifiers: ["MacBook10,1", "MacBook9,1", "MacBook8,1"], summary: "MacBook 12-inch Retina (2015–2017)"),

        // iMac & iMac Pro
        AppleANumberEntry(aNumber: "A1418", modelIdentifiers: ["iMac18,2", "iMac18,1", "iMac16,2", "iMac16,1", "iMac14,4"], summary: "iMac 21.5-inch (2014–2017)"),
        AppleANumberEntry(aNumber: "A1419", modelIdentifiers: ["iMac18,3", "iMac17,1", "iMac15,1"], summary: "iMac 27-inch Retina 5K (2014–2017)"),
        AppleANumberEntry(aNumber: "A2116", modelIdentifiers: ["iMac19,2"], summary: "iMac 21.5-inch Retina 4K (2019)"),
        AppleANumberEntry(aNumber: "A2115", modelIdentifiers: ["iMac20,1", "iMac20,2", "iMac19,1"], summary: "iMac 27-inch Retina 5K (2019–2020)"),
        AppleANumberEntry(aNumber: "A1862", modelIdentifiers: ["iMacPro1,1"], summary: "iMac Pro 27-inch (2017, T2)"),

        // Mac mini & Mac Pro
        AppleANumberEntry(aNumber: "A1347", modelIdentifiers: ["Macmini7,1"], summary: "Mac mini (Late 2014)"),
        AppleANumberEntry(aNumber: "A1993", modelIdentifiers: ["Macmini8,1"], summary: "Mac mini (2018, T2)"),
        AppleANumberEntry(aNumber: "A1481", modelIdentifiers: ["MacPro6,1"], summary: "Mac Pro (Late 2013)"),
        AppleANumberEntry(aNumber: "A1991", modelIdentifiers: ["MacPro7,1"], summary: "Mac Pro (2019, T2)")
    ]

    /// Looks up matching Intel Mac models by bottom-case Apple `A-Number` (e.g. `A2179` or `2179`),
    /// model identifier (`MacBookAir9,1`), or marketing name substring from the loaded catalog.
    static func lookupModels(query: String, in catalog: [IntelMacModel]) -> [IntelMacModel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return catalog }
        let upper = trimmed.uppercased()

        // Direct A-number match (e.g. "A2179" or "2179")
        let normalizedA: String = upper.hasPrefix("A") ? upper : "A\(upper)"
        if let entry = aNumberCatalog.first(where: { $0.aNumber == normalizedA }) {
            let order = Dictionary(uniqueKeysWithValues: entry.modelIdentifiers.enumerated().map { ($1, $0) })
            let matched = catalog.filter { order[$0.modelIdentifier] != nil }
                .sorted { (order[$0.modelIdentifier] ?? 99) < (order[$1.modelIdentifier] ?? 99) }
            if !matched.isEmpty {
                return matched
            }
        }

        // Partial A-number prefix match (e.g. "A21")
        if upper.hasPrefix("A") && upper.count >= 2 && upper.dropFirst().allSatisfy(\.isNumber) {
            let matchingIDs = Set(
                aNumberCatalog
                    .filter { $0.aNumber.hasPrefix(upper) }
                    .flatMap(\.modelIdentifiers)
            )
            if !matchingIDs.isEmpty {
                return catalog.filter { matchingIDs.contains($0.modelIdentifier) }
            }
        }

        // Fallback: model identifier, marketing name, or year match
        return catalog.filter { model in
            model.modelIdentifier.localizedCaseInsensitiveContains(trimmed)
                || model.marketingName.localizedCaseInsensitiveContains(trimmed)
                || "\(model.year)".contains(trimmed)
        }
    }

    /// Returns the `A-Number` string (e.g., `A2179`) for a known Intel model identifier.
    static func aNumber(forModelIdentifier modelIdentifier: String) -> String? {
        aNumberCatalog.first(where: { $0.modelIdentifiers.contains(modelIdentifier) })?.aNumber
    }

    /// Maps an Apple EFI Board-ID (e.g. `Mac-CAD6701F7CEA0921`) to its exact Intel Model Identifier (`MacBookPro14,2`).
    static func modelIdentifier(forBoardID boardID: String) -> String? {
        let normalized = boardID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return boardIDToModel[normalized]
    }

    private static let modelIDRegex = try? NSRegularExpression(
        pattern: #"\b(MacBookPro|MacBookAir|MacBook|iMacPro|iMac|Macmini|MacPro)\d+,\d+\b"#
    )
    private static let iBridgeRegex = try? NSRegularExpression(
        pattern: #"\biBridge2,\d+\b"#,
        options: [.caseInsensitive]
    )
    private static let boardIDRegex = try? NSRegularExpression(
        pattern: #"\bMac-[0-9A-Fa-f]{16}\b"#,
        options: [.caseInsensitive]
    )
    private static let jBoardRegex = try? NSRegularExpression(
        pattern: #"\bJ\d{3}[A-Za-z]?AP\b"#,
        options: [.caseInsensitive]
    )

    /// Extracts ALL distinct Intel model identifiers resolved from direct model IDs and Apple EFI Board-IDs in `text`.
    static func extractAllIntelModels(in text: String) -> (directModels: Set<String>, boardModels: Set<String>) {
        var direct: Set<String> = []
        let fullRange = NSRange(text.startIndex..., in: text)

        if let modelRegex = Self.modelIDRegex {
            let matches = modelRegex.matches(in: text, range: fullRange)
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                let candidate = String(text[range])
                if !DiskDiscoveryService.isAppleSiliconModelIdentifier(candidate) {
                    direct.insert(candidate)
                }
            }
        }

        if let iBridgeRegex = Self.iBridgeRegex {
            let matches = iBridgeRegex.matches(in: text, range: fullRange)
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                let key = String(text[range]).uppercased()
                if let resolved = iBridgeToModel[key] {
                    direct.insert(resolved)
                }
            }
        }

        var board: Set<String> = []
        if let boardRegex = Self.boardIDRegex {
            let matches = boardRegex.matches(in: text, range: fullRange)
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                let candidate = String(text[range])
                if let resolved = modelIdentifier(forBoardID: candidate) {
                    board.insert(resolved)
                }
            }
        }

        if let jBoardRegex = Self.jBoardRegex {
            let matches = jBoardRegex.matches(in: text, range: fullRange)
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                let key = String(text[range]).uppercased()
                if let resolved = boardConfigToModel[key] {
                    board.insert(resolved)
                }
            }
        }

        return (direct, board)
    }

    /// Strict Single-Model Extractor:
    /// Returns a model ONLY if `text` resolves to **exactly ONE** unique Intel Mac model (ignoring any
    /// multi-model compatibility lists like `PlatformSupport.plist`, `BuildManifest.plist`, or universal `.im4m`).
    static func extractUniqueSingleModel(
        from text: String,
        excludingModels: Set<String> = []
    ) -> (model: String, viaBoardID: Bool)? {
        let found = extractAllIntelModels(in: text)
        let combined = found.directModels.union(found.boardModels).subtracting(excludingModels)
        guard combined.count == 1, let only = combined.first else {
            return nil
        }
        let viaBoardOnly = !found.directModels.contains(only) && found.boardModels.contains(only)
        return (only, viaBoardOnly)
    }

    /// Backwards-compatible wrapper that strictly enforces the single-model invariant.
    static func extractModelFromBoardID(in text: String) -> String? {
        let found = extractAllIntelModels(in: text)
        guard found.boardModels.count == 1, let only = found.boardModels.first else { return nil }
        return only
    }

    /// Backwards-compatible wrapper that strictly enforces the single-model invariant.
    static func extractModelFromAnyText(_ text: String) -> (model: String, viaBoardID: Bool)? {
        extractUniqueSingleModel(from: text)
    }

    /// Matches human-readable `CPU Names` marketing strings written by macOS About This Mac inside
    /// `/Users/<user>/Library/Preferences/com.apple.SystemProfiler.plist` (e.g.
    /// `"MacBook Pro (13-inch, 2017, Four Thunderbolt 3 Ports)"` -> `MacBookPro14,2`).
    static func matchModelFromMarketingString(_ raw: String) -> String? {
        let s = raw.lowercased()
        guard !s.isEmpty else { return nil }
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
            if s.contains("2015") { return "MacBook8,1" }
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
                if (s.contains("mid 2015") || s.contains("mid-2015")) && (s.contains("27-inch") || s.contains("5k")) { return "iMac15,1" }
                if s.contains("27-inch") || s.contains("5k") { return "iMac17,1" }
                if s.contains("4k") { return "iMac16,2" }
                return "iMac16,1"
            }
            if s.contains("2014") {
                if s.contains("27-inch") || s.contains("5k") { return "iMac15,1" }
                return "iMac14,4"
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

    // MARK: - Layer 3: Deep Mounted macOS Volume Inspection (External Targets Only)

    static func inspectMountedVolume(at mountPoint: String) -> IntelTDMDetectionResult {
        // Hard safety guard: never inspect the Host Mac root volume as a TDM target
        if mountPoint == "/" || mountPoint == "/System/Volumes/Data" {
            return .empty
        }

        let fm = FileManager.default
        let dataCompanionPath = "\(mountPoint) - Data"
        let dataRoots: [String]
        if fm.fileExists(atPath: dataCompanionPath) && dataCompanionPath != mountPoint {
            dataRoots = [dataCompanionPath, mountPoint]
        } else {
            dataRoots = [mountPoint]
        }

        var detectedModel: String?
        var detectedSource: String?
        var detectedSerial: String?

        // 3A. MDM / DEP Activation Record (serial + single-machine model)
        for root in dataRoots {
            let activationPlist = "\(root)/private/var/db/ConfigurationProfiles/Settings/.cloudConfigRecordFound"
            if let data = try? Data(contentsOf: URL(fileURLWithPath: activationPlist)),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                if detectedSerial == nil, let sn = plist["SerialNumber"] as? String, !sn.isEmpty {
                    detectedSerial = sn
                }
                if detectedModel == nil, let found = extractUniqueSingleModel(from: String(describing: plist)) {
                    detectedModel = found.model
                    detectedSource = "MDM Activation Record"
                }
            }
        }

        // 3B. DiagnosticReports (.ips / .diag / .panic) — contains exact Hardware Model of THIS machine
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

        // 3C. User & System SystemProfiler plists (About This Mac writes CPU Names)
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
                    if let found = extractUniqueSingleModel(from: dumped) {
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

        // 3D. /private/var/log/install.log — ONLY explicit hardware identification lines (never compatibility arrays)
        if detectedModel == nil {
            for root in dataRoots {
                let installLog = "\(root)/private/var/log/install.log"
                if let found = scanInstallLogHardwareLines(at: installLog) {
                    detectedModel = found.model
                    detectedSource = found.viaBoardID ? "macOS Install Log (Board-ID)" : "macOS Install Log"
                    break
                }
            }
        }

        return IntelTDMDetectionResult(
            modelIdentifier: detectedModel,
            serialNumber: detectedSerial,
            source: detectedSource,
            confidence: detectedModel != nil ? .verifiedVolume : .none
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
            if let found = extractUniqueSingleModel(from: text) {
                return found.model
            }
        }
        return nil
    }

    /// Scans `install.log` strictly for explicit machine hardware lines (`hw.model`, `Hardware Model`,
    /// `Machine Model`, `board-id`) so compatibility/exclusion lists in installer logs never cause false matches.
    static func scanInstallLogHardwareLines(fromText text: String) -> (model: String, viaBoardID: Bool)? {
        let hardwareMarkers = ["hw.model", "hardware model", "machine model", "board-id", "boardid"]
        let matchingLines = text
            .components(separatedBy: .newlines)
            .filter { line in
                let lower = line.lowercased()
                return hardwareMarkers.contains(where: { lower.contains($0) })
            }
            .joined(separator: "\n")
        guard !matchingLines.isEmpty else { return nil }
        return extractUniqueSingleModel(from: matchingLines)
    }

    private static func scanInstallLogHardwareLines(at path: String) -> (model: String, viaBoardID: Bool)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 32768),
              let headText = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .ascii) else {
            return nil
        }
        return scanInstallLogHardwareLines(fromText: headText)
    }

    // MARK: - Layer 2: Unencrypted APFS Preboot Probe (FileVault-Safe, Single-Board Strict)

    private struct CachedPartitionProbe {
        let result: IntelTDMDetectionResult
        let probedAt: TimeInterval
    }

    private static let partitionProbeCacheLock = OSAllocatedUnfairLock(initialState: [String: CachedPartitionProbe]())
    private static let partitionProbeCacheTTL: TimeInterval = 12.0

    private static func cachedProbeResult(forKey key: String) -> IntelTDMDetectionResult? {
        let now = ProcessInfo.processInfo.systemUptime
        return partitionProbeCacheLock.withLock { cache in
            guard let entry = cache[key] else { return nil }
            if now - entry.probedAt <= partitionProbeCacheTTL {
                return entry.result
            }
            cache.removeValue(forKey: key)
            return nil
        }
    }

    private static func storeProbeResult(_ result: IntelTDMDetectionResult, forKey key: String) {
        let now = ProcessInfo.processInfo.systemUptime
        partitionProbeCacheLock.withLock { cache in
            cache[key] = CachedPartitionProbe(result: result, probedAt: now)
            if cache.count > 64 {
                cache = cache.filter { now - $0.value.probedAt <= partitionProbeCacheTTL }
            }
        }
    }

    private static func unmountResiliently(_ deviceID: String) {
        if DiskDiscoveryService.runSync("/usr/sbin/diskutil", arguments: ["unmount", deviceID]) == nil {
            _ = DiskDiscoveryService.runSync("/usr/sbin/diskutil", arguments: ["unmount", "force", deviceID])
        }
    }

    /// Inspects an eligible external/TDM disk's unencrypted APFS `Preboot` volume for single-machine
    /// Apple EFI Board-IDs / model metadata.
    ///
    /// CRITICAL ACCURACY FIX (v2.5.1):
    /// Explicitly EXCLUDES `PlatformSupport.plist` and multi-model `BuildManifest.plist` / universal `.im4m`
    /// files (which list 20–30+ supported Macs). Only accepts artifacts that resolve to **exactly ONE** unique Intel model.
    static func inspectUnencryptedPrebootVolume(
        prebootDeviceID: String,
        existingMountPoint: String?
    ) -> IntelTDMDetectionResult {
        var mountPoint = existingMountPoint ?? ""
        var mountedByUs = false
        let cacheKey = "preboot:\(prebootDeviceID)"

        if mountPoint.isEmpty {
            if let cached = cachedProbeResult(forKey: cacheKey) {
                return cached
            }
            guard DiskDiscoveryService.runSync("/usr/sbin/diskutil", arguments: ["mount", "readOnly", prebootDeviceID]) != nil else {
                return .empty
            }
            if let infoData = DiskDiscoveryService.runSync("/usr/sbin/diskutil", arguments: ["info", "-plist", prebootDeviceID]),
               let dict = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
               let mp = dict["MountPoint"] as? String, !mp.isEmpty {
                mountPoint = mp
                mountedByUs = true
            } else {
                unmountResiliently(prebootDeviceID)
                return .empty
            }
        }

        defer {
            if mountedByUs {
                unmountResiliently(prebootDeviceID)
            }
        }

        let result = inspectPrebootDirectory(at: URL(fileURLWithPath: mountPoint))
        if mountedByUs {
            storeProbeResult(result, forKey: cacheKey)
        }
        return result
    }

    /// Pure testable Preboot directory inspector (rejects `PlatformSupport.plist` and multi-model lists).
    static func inspectPrebootDirectory(at rootURL: URL) -> IntelTDMDetectionResult {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return .empty
        }

        let blockedMultiModelFiles: Set<String> = [
            "platformsupport.plist",
            "buildmanifest.plist",
            "restore.plist"
        ]

        for entry in entries {
            // Strictly single-machine Preboot artifacts only (NO PlatformSupport.plist!)
            let candidateFiles = [
                entry.appendingPathComponent("System/Library/CoreServices/BridgeVersion.plist"),
                entry.appendingPathComponent("usr/standalone/i386/SecureBoot.plist"),
                entry.appendingPathComponent("Library/Preferences/SystemConfiguration/com.apple.Boot.plist"),
                entry.appendingPathComponent("RestoreVersion.plist"),
                entry.appendingPathComponent("System/Library/Caches/com.apple.corestorage/EncryptedRoot.plist.wipekey")
            ]

            for fileURL in candidateFiles where fm.fileExists(atPath: fileURL.path) {
                guard !blockedMultiModelFiles.contains(fileURL.lastPathComponent.lowercased()) else { continue }
                if let data = try? Data(contentsOf: fileURL) {
                    if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) {
                        let dumped = String(describing: plist)
                        if let found = extractUniqueSingleModel(from: dumped) {
                            return IntelTDMDetectionResult(
                                modelIdentifier: found.model,
                                serialNumber: nil,
                                source: found.viaBoardID ? "Preboot Board-ID (FileVault-Safe)" : "Preboot Volume",
                                confidence: .verifiedPreboot
                            )
                        }
                    } else if let text = String(data: data, encoding: .ascii),
                              let found = extractUniqueSingleModel(from: text) {
                        return IntelTDMDetectionResult(
                            modelIdentifier: found.model,
                            serialNumber: nil,
                            source: found.viaBoardID ? "Preboot Board-ID (FileVault-Safe)" : "Preboot Volume",
                            confidence: .verifiedPreboot
                        )
                    }
                }
            }

            // Scan single-board personalized firmware manifests only (skip CoreServices multi-model plists)
            let manifestDirs = [
                entry.appendingPathComponent("boot"),
                entry.appendingPathComponent("usr/standalone/firmware")
            ]
            for dir in manifestDirs {
                guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
                    continue
                }
                for file in files.prefix(12) {
                    let lowerName = file.lastPathComponent.lowercased()
                    guard !blockedMultiModelFiles.contains(lowerName) else { continue }
                    let ext = file.pathExtension.lowercased()
                    guard ext == "plist" || ext == "im4m" || lowerName.contains("manifest") else {
                        continue
                    }
                    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    guard size > 0 && size <= 512_000 else { continue }
                    if let data = try? Data(contentsOf: file),
                       let ascii = String(data: data, encoding: .isoLatin1),
                       let found = extractUniqueSingleModel(from: ascii) {
                        return IntelTDMDetectionResult(
                            modelIdentifier: found.model,
                            serialNumber: nil,
                            source: found.viaBoardID ? "Preboot Personalized Manifest (Board-ID)" : "Preboot Personalized Manifest",
                            confidence: .verifiedPreboot
                        )
                    }
                }
            }
        }

        return .empty
    }

    /// Inspects an external/TDM disk's unencrypted APFS `Recovery` volume when `Preboot` is absent
    /// (e.g., user erased Macintosh HD in Disk Utility leaving an untouched Recovery volume).
    static func inspectUnencryptedRecoveryVolume(
        recoveryDeviceID: String,
        existingMountPoint: String?
    ) -> IntelTDMDetectionResult {
        let hit = inspectUnencryptedPrebootVolume(
            prebootDeviceID: recoveryDeviceID,
            existingMountPoint: existingMountPoint
        )
        guard let model = hit.modelIdentifier else { return .empty }
        return IntelTDMDetectionResult(
            modelIdentifier: model,
            serialNumber: hit.serialNumber,
            source: "Recovery Volume (Single-Board)",
            confidence: .verifiedPreboot
        )
    }

    /// Inspects an external/TDM disk's `EFI` System Partition (`diskNs1`, FAT32) read-only for Apple EFI
    /// firmware update capsules (`/EFI/APPLE/FIRMWARE/MBP142_*.scap` / `*.fd`) that survive OS volume erases.
    static func inspectEFISystemPartition(
        efiDeviceID: String,
        existingMountPoint: String?
    ) -> IntelTDMDetectionResult {
        var mountPoint = existingMountPoint ?? ""
        var mountedByUs = false
        let cacheKey = "efi:\(efiDeviceID)"

        if mountPoint.isEmpty {
            if let cached = cachedProbeResult(forKey: cacheKey) {
                return cached
            }
            guard DiskDiscoveryService.runSync("/usr/sbin/diskutil", arguments: ["mount", "readOnly", efiDeviceID]) != nil else {
                return .empty
            }
            if let infoData = DiskDiscoveryService.runSync("/usr/sbin/diskutil", arguments: ["info", "-plist", efiDeviceID]),
               let dict = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
               let mp = dict["MountPoint"] as? String, !mp.isEmpty {
                mountPoint = mp
                mountedByUs = true
            } else {
                unmountResiliently(efiDeviceID)
                return .empty
            }
        }

        defer {
            if mountedByUs {
                unmountResiliently(efiDeviceID)
            }
        }

        let result = inspectEFIFirmwareDirectory(at: URL(fileURLWithPath: mountPoint))
        if mountedByUs {
            storeProbeResult(result, forKey: cacheKey)
        }
        return result
    }

    /// Pure testable EFI partition firmware capsule inspector (strictly requires 1 unique model across all capsules).
    static func inspectEFIFirmwareDirectory(at espRootURL: URL) -> IntelTDMDetectionResult {
        let fm = FileManager.default
        let firmwareDir = espRootURL.appendingPathComponent("EFI/APPLE/FIRMWARE", isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(at: firmwareDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return .empty
        }

        var matchedModels: Set<String> = []
        for file in files {
            let ext = file.pathExtension.lowercased()
            guard ext == "scap" || ext == "fd" || ext == "efi" || ext == "bin" else { continue }
            let upperName = file.deletingPathExtension().lastPathComponent.uppercased()
            // Match prefix before first underscore or dot (e.g., MBP142_0167_B00 -> MBP142)
            let token = upperName.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == "." }).first.map(String.init) ?? upperName
            if let resolved = efiCapsulePrefixToModel[token] {
                matchedModels.insert(resolved)
            }
        }

        guard matchedModels.count == 1, let only = matchedModels.first else {
            return .empty
        }
        return IntelTDMDetectionResult(
            modelIdentifier: only,
            serialNumber: nil,
            source: "EFI Firmware Capsule",
            confidence: .verifiedPreboot
        )
    }

    // MARK: - Layer 1: Target-Scoped Thunderbolt & USB Hardware Bus Probe (Excludes Host Mac!)

    /// Probes macOS IORegistry (`ioreg`) around the specific BSD target disk (`diskN`) and Target Disk Mode
    /// USB/Thunderbolt peer nodes, explicitly excluding the Host Mac's own model identifier & Board-ID.
    static func inspectHardwareBus(forWholeDisk wholeDiskID: String, busProtocol: String) -> IntelTDMDetectionResult {
        let hostExclusions = HostMachineProtection.hostModelExclusionSet()

        // 1. Walk IORegistry strictly rooted at this specific target disk
        if let ioData = DiskDiscoveryService.runSync("/usr/sbin/ioreg", arguments: ["-r", "-n", wholeDiskID, "-l", "-w", "0"]),
           let ioText = String(data: ioData, encoding: .utf8),
           let found = extractUniqueSingleModel(from: ioText, excludingModels: hostExclusions) {
            return IntelTDMDetectionResult(
                modelIdentifier: found.model,
                serialNumber: nil,
                source: found.viaBoardID ? "Hardware Bus Board-ID" : "Hardware Bus Descriptor",
                confidence: .verifiedHardwareBus
            )
        }

        // 2. For Thunderbolt Target Disk Mode: inspect ONLY connected Apple Target Disk Mode peer nodes
        if busProtocol.localizedCaseInsensitiveContains("thunderbolt"),
           let tbData = DiskDiscoveryService.runSync("/usr/sbin/system_profiler", arguments: ["SPThunderboltDataType", "-xml"]),
           let parsed = parseSystemProfilerHardwareHints(plistData: tbData, excludingModels: hostExclusions) {
            return parsed
        }

        // 3. For USB-C & Thunderbolt Target Disk Mode (T2 Intel Macs often report Thunderbolt/PCIe while exposing USB TDM):
        // inspect ONLY Apple Target Disk Mode USB nodes (VID 0x05AC / PID 0x1800 / iBridge2,x)
        if busProtocol.localizedCaseInsensitiveContains("usb")
            || busProtocol.localizedCaseInsensitiveContains("thunderbolt")
            || busProtocol.localizedCaseInsensitiveContains("pci"),
           let usbData = DiskDiscoveryService.runSync("/usr/sbin/system_profiler", arguments: ["SPUSBDataType", "-xml"]),
           let parsed = parseUSBTDMHints(plistData: usbData, excludingModels: hostExclusions) {
            return parsed
        }

        return .empty
    }

    /// Parses `system_profiler SPThunderboltDataType -xml` strictly looking at connected Apple Target Disk Mode
    /// peer nodes (ignoring Host Mac Thunderbolt bus controllers and multi-device hubs).
    static func parseSystemProfilerHardwareHints(
        plistData: Data,
        excludingModels: Set<String> = HostMachineProtection.hostModelExclusionSet()
    ) -> IntelTDMDetectionResult? {
        guard let root = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [[String: Any]] else {
            return nil
        }

        var matchedModels: Set<String> = []

        func walk(_ node: [String: Any], depth: Int) {
            let name = (node["_name"] as? String) ?? ""
            let deviceName = (node["device_name_key"] as? String) ?? ""
            let vendorName = (node["vendor_name_key"] as? String) ?? ""
            let combinedTitle = "\(name) \(deviceName)".lowercased()

            // Skip top-level Host Thunderbolt bus controller entries (depth == 0)
            let isPeerTDMNode = depth > 0 && (
                combinedTitle.contains("target disk")
                    || (vendorName.localizedCaseInsensitiveContains("apple") && combinedTitle.contains("mac"))
            )

            if isPeerTDMNode {
                // Inspect only this node's own scalar properties (not nested unrelated children)
                var shallowCopy = node
                shallowCopy.removeValue(forKey: "_items")
                if let found = extractUniqueSingleModel(from: String(describing: shallowCopy), excludingModels: excludingModels) {
                    matchedModels.insert(found.model)
                }
            }

            if let children = node["_items"] as? [[String: Any]] {
                for child in children {
                    walk(child, depth: depth + 1)
                }
            }
        }

        for item in root {
            walk(item, depth: 0)
        }

        guard matchedModels.count == 1, let only = matchedModels.first else {
            return nil
        }
        return IntelTDMDetectionResult(
            modelIdentifier: only,
            serialNumber: nil,
            source: "Thunderbolt TDM Bus",
            confidence: .verifiedHardwareBus
        )
    }

    /// Parses `system_profiler SPUSBDataType -xml` output for Apple Target Disk Mode USB nodes (e.g. T2 Macs).
    static func parseUSBTDMHints(
        plistData: Data,
        excludingModels: Set<String> = HostMachineProtection.hostModelExclusionSet()
    ) -> IntelTDMDetectionResult? {
        guard let root = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [[String: Any]] else {
            return nil
        }
        var foundModels: Set<String> = []
        var foundSerials: Set<String> = []

        func walk(_ node: [String: Any]) {
            let name = (node["_name"] as? String) ?? ""
            let manufacturer = (node["manufacturer"] as? String) ?? ""
            let isTargetDiskNode = name.localizedCaseInsensitiveContains("target disk")
                || (manufacturer.localizedCaseInsensitiveContains("apple") && name.localizedCaseInsensitiveContains("mac"))

            if isTargetDiskNode {
                var shallowCopy = node
                shallowCopy.removeValue(forKey: "_items")
                if let found = extractUniqueSingleModel(from: String(describing: shallowCopy), excludingModels: excludingModels) {
                    foundModels.insert(found.model)
                }
                if let sn = node["serial_num"] as? String,
                   sn.count >= 10 && sn.count <= 14,
                   sn.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                   sn.uppercased() != HostMachineProtection.hostSerialNumber.uppercased() {
                    foundSerials.insert(sn.uppercased())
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

        // Parallel-safe: only accept USB TDM model or serial when exactly ONE target exists on the USB bus
        let resolvedModel = foundModels.count == 1 ? foundModels.first : nil
        let resolvedSerial = foundSerials.count == 1 ? foundSerials.first : nil
        if resolvedModel != nil || resolvedSerial != nil {
            return IntelTDMDetectionResult(
                modelIdentifier: resolvedModel,
                serialNumber: resolvedSerial,
                source: resolvedModel != nil ? "USB Target Disk Mode Bus" : nil,
                confidence: resolvedModel != nil ? .verifiedHardwareBus : .none
            )
        }
        return nil
    }
}
