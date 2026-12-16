//
//  ModelCatalogService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation

nonisolated struct ModelCatalogService: Sendable {
    private static let overridesKey = "YesRestoreBackup.ModelOverrides"

    nonisolated func loadCatalog(from bundle: Bundle = .main) -> [IntelMacModel] {
        guard let url = bundle.url(forResource: "intel_models", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(IntelModelCatalogFile.self, from: data) else {
            return []
        }
        return decoded.models
    }

    nonisolated func loadOverrides() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: Self.overridesKey) as? [String: String] ?? [:]
    }

    nonisolated func saveOverrides(_ overrides: [String: String]) {
        UserDefaults.standard.set(overrides, forKey: Self.overridesKey)
    }

    /// Resolves the best matching Intel `.dmg` image for a given Intel Mac model.
    /// Priority:
    /// 1. User custom override
    /// 2. Highest compatible verified x86_64 manifest with `osMajor <= model.latestOSMajor`
    /// 3. Legacy filename hints (supports existing `/Volumes/os/imgs/*.dmg` files)
    /// 4. Case-insensitive OS name match
    nonisolated func resolveBestImage(
        for model: IntelMacModel,
        in images: [OSImageItem],
        overrides: [String: String] = [:]
    ) -> OSImageItem? {
        // 1. Explicit technician override
        if let customName = overrides[model.modelIdentifier],
           !customName.isEmpty,
           let matched = images.first(where: { $0.fileName == customName }) {
            return matched
        }

        // 2. Highest compatible Intel manifest <= latestOSMajor
        let manifestMatches = images
            .filter { item in
                guard let manifest = item.manifest else { return false }
                return manifest.architecture == "x86_64" && manifest.osMajor > 0 && manifest.osMajor <= model.latestOSMajor
            }
            .sorted { lhs, rhs in
                let lMajor = lhs.manifest?.osMajor ?? 0
                let rMajor = rhs.manifest?.osMajor ?? 0
                if lMajor != rMajor { return lMajor > rMajor }
                let lVer = lhs.manifest?.osVersion ?? ""
                let rVer = rhs.manifest?.osVersion ?? ""
                return lVer.compare(rVer, options: .numeric) == .orderedDescending
            }

        if let best = manifestMatches.first {
            return best
        }

        // 3. Legacy filename hints (Intel-verified only)
        for hint in model.legacyImageHints {
            if let match = images.first(where: {
                $0.isIntelVerified && $0.fileName.caseInsensitiveCompare(hint) == .orderedSame
            }) {
                return match
            }
        }

        // 4. Case-insensitive OS name match (normalized across spaces, underscores, and hyphens)
        let compactOS = Self.compactToken(model.latestOSName)
        if !compactOS.isEmpty,
           let match = images.first(where: {
               $0.isIntelVerified && Self.compactToken($0.fileName).contains(compactOS)
           }) {
            return match
        }

        return nil
    }

    private nonisolated static func compactToken(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
    }

    /// Infer OS name and major version from legacy DMG filenames (e.g. Air2015.dmg, Pro2017_13.dmg, Sequoia.dmg).
    /// Matches explicit OS codenames BEFORE numeric version tokens so dates like `2026` never false-match Tahoe (`26`).
    nonisolated static func inferOS(fromFileName fileName: String) -> (name: String, major: Int) {
        let lower = fileName.lowercased()
        let compact = compactToken(fileName)

        // 1. Explicit macOS codenames first
        if lower.contains("tahoe") { return ("Tahoe", 26) }
        if lower.contains("sequoia") { return ("Sequoia", 15) }
        if lower.contains("sonoma") { return ("Sonoma", 14) }
        if lower.contains("ventura") { return ("Ventura", 13) }
        if lower.contains("monterey") { return ("Monterey", 12) }
        if compact.contains("bigsur") { return ("Big Sur", 11) }

        // 2. Legacy model-year filename hints
        if compact.contains("air2020") || compact.contains("pro2018") || compact.contains("pro2019") || compact.contains("pro2020") {
            return ("Sequoia", 15)
        }
        if compact.contains("air2018") || compact.contains("air2019") {
            return ("Sonoma", 14)
        }
        if compact.contains("pro2017") {
            return ("Ventura", 13)
        }
        if compact.contains("air2015") || compact.contains("air2017") || compact.contains("pro2015") || compact.contains("pro2016") {
            return ("Monterey", 12)
        }
        if compact.contains("air2013") || compact.contains("air2014") {
            return ("Big Sur", 11)
        }

        // 3. Bounded numeric major version tokens (explicitly excludes 4-digit years like 2026)
        let numericRegex = #"(?:^|[^0-9])(26|15|14|13|12|11)(?:\.[0-9]+|[^0-9]|$)"#
        if let regex = try? NSRegularExpression(pattern: numericRegex),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let majorRange = Range(match.range(at: 1), in: lower),
           let major = Int(lower[majorRange]) {
            switch major {
            case 26: return ("Tahoe", 26)
            case 15: return ("Sequoia", 15)
            case 14: return ("Sonoma", 14)
            case 13: return ("Ventura", 13)
            case 12: return ("Monterey", 12)
            case 11: return ("Big Sur", 11)
            default: break
            }
        }

        return ("Unknown macOS", 0)
    }
}
