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
    /// Always selects the **latest available compatible macOS image** (`effectiveOSMajor <= model.latestOSMajor`)
    /// across both manifest-backed and legacy Intel-verified `.dmg` files on the active drive.
    nonisolated func resolveBestImage(
        for model: IntelMacModel,
        in images: [OSImageItem],
        overrides: [String: String] = [:]
    ) -> OSImageItem? {
        resolveBestImageMatch(for: model, in: images, overrides: overrides)?.image
    }

    /// Resolves the best matching Intel `.dmg` image along with rich match quality metadata
    /// so the UI can clearly distinguish an exact latest-OS ceiling match from a highest-available
    /// compatible fallback image on the drive.
    ///
    /// Priority:
    /// 1. Explicit technician custom override
    /// 2. Highest compatible Intel-verified image (`effectiveOSMajor > 0 && effectiveOSMajor <= model.latestOSMajor`),
    ///    preferring highest OS major, then verified manifest over unmanifested legacy DMG, then highest numeric OS version
    /// 3. Legacy filename hints (exact match for Intel-verified DMG without parsed OS major)
    /// 4. Case-insensitive OS name match
    nonisolated func resolveBestImageMatch(
        for model: IntelMacModel,
        in images: [OSImageItem],
        overrides: [String: String] = [:]
    ) -> ResolvedImageMatch? {
        // 1. Explicit technician override (must also satisfy Zero-⊘ OS ceiling & floor checks)
        if let customName = overrides[model.modelIdentifier],
           !customName.isEmpty,
           let matched = images.first(where: { $0.fileName == customName }),
           matched.isIntelVerified,
           !ModelImageCompatibilityStatus.evaluate(image: matched, model: model).isIncompatible {
            return ResolvedImageMatch(image: matched, quality: .customOverride)
        }

        // 2. Highest available compatible Intel-verified image (enforcing both OS ceiling AND minimum hardware floor)
        let compatible = images
            .filter { item in
                item.isIntelVerified
                    && item.effectiveOSMajor > 0
                    && !ModelImageCompatibilityStatus.evaluate(image: item, model: model).isIncompatible
            }
            .sorted { lhs, rhs in
                if lhs.effectiveOSMajor != rhs.effectiveOSMajor {
                    return lhs.effectiveOSMajor > rhs.effectiveOSMajor
                }
                let lhsHasManifest = lhs.manifest != nil
                let rhsHasManifest = rhs.manifest != nil
                if lhsHasManifest != rhsHasManifest {
                    return lhsHasManifest && !rhsHasManifest
                }
                let lVer = Self.comparableVersionString(for: lhs)
                let rVer = Self.comparableVersionString(for: rhs)
                if lVer != rVer {
                    return lVer.compare(rVer, options: .numeric) == .orderedDescending
                }
                let lDate = lhs.modifiedDate ?? .distantPast
                let rDate = rhs.modifiedDate ?? .distantPast
                if lDate != rDate {
                    return lDate > rDate
                }
                return lhs.fileName.localizedCaseInsensitiveCompare(rhs.fileName) == .orderedAscending
            }

        if let best = compatible.first {
            let quality: ImageMatchQuality = (best.effectiveOSMajor == model.latestOSMajor)
                ? .exactCeiling
                : .latestAvailableFallback
            return ResolvedImageMatch(image: best, quality: quality)
        }

        // 3. Legacy filename hints (Intel-verified + Zero-⊘ compatible)
        for hint in model.legacyImageHints {
            if let match = images.first(where: {
                $0.isIntelVerified
                    && $0.fileName.caseInsensitiveCompare(hint) == .orderedSame
                    && !ModelImageCompatibilityStatus.evaluate(image: $0, model: model).isIncompatible
            }) {
                return ResolvedImageMatch(image: match, quality: .legacyHint)
            }
        }

        // 4. Case-insensitive OS name match (normalized across spaces, underscores, and hyphens + Zero-⊘ compatible)
        let compactOS = Self.compactToken(model.latestOSName)
        if !compactOS.isEmpty,
           let match = images.first(where: {
               $0.isIntelVerified
                   && Self.compactToken($0.fileName).contains(compactOS)
                   && !ModelImageCompatibilityStatus.evaluate(image: $0, model: model).isIncompatible
           }) {
            return ResolvedImageMatch(image: match, quality: .osNameMatch)
        }

        return nil
    }

    private nonisolated static func comparableVersionString(for item: OSImageItem) -> String {
        if let ver = item.manifest?.osVersion, !ver.isEmpty {
            return ver
        }
        // Extract dotted version from filename if present (e.g., Ventura_13.7.8.dmg or Intel_macOS_15_15.4.1.dmg)
        if let regex = try? NSRegularExpression(pattern: #"(?:^|[^0-9])((?:2[6-9]|15|14|13|12|11|10)\.[0-9]+(?:\.[0-9]+)?)(?:[^0-9]|$)"#),
           let match = regex.firstMatch(in: item.fileName, range: NSRange(item.fileName.startIndex..., in: item.fileName)),
           match.numberOfRanges > 1,
           let range = Range(match.range(at: 1), in: item.fileName) {
            return String(item.fileName[range])
        }
        return "\(item.effectiveOSMajor).0"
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
        if lower.contains("catalina") || lower.contains("10.15") { return ("Catalina", 10) }
        if lower.contains("mojave") || lower.contains("10.14") { return ("Mojave", 10) }
        if compact.contains("highsierra") || lower.contains("10.13") { return ("High Sierra", 10) }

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
        let numericRegex = #"(?:^|[^0-9])(2[6-9]|15|14|13|12|11)(?:\.[0-9]+|[^0-9]|$)"#
        if let regex = try? NSRegularExpression(pattern: numericRegex),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let majorRange = Range(match.range(at: 1), in: lower),
           let major = Int(lower[majorRange]) {
            switch major {
            case 27...29: return ("macOS \(major)", major)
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
