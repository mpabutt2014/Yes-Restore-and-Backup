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
                return (lhs.manifest?.osVersion ?? "") > (rhs.manifest?.osVersion ?? "")
            }

        if let best = manifestMatches.first {
            return best
        }

        // 3. Legacy filename hints
        for hint in model.legacyImageHints {
            if let match = images.first(where: { $0.fileName.caseInsensitiveCompare(hint) == .orderedSame }) {
                return match
            }
        }

        // 4. Case-insensitive OS name match
        let compactOS = model.latestOSName.replacingOccurrences(of: " ", with: "").lowercased()
        if let match = images.first(where: {
            $0.isIntelVerified && $0.fileName.lowercased().contains(compactOS)
        }) {
            return match
        }

        return nil
    }

    /// Infer OS name and major version from legacy DMG filenames (e.g. Air2015.dmg, Pro2017_13.dmg, Sequoia.dmg)
    nonisolated static func inferOS(fromFileName fileName: String) -> (name: String, major: Int) {
        let lower = fileName.lowercased()
        if lower.contains("tahoe") || lower.contains("26") { return ("Tahoe", 26) }
        if lower.contains("sequoia") || lower.contains("air2020") || lower.contains("pro2018") || lower.contains("pro2019") || lower.contains("pro2020") {
            return ("Sequoia", 15)
        }
        if lower.contains("sonoma") || lower.contains("air2018") || lower.contains("air2019") {
            return ("Sonoma", 14)
        }
        if lower.contains("ventura") || lower.contains("pro2017") {
            return ("Ventura", 13)
        }
        if lower.contains("monterey") || lower.contains("air2015") || lower.contains("air2017") || lower.contains("pro2015") || lower.contains("pro2016") {
            return ("Monterey", 12)
        }
        if lower.contains("bigsur") || lower.contains("big_sur") {
            return ("Big Sur", 11)
        }
        return ("Unknown macOS", 0)
    }
}
