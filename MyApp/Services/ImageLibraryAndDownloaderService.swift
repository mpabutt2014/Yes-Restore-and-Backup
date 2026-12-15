//
//  ImageLibraryAndDownloaderService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import CryptoKit
import Foundation

nonisolated struct ImageLibraryAndDownloaderService: Sendable {

    /// Scans `<drive>/imgs` for `.dmg` files and their `.json` sidecar manifests,
    /// marking images that are not referenced by any Intel model rule.
    nonisolated func scanImages(
        inDrive drivePath: String,
        catalog: [IntelMacModel],
        overrides: [String: String]
    ) async -> [OSImageItem] {
        await Task.detached(priority: .userInitiated) {
            let imgsURL = URL(fileURLWithPath: drivePath).appendingPathComponent("imgs", isDirectory: true)
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: imgsURL,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }

            let dmgURLs = contents.filter { $0.pathExtension.lowercased() == "dmg" }
            let decoder = JSONDecoder()

            var preliminary: [OSImageItem] = []
            for url in dmgURLs {
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let sizeBytes = Int64(values?.fileSize ?? 0)
                let modified = values?.contentModificationDate
                let manifestURL = url.deletingPathExtension().appendingPathExtension("json")
                var manifest: OSImageManifest?
                if let data = try? Data(contentsOf: manifestURL) {
                    manifest = try? decoder.decode(OSImageManifest.self, from: data)
                }

                let inferred = ModelCatalogService.inferOS(fromFileName: url.lastPathComponent)
                preliminary.append(
                    OSImageItem(
                        id: url.path,
                        fileURL: url,
                        fileName: url.lastPathComponent,
                        sizeBytes: sizeBytes,
                        modifiedDate: modified,
                        manifest: manifest,
                        inferredOSName: inferred.name,
                        inferredOSMajor: inferred.major,
                        isUnusedByCatalog: false
                    )
                )
            }

            let modelService = ModelCatalogService()
            var usedFileNames = Set<String>()
            for model in catalog {
                if let matched = modelService.resolveBestImage(for: model, in: preliminary, overrides: overrides) {
                    usedFileNames.insert(matched.fileName)
                }
            }

            return preliminary.map { item in
                OSImageItem(
                    id: item.id,
                    fileURL: item.fileURL,
                    fileName: item.fileName,
                    sizeBytes: item.sizeBytes,
                    modifiedDate: item.modifiedDate,
                    manifest: item.manifest,
                    inferredOSName: item.inferredOSName,
                    inferredOSMajor: item.inferredOSMajor,
                    isUnusedByCatalog: !usedFileNames.contains(item.fileName)
                )
            }
            .sorted { $0.fileName.localizedCaseInsensitiveCompare($1.fileName) == .orderedAscending }
        }.value
    }

    /// Analyzes imaging drive storage: Active DMGs, Unused DMGs, Stale hidden staging files, and Free Space.
    nonisolated func analyzeDriveStorage(
        inDrive drivePath: String,
        images: [OSImageItem]
    ) async -> DriveStorageBreakdown {
        await Task.detached(priority: .utility) {
            Self.analyzeDriveStorageSync(inDrive: drivePath, images: images)
        }.value
    }

    nonisolated static func analyzeDriveStorageSync(
        inDrive drivePath: String,
        images: [OSImageItem]
    ) -> DriveStorageBreakdown {
        let fm = FileManager.default
        let driveURL = URL(fileURLWithPath: drivePath, isDirectory: true)
        guard fm.fileExists(atPath: driveURL.path) else {
            return DriveStorageBreakdown(
                drivePath: drivePath,
                isMounted: false,
                totalBytes: 0,
                availableBytes: 0,
                activeImagesBytes: 0,
                unusedImagesBytes: 0,
                staleStagingBytes: 0,
                staleStagingURLs: []
            )
        }

        let vals = try? driveURL.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        let avail = Int64(vals?.volumeAvailableCapacity ?? 0)
        let total = Int64(vals?.volumeTotalCapacity ?? 0)

        let activeBytes = images.filter { !$0.isUnusedByCatalog }.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let unusedBytes = images.filter { $0.isUnusedByCatalog }.reduce(Int64(0)) { $0 + $1.sizeBytes }

        let stale = findStaleStagingItems(inDrive: drivePath)
        return DriveStorageBreakdown(
            drivePath: drivePath,
            isMounted: true,
            totalBytes: total,
            availableBytes: avail,
            activeImagesBytes: activeBytes,
            unusedImagesBytes: unusedBytes,
            staleStagingBytes: stale.totalBytes,
            staleStagingURLs: stale.urls
        )
    }

    /// Locates leftover hidden staging bundles/DMGs in `<drive>/imgs/` from interrupted runs.
    nonisolated static func findStaleStagingItems(inDrive drivePath: String) -> (urls: [URL], totalBytes: Int64) {
        let fm = FileManager.default
        let imgsURL = URL(fileURLWithPath: drivePath, isDirectory: true).appendingPathComponent("imgs", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: imgsURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: []
        ) else {
            return ([], 0)
        }

        var matched: [URL] = []
        var totalSize: Int64 = 0

        for url in entries {
            let name = url.lastPathComponent
            let isStaleTemp = name.hasPrefix(".yes_stage_")
                || name.hasPrefix(".yes_installer_stage_")
                || (name.hasPrefix(".") && name.contains("_recompress_") && name.hasSuffix(".dmg"))
            guard isStaleTemp else { continue }
            matched.append(url)
            totalSize += directoryOrFileSize(at: url)
        }
        return (matched, totalSize)
    }

    private nonisolated static func directoryOrFileSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if vals?.isDirectory != true {
            return Int64(vals?.fileSize ?? 0)
        }
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else {
            return 0
        }
        var sum: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let fVals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               fVals.isRegularFile == true {
                sum += Int64(fVals.fileSize ?? 0)
            }
        }
        return sum
    }

    /// Removes leftover staging files in `<drive>/imgs/` and returns how many items & bytes were reclaimed.
    nonisolated func cleanStaleStagingFiles(inDrive drivePath: String) async throws -> (removedCount: Int, reclaimedBytes: Int64) {
        try await Task.detached(priority: .userInitiated) {
            let stale = Self.findStaleStagingItems(inDrive: drivePath)
            let fm = FileManager.default
            var removed = 0
            for url in stale.urls {
                if fm.fileExists(atPath: url.path) {
                    try fm.removeItem(at: url)
                    removed += 1
                }
            }
            return (removed, stale.totalBytes)
        }.value
    }

    /// Permanently deletes a `.dmg` image and its optional sidecar `.json` manifest.
    nonisolated func deleteImage(_ image: OSImageItem) async throws {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if fm.fileExists(atPath: image.fileURL.path) {
                try fm.removeItem(at: image.fileURL)
            }
            let manifestURL = image.fileURL.deletingPathExtension().appendingPathExtension("json")
            if fm.fileExists(atPath: manifestURL.path) {
                try? fm.removeItem(at: manifestURL)
            }
        }.value
    }

    /// Renames a `.dmg` image (and matching `.json` sidecar manifest if present).
    nonisolated func renameImage(_ image: OSImageItem, to newName: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let cleaned = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                throw NSError(domain: "YesRestoreBackup", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "New image name cannot be empty."
                ])
            }
            let finalFileName = cleaned.lowercased().hasSuffix(".dmg") ? cleaned : "\(cleaned).dmg"
            let destURL = image.fileURL.deletingLastPathComponent().appendingPathComponent(finalFileName)
            guard !fm.fileExists(atPath: destURL.path) else {
                throw NSError(domain: "YesRestoreBackup", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "An image named '\(finalFileName)' already exists."
                ])
            }

            try fm.moveItem(at: image.fileURL, to: destURL)
            let oldManifest = image.fileURL.deletingPathExtension().appendingPathExtension("json")
            if fm.fileExists(atPath: oldManifest.path) {
                let newManifest = destURL.deletingPathExtension().appendingPathExtension("json")
                try? fm.moveItem(at: oldManifest, to: newManifest)
            }
            return destURL
        }.value
    }

    /// Streams SHA-256 verification using Apple's native CryptoKit (4 MB buffer, zero memory spikes).
    nonisolated func computeSHA256(
        for fileURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        try await Task.detached(priority: .utility) {
            let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            let totalBytes = (attributes[.size] as? NSNumber)?.int64Value ?? 1
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }

            var hasher = SHA256()
            var processed: Int64 = 0
            let chunkSize = 4 * 1024 * 1024

            while true {
                try Task.checkCancellation()
                let data = try handle.read(upToCount: chunkSize) ?? Data()
                if data.isEmpty { break }
                hasher.update(data: data)
                processed += Int64(data.count)
                onProgress(min(Double(processed) / Double(max(totalBytes, 1)), 1.0))
            }

            let digest = hasher.finalize()
            return digest.map { String(format: "%02x", $0) }.joined()
        }.value
    }

    /// Copies a dropped/selected `.dmg` (and optional `.json` manifest) into `<drive>/imgs/`.
    nonisolated func importDMG(from sourceURL: URL, intoDrive drivePath: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let imgsURL = URL(fileURLWithPath: drivePath).appendingPathComponent("imgs", isDirectory: true)
            try FileManager.default.createDirectory(at: imgsURL, withIntermediateDirectories: true)
            let destURL = imgsURL.appendingPathComponent(sourceURL.lastPathComponent)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destURL)

            let srcManifest = sourceURL.deletingPathExtension().appendingPathExtension("json")
            if FileManager.default.fileExists(atPath: srcManifest.path) {
                let dstManifest = destURL.deletingPathExtension().appendingPathExtension("json")
                try? FileManager.default.removeItem(at: dstManifest)
                try? FileManager.default.copyItem(at: srcManifest, to: dstManifest)
            }
            return destURL
        }.value
    }

    // MARK: - Native Official Apple macOS Full Installer Discovery (Zero External Tools)

    nonisolated func fetchOfficialAppleInstallers() async -> [OfficialInstallerItem] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let localApps = Self.findLocalInstallerApps()

                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/softwareupdate")
                process.arguments = ["--list-full-installers"]
                process.standardInput = FileHandle.nullDevice
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe

                var outputText = ""
                do {
                    try process.run()
                    try? pipe.fileHandleForWriting.close()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    try? pipe.fileHandleForReading.close()
                    process.waitUntilExit()
                    outputText = String(data: data, encoding: .utf8) ?? ""
                } catch {
                    outputText = ""
                }

                let parsed = Self.parseSoftwareUpdateFullInstallers(output: outputText, localApps: localApps)
                if !parsed.isEmpty {
                    continuation.resume(returning: parsed)
                    return
                }

                let fallback = localApps.map { (name, path) in
                    let inferred = ModelCatalogService.inferOS(fromFileName: name)
                    return OfficialInstallerItem(
                        id: "local-\(name)",
                        title: name,
                        version: "\(inferred.major).0",
                        build: "Local",
                        sizeBytes: 0,
                        osName: inferred.name,
                        osMajor: inferred.major,
                        isInstalledLocally: true,
                        localAppPath: path
                    )
                }
                continuation.resume(returning: fallback)
            }
        }
    }

    /// Parses output from `softwareupdate --list-full-installers` (exposed for unit tests).
    nonisolated static func parseSoftwareUpdateFullInstallers(
        output: String,
        localApps: [(name: String, path: String)] = []
    ) -> [OfficialInstallerItem] {
        var items: [OfficialInstallerItem] = []

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.contains("Title:") && line.contains("Version:") else { continue }

            let title = extractField("Title:", from: line) ?? "macOS"
            let version = extractField("Version:", from: line) ?? "0.0"
            let build = extractField("Build:", from: line) ?? "Unknown"
            let sizeStr = extractField("Size:", from: line) ?? "0"
            let sizeDigits = sizeStr.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            let sizeKB = Int64(sizeDigits) ?? 0
            let sizeBytes = sizeKB * 1024

            let inferred = ModelCatalogService.inferOS(fromFileName: "\(title) \(version)")
            let majorFromVer = Int(version.split(separator: ".").first ?? "") ?? inferred.major

            let matchedLocal = localApps.first { app in
                app.name.localizedCaseInsensitiveContains(inferred.name)
            }

            items.append(
                OfficialInstallerItem(
                    id: "\(version)-\(build)",
                    title: title,
                    version: version,
                    build: build,
                    sizeBytes: sizeBytes,
                    osName: inferred.name,
                    osMajor: majorFromVer,
                    isInstalledLocally: matchedLocal != nil,
                    localAppPath: matchedLocal?.path
                )
            )
        }

        var seen = Set<String>()
        return items
            .filter { seen.insert($0.id).inserted }
            .sorted { lhs, rhs in
                if lhs.osMajor != rhs.osMajor { return lhs.osMajor > rhs.osMajor }
                return lhs.version.compare(rhs.version, options: .numeric) == .orderedDescending
            }
    }

    private nonisolated static func extractField(_ key: String, from line: String) -> String? {
        guard let keyRange = line.range(of: key) else { return nil }
        let remainder = line[keyRange.upperBound...]
        let value = remainder.split(separator: ",", maxSplits: 1).first ?? remainder
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func findLocalInstallerApps() -> [(name: String, path: String)] {
        let appsURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: appsURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return entries
            .filter { $0.lastPathComponent.hasPrefix("Install macOS") && $0.pathExtension == "app" }
            .map { (name: $0.deletingPathExtension().lastPathComponent, path: $0.path) }
            .sorted { $0.name < $1.name }
    }
}
