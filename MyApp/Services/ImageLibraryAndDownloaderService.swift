//
//  ImageLibraryAndDownloaderService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import CryptoKit
import Foundation
import os

nonisolated struct ImageLibraryAndDownloaderService: Sendable {

    private static let masterFeedURLDefaultsKey = "YesRestoreBackup.MasterImageFeedURL"
    private static let savedLocalInstallersDefaultsKey = "YesRestoreBackup.SavedLocalInstallerPaths"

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

    /// Checks if a staging filename embeds an active process ID (`_<pid>` or `.yes_sync_part.<pid>`) that is still running.
    private nonisolated static func stagingItemHasLiveOwnerProcess(_ fileName: String) -> Bool {
        // Check `.yes_sync_part.<pid>` suffix first
        if let range = fileName.range(of: ".yes_sync_part.") {
            let pidStr = String(fileName[range.upperBound...])
            if let pid = Int32(pidStr), pid > 1 {
                return kill(pid, 0) == 0 || errno == EPERM
            }
        }
        let base = (fileName as NSString).deletingPathExtension
        guard let lastUnderscore = base.lastIndex(of: "_") else { return false }
        let pidStr = String(base[base.index(after: lastUnderscore)...])
        guard let pid = Int32(pidStr), pid > 1 else { return false }
        if kill(pid, 0) == 0 {
            return true
        }
        return errno == EPERM
    }

    /// Locates leftover hidden staging bundles/DMGs/partial downloads in `<drive>/imgs/` from interrupted runs,
    /// skipping any staging file whose owning process PID is still alive OR that was modified recently (<10m).
    nonisolated static func findStaleStagingItems(inDrive drivePath: String) -> (urls: [URL], totalBytes: Int64) {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: drivePath, isDirectory: true)
        let subDirs = ["imgs", "ipsw", "ipsw/intel-t2", "installers"].map { rootURL.appendingPathComponent($0, isDirectory: true) }

        var matched: [URL] = []
        var totalSize: Int64 = 0

        for dirURL in subDirs {
            guard let entries = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: []
            ) else { continue }

            for url in entries {
                let name = url.lastPathComponent
                let isSyncPart = name.hasSuffix(".yes_sync_part") || name.contains(".yes_sync_part.")
                let isStaleTemp = name.hasPrefix(".yes_stage_")
                    || name.hasPrefix(".yes_installer_stage_")
                    || name.hasPrefix(".yes_pkg_stage_")
                    || name.hasPrefix(".yes_master_dl_")
                    || isSyncPart
                    || (name.hasPrefix(".") && name.contains("_recompress_") && name.hasSuffix(".dmg"))
                guard isStaleTemp else { continue }
                if stagingItemHasLiveOwnerProcess(name) { continue }
                // Never delete an un-PID-tagged `.yes_sync_part` that was actively written in the last 10 minutes
                if isSyncPart,
                   let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                   let mtime = vals.contentModificationDate,
                   Date().timeIntervalSince(mtime) < 600 {
                    continue
                }
                matched.append(url)
                totalSize += directoryOrFileSize(at: url)
            }
        }
        return (matched, totalSize)
    }

    nonisolated static func directoryOrFileSize(at url: URL) -> Int64 {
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
            var reclaimed: Int64 = 0
            for url in stale.urls {
                if fm.fileExists(atPath: url.path) {
                    let itemSize = Self.directoryOrFileSize(at: url)
                    try fm.removeItem(at: url)
                    removed += 1
                    reclaimed += itemSize
                }
            }
            return (removed, reclaimed)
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

    /// Renames a `.dmg` image (and updates `imageName` inside matching `.json` sidecar manifest if present).
    nonisolated func renameImage(_ image: OSImageItem, to newName: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let cleaned = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                throw NSError(domain: "YesRestoreBackup", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "New image name cannot be empty."
                ])
            }
            guard !cleaned.contains("/"),
                  !cleaned.contains(":"),
                  !cleaned.contains(".."),
                  !cleaned.hasPrefix(".") else {
                throw NSError(domain: "YesRestoreBackup", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "Image name cannot contain '/', ':', '..', or start with a dot."
                ])
            }
            let finalFileName = cleaned.lowercased().hasSuffix(".dmg") ? cleaned : "\(cleaned).dmg"
            let destURL = image.fileURL.deletingLastPathComponent().appendingPathComponent(finalFileName)
            guard destURL.standardizedFileURL != image.fileURL.standardizedFileURL else {
                return image.fileURL
            }
            let isCaseOnlyRename = destURL.standardizedFileURL.path.caseInsensitiveCompare(
                image.fileURL.standardizedFileURL.path
            ) == .orderedSame
            if !isCaseOnlyRename {
                guard !fm.fileExists(atPath: destURL.path) else {
                    throw NSError(domain: "YesRestoreBackup", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: "An image named '\(finalFileName)' already exists."
                    ])
                }
            }

            func moveHandlingCaseOnlyRename(from src: URL, to dst: URL) throws {
                if dst.standardizedFileURL.path.caseInsensitiveCompare(src.standardizedFileURL.path) == .orderedSame {
                    let tempSibling = src.deletingLastPathComponent()
                        .appendingPathComponent(".yes_rename_\(UUID().uuidString)_\(dst.lastPathComponent)")
                    try fm.moveItem(at: src, to: tempSibling)
                    do {
                        try fm.moveItem(at: tempSibling, to: dst)
                    } catch {
                        try? fm.moveItem(at: tempSibling, to: src)
                        throw error
                    }
                } else {
                    try fm.moveItem(at: src, to: dst)
                }
            }

            try moveHandlingCaseOnlyRename(from: image.fileURL, to: destURL)

            let oldManifest = image.fileURL.deletingPathExtension().appendingPathExtension("json")
            if fm.fileExists(atPath: oldManifest.path) {
                let newManifest = destURL.deletingPathExtension().appendingPathExtension("json")
                try? moveHandlingCaseOnlyRename(from: oldManifest, to: newManifest)
                if let rawData = try? Data(contentsOf: newManifest),
                   var jsonObj = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any] {
                    jsonObj["imageName"] = finalFileName
                    if let updatedData = try? JSONSerialization.data(withJSONObject: jsonObj, options: [.prettyPrinted, .sortedKeys]) {
                        try? updatedData.write(to: newManifest, options: .atomic)
                    }
                }
            }

            let oldStemSHA = image.fileURL.deletingPathExtension().appendingPathExtension("sha256")
            if fm.fileExists(atPath: oldStemSHA.path) {
                let newStemSHA = destURL.deletingPathExtension().appendingPathExtension("sha256")
                try? moveHandlingCaseOnlyRename(from: oldStemSHA, to: newStemSHA)
            }
            let oldFullSHA = URL(fileURLWithPath: image.fileURL.path + ".sha256")
            if fm.fileExists(atPath: oldFullSHA.path) {
                let newFullSHA = URL(fileURLWithPath: destURL.path + ".sha256")
                try? moveHandlingCaseOnlyRename(from: oldFullSHA, to: newFullSHA)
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

    /// Copies a dropped/selected `.dmg` (and optional `.json` manifest) into `<drive>/imgs/` atomically.
    /// Safely no-ops if the source is already inside `<drive>/imgs/` at the exact destination path.
    nonisolated func importDMG(from sourceURL: URL, intoDrive drivePath: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let imgsURL = URL(fileURLWithPath: drivePath).appendingPathComponent("imgs", isDirectory: true)
            try fm.createDirectory(at: imgsURL, withIntermediateDirectories: true)
            let destURL = imgsURL.appendingPathComponent(sourceURL.lastPathComponent)

            if sourceURL.standardizedFileURL == destURL.standardizedFileURL {
                return destURL
            }

            let tempDest = imgsURL.appendingPathComponent(".yes_import_\(UUID().uuidString).dmg")
            defer {
                if fm.fileExists(atPath: tempDest.path) {
                    try? fm.removeItem(at: tempDest)
                }
            }
            try fm.copyItem(at: sourceURL, to: tempDest)
            try AuditAndSyncService.replaceOrMoveItem(at: destURL, with: tempDest, using: fm)

            let srcManifest = sourceURL.deletingPathExtension().appendingPathExtension("json")
            let dstManifest = destURL.deletingPathExtension().appendingPathExtension("json")
            if fm.fileExists(atPath: srcManifest.path),
               srcManifest.standardizedFileURL != dstManifest.standardizedFileURL {
                let tempManifest = imgsURL.appendingPathComponent(".yes_import_\(UUID().uuidString).json")
                defer {
                    if fm.fileExists(atPath: tempManifest.path) {
                        try? fm.removeItem(at: tempManifest)
                    }
                }
                if (try? fm.copyItem(at: srcManifest, to: tempManifest)) != nil {
                    try? AuditAndSyncService.replaceOrMoveItem(at: dstManifest, with: tempManifest, using: fm)
                }
            }
            return destURL
        }.value
    }

    // MARK: - Master Image Catalog Feed ("Hello"-Screen Restore DMGs)

    nonisolated func loadMasterFeedURL() -> String {
        UserDefaults.standard.string(forKey: Self.masterFeedURLDefaultsKey) ?? ""
    }

    nonisolated func saveMasterFeedURL(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmed, forKey: Self.masterFeedURLDefaultsKey)
    }

    /// Loads a Master Image Catalog (`images.json`) from an `https://`, `http://`, `file://`, or local filesystem path.
    nonisolated func fetchMasterImageFeed(from rawLocation: String) async throws -> [MasterImageFeedItem] {
        let trimmed = rawLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "YesRestoreBackup", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "Enter a Master Image Catalog URL (https://...) or local images.json path."
            ])
        }

        let data: Data
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            let fileURL = URL(fileURLWithPath: expanded)
            data = try Data(contentsOf: fileURL)
        } else if let url = URL(string: trimmed) {
            if url.isFileURL {
                data = try Data(contentsOf: url)
            } else if url.scheme == "http" || url.scheme == "https" {
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                request.setValue("Yes-Restore-and-Backup/\(AppMetadata.version)", forHTTPHeaderField: "User-Agent")
                let (fetched, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw NSError(domain: "YesRestoreBackup", code: http.statusCode, userInfo: [
                        NSLocalizedDescriptionKey: "Feed server returned HTTP \(http.statusCode)."
                    ])
                }
                data = fetched
            } else {
                throw NSError(domain: "YesRestoreBackup", code: 11, userInfo: [
                    NSLocalizedDescriptionKey: "Unsupported URL scheme '\(url.scheme ?? "")'. Use https://, http://, file://, or a local path."
                ])
            }
        } else {
            throw NSError(domain: "YesRestoreBackup", code: 12, userInfo: [
                NSLocalizedDescriptionKey: "Invalid catalog URL or file path."
            ])
        }

        return try Self.parseMasterImageFeedData(data)
    }

    /// Parses either `{ "name": ..., "images": [...] }` or a raw `[MasterImageFeedItem]` array.
    nonisolated static func parseMasterImageFeedData(_ data: Data) throws -> [MasterImageFeedItem] {
        let decoder = JSONDecoder()
        let items: [MasterImageFeedItem]
        if let catalog = try? decoder.decode(MasterImageFeedCatalog.self, from: data) {
            items = catalog.images
        } else {
            items = try decoder.decode([MasterImageFeedItem].self, from: data)
        }

        return items.sorted { lhs, rhs in
            if lhs.osMajor != rhs.osMajor { return lhs.osMajor > rhs.osMajor }
            return lhs.osVersion.compare(rhs.osVersion, options: .numeric) == .orderedDescending
        }
    }

    /// Generates a ready-to-host `images.json` catalog from existing drive `.dmg` files (or a sample template if empty).
    nonisolated static func generateMasterFeedJSON(from images: [OSImageItem], baseURL: String) -> String {
        let cleanedBase = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let effectiveBase = cleanedBase.isEmpty ? "https://your-nas-or-bucket.example.com/mac-masters" : cleanedBase

        let feedItems: [MasterImageFeedItem]
        if images.isEmpty {
            feedItems = [
                MasterImageFeedItem(
                    id: "tahoe-26-intel",
                    osName: "Tahoe",
                    osVersion: "26.0",
                    osMajor: 26,
                    osBuild: "25A354",
                    fileName: "Tahoe_26_Intel_Hello.dmg",
                    downloadURL: "\(effectiveBase)/Tahoe_26_Intel_Hello.dmg",
                    sizeBytes: 15_500_000_000,
                    sha256: nil,
                    notes: "Clean OOBE 'Hello'-screen Golden Master for 2019–2020 Intel Macs",
                    cleanOOBE: true
                ),
                MasterImageFeedItem(
                    id: "sequoia-15-intel",
                    osName: "Sequoia",
                    osVersion: "15.4",
                    osMajor: 15,
                    osBuild: "24E248",
                    fileName: "Sequoia_15_Intel_Hello.dmg",
                    downloadURL: "\(effectiveBase)/Sequoia_15_Intel_Hello.dmg",
                    sizeBytes: 14_800_000_000,
                    sha256: nil,
                    notes: "Clean OOBE 'Hello'-screen Golden Master for 2018–2020 Intel Macs",
                    cleanOOBE: true
                ),
                MasterImageFeedItem(
                    id: "monterey-12-intel",
                    osName: "Monterey",
                    osVersion: "12.7.6",
                    osMajor: 12,
                    osBuild: "21H1320",
                    fileName: "Monterey_12_Intel_Hello.dmg",
                    downloadURL: "\(effectiveBase)/Monterey_12_Intel_Hello.dmg",
                    sizeBytes: 12_600_000_000,
                    sha256: nil,
                    notes: "Clean OOBE 'Hello'-screen Golden Master for 2015–2017 Intel Macs",
                    cleanOOBE: true
                )
            ]
        } else {
            feedItems = images.map { img in
                let osName = img.manifest?.osName ?? img.inferredOSName
                let osMajor = img.effectiveOSMajor
                let osVersion = img.manifest?.osVersion ?? (osMajor > 0 ? "\(osMajor).0" : "Unknown")
                let encodedFile = img.fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? img.fileName
                let sha = (img.manifest?.sha256.isEmpty == false && img.manifest?.sha256 != "not-computed")
                    ? img.manifest?.sha256
                    : nil
                return MasterImageFeedItem(
                    id: img.fileName.lowercased().replacingOccurrences(of: " ", with: "-"),
                    osName: osName,
                    osVersion: osVersion,
                    osMajor: osMajor,
                    osBuild: img.manifest?.osBuild,
                    fileName: img.fileName,
                    downloadURL: "\(effectiveBase)/\(encodedFile)",
                    sizeBytes: img.sizeBytes,
                    sha256: sha,
                    notes: "Golden Master APFS SSV Restore DMG (\(img.manifest?.compressionFormat ?? "ULFO"))",
                    cleanOOBE: true
                )
            }
        }

        let catalog = MasterImageFeedCatalog(
            name: "Yes Restore & Backup — Intel Master Images",
            updatedAt: ISO8601DateFormatter().string(from: Date()),
            images: feedItems
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(catalog), let json = String(data: data, encoding: .utf8) {
            return json
        }
        return "{\n  \"images\": []\n}\n"
    }

    // MARK: - Local Installer Discovery (.app, .pkg, .dmg)

    nonisolated func loadSavedLocalInstallerPaths() -> [String] {
        UserDefaults.standard.stringArray(forKey: Self.savedLocalInstallersDefaultsKey) ?? []
    }

    nonisolated func saveLocalInstallerPaths(_ paths: [String]) {
        var unique: [String] = []
        var seen = Set<String>()
        for path in paths {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            if seen.insert(std).inserted {
                unique.append(std)
            }
        }
        UserDefaults.standard.set(unique, forKey: Self.savedLocalInstallersDefaultsKey)
    }

    /// Validates and extracts metadata from a user-selected or discovered local macOS installer (`.app`, `.pkg`, or `.dmg`).
    nonisolated static func inspectLocalInstaller(at rawURL: URL, isUserAdded: Bool = false) -> OfficialInstallerItem? {
        let url = rawURL.standardizedFileURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }

        let ext = url.pathExtension.lowercased()
        let baseName = url.deletingPathExtension().lastPathComponent

        switch ext {
        case "app":
            guard isDir.boolValue else { return nil }
            let createMedia = url.appendingPathComponent("Contents/Resources/createinstallmedia")
            let startOS = url.appendingPathComponent("Contents/Resources/startosinstall")
            guard fm.fileExists(atPath: createMedia.path) || fm.fileExists(atPath: startOS.path) else {
                return nil
            }

            let installInfoURL = url.appendingPathComponent("Contents/SharedSupport/InstallInfo.plist")
            let infoPlistURL = url.appendingPathComponent("Contents/Info.plist")
            var version = ""
            var build = "Local .app"

            // Prefer real macOS OS version from InstallInfo.plist over the Installer app's internal CFBundleShortVersionString (e.g. 20.4.00)
            if let installDict = NSDictionary(contentsOf: installInfoURL) as? [String: Any],
               let sysInfo = installDict["System Image Info"] as? [String: Any] {
                if let sysVer = sysInfo["version"] as? String, !sysVer.isEmpty {
                    version = sysVer
                }
                if let sysBuild = sysInfo["build"] as? String, !sysBuild.isEmpty {
                    build = sysBuild
                }
            }

            if let dict = NSDictionary(contentsOf: infoPlistURL) as? [String: Any] {
                if version.isEmpty,
                   let shortVer = dict["CFBundleShortVersionString"] as? String,
                   !shortVer.isEmpty {
                    version = shortVer
                }
                if build == "Local .app" {
                    if let sdkBuild = dict["DTSDKBuild"] as? String, !sdkBuild.isEmpty {
                        build = sdkBuild
                    } else if let bundleVer = dict["CFBundleVersion"] as? String, !bundleVer.isEmpty {
                        build = bundleVer
                    }
                }
            }

            let inferred = ModelCatalogService.inferOS(fromFileName: "\(baseName) \(version)")
            let verMajor = Int(version.split(separator: ".").first ?? "") ?? 0
            let major = inferred.major > 0 ? inferred.major : verMajor
            // If CFBundleShortVersionString came from Apple's installer framework (e.g. 20.4.00 for Sequoia 15), display real OS major
            let versionMatchesOS = (major == 0 || verMajor == major)
            let displayVersion = (!version.isEmpty && versionMatchesOS) ? version : (major > 0 ? "\(major).0" : "Local")
            let size = directoryOrFileSize(at: url)
            let kind: InstallerSourceKind = url.path.hasPrefix("/Applications/") ? .applicationsFolder : .localApp

            return OfficialInstallerItem(
                id: "local-app-\(url.path)",
                title: baseName,
                version: displayVersion,
                build: build,
                sizeBytes: size,
                osName: inferred.name,
                osMajor: major,
                isInstalledLocally: true,
                localAppPath: url.path,
                sourceKind: kind,
                isUserAddedLocal: isUserAdded
            )

        case "pkg":
            guard !isDir.boolValue else { return nil }
            let inferred = ModelCatalogService.inferOS(fromFileName: baseName)
            let size = directoryOrFileSize(at: url)
            let version = Self.extractVersionHint(from: baseName) ?? (inferred.major > 0 ? "\(inferred.major).0" : "PKG")
            return OfficialInstallerItem(
                id: "local-pkg-\(url.path)",
                title: url.lastPathComponent,
                version: version,
                build: "InstallAssistant.pkg",
                sizeBytes: size,
                osName: inferred.name,
                osMajor: inferred.major,
                isInstalledLocally: true,
                localAppPath: url.path,
                sourceKind: .localPkg,
                isUserAddedLocal: isUserAdded
            )

        case "dmg":
            guard !isDir.boolValue else { return nil }
            let inferred = ModelCatalogService.inferOS(fromFileName: baseName)
            let size = directoryOrFileSize(at: url)
            let version = Self.extractVersionHint(from: baseName) ?? (inferred.major > 0 ? "\(inferred.major).0" : "DMG")
            return OfficialInstallerItem(
                id: "local-dmg-\(url.path)",
                title: url.lastPathComponent,
                version: version,
                build: "Local DMG Installer",
                sizeBytes: size,
                osName: inferred.name,
                osMajor: inferred.major,
                isInstalledLocally: true,
                localAppPath: url.path,
                sourceKind: .localDMG,
                isUserAddedLocal: isUserAdded
            )

        default:
            return nil
        }
    }

    private nonisolated static func extractVersionHint(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:^|[^0-9])((?:1[0-5]|2[6-9])\.\d+(?:\.\d+)?)(?:[^0-9]|$)"#) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let swiftRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    /// Scans `/Applications`, `<drive>/installers/`, and all user-added local installer paths.
    nonisolated func scanLocalInstallers(
        inDrive drivePath: String,
        savedPaths: [String]
    ) async -> [OfficialInstallerItem] {
        await Task.detached(priority: .userInitiated) {
            var results: [OfficialInstallerItem] = []
            var seenPaths = Set<String>()

            // 1. User-selected local installers (persisted in UserDefaults)
            for path in savedPaths {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                if let item = Self.inspectLocalInstaller(at: url, isUserAdded: true),
                   seenPaths.insert(url.path).inserted {
                    results.append(item)
                }
            }

            // 2. Auto-scan `/Applications/Install macOS*.app`
            let appsURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            if let appEntries = try? FileManager.default.contentsOfDirectory(
                at: appsURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                for entry in appEntries where entry.pathExtension.lowercased() == "app" && entry.lastPathComponent.hasPrefix("Install macOS") {
                    let std = entry.standardizedFileURL
                    if seenPaths.contains(std.path) { continue }
                    if let item = Self.inspectLocalInstaller(at: std, isUserAdded: false) {
                        seenPaths.insert(std.path)
                        results.append(item)
                    }
                }
            }

            // 3. Auto-scan `<drive>/installers/` for `.app`, `.pkg`, and `.dmg`
            let driveInstallersURL = URL(fileURLWithPath: drivePath, isDirectory: true)
                .appendingPathComponent("installers", isDirectory: true)
            if let driveEntries = try? FileManager.default.contentsOfDirectory(
                at: driveInstallersURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                for entry in driveEntries {
                    let ext = entry.pathExtension.lowercased()
                    guard ext == "app" || ext == "pkg" || ext == "dmg" else { continue }
                    let std = entry.standardizedFileURL
                    if seenPaths.contains(std.path) { continue }
                    if let item = Self.inspectLocalInstaller(at: std, isUserAdded: false) {
                        seenPaths.insert(std.path)
                        results.append(item)
                    }
                }
            }

            return results.sorted { lhs, rhs in
                if lhs.osMajor != rhs.osMajor { return lhs.osMajor > rhs.osMajor }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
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
                    let outBox = OSAllocatedUnfairLock(initialState: Data())
                    let readGroup = DispatchGroup()
                    readGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let d = pipe.fileHandleForReading.readDataToEndOfFile()
                        try? pipe.fileHandleForReading.close()
                        outBox.withLock { $0 = d }
                        readGroup.leave()
                    }
                    let exitSem = DispatchSemaphore(value: 0)
                    DispatchQueue.global(qos: .utility).async {
                        process.waitUntilExit()
                        exitSem.signal()
                    }
                    if exitSem.wait(timeout: .now() + 30) == .timedOut {
                        process.terminate()
                        if exitSem.wait(timeout: .now() + 1) == .timedOut && process.isRunning {
                            kill(process.processIdentifier, SIGKILL)
                            _ = exitSem.wait(timeout: .now() + 1)
                        }
                    }
                    _ = readGroup.wait(timeout: .now() + 2)
                    outputText = String(data: outBox.withLock { $0 }, encoding: .utf8) ?? ""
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
                        localAppPath: path,
                        sourceKind: .applicationsFolder,
                        isUserAddedLocal: false
                    )
                }
                continuation.resume(returning: fallback)
            }
        }
    }

    private nonisolated static func parseSizeToBytes(_ sizeStr: String) -> Int64 {
        let trimmed = sizeStr.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let numberToken = trimmed
            .components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .first(where: { !$0.isEmpty }) ?? "0"
        let value = Double(numberToken) ?? 0
        if lower.contains("gib") || lower.contains("gb") {
            return Int64(value * 1_073_741_824.0)
        }
        if lower.contains("mib") || lower.contains("mb") {
            return Int64(value * 1_048_576.0)
        }
        if lower.contains("kib") || lower.contains("kb") || lower.contains("k") {
            return Int64(value * 1024.0)
        }
        if lower.contains("bytes") || lower.hasSuffix("b") {
            return Int64(value)
        }
        // Apple's `softwareupdate --list-full-installers` reports bare integers in KiB
        return Int64(value * 1024.0)
    }

    /// Parses output from `softwareupdate --list-full-installers` (exposed for unit tests).
    nonisolated static func parseSoftwareUpdateFullInstallers(
        output: String,
        localApps: [(name: String, path: String)] = []
    ) -> [OfficialInstallerItem] {
        // Inspect local .app metadata once so point releases (e.g. 15.1 vs 15.4) match accurately
        let inspectedLocals: [(name: String, path: String, version: String?, build: String?)] = localApps.map { app in
            if let info = Self.inspectLocalInstaller(at: URL(fileURLWithPath: app.path)) {
                let realVer: String? = (info.version != "Local" && !info.version.hasSuffix(".0")) ? info.version : nil
                let realBuild = info.build == "Local .app" ? nil : info.build
                return (app.name, app.path, realVer, realBuild)
            }
            return (app.name, app.path, nil, nil)
        }

        var items: [OfficialInstallerItem] = []

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.contains("Title:") && line.contains("Version:") else { continue }

            let title = extractField("Title:", from: line) ?? "macOS"
            let version = extractField("Version:", from: line) ?? "0.0"
            let build = extractField("Build:", from: line) ?? "Unknown"
            let sizeStr = extractField("Size:", from: line) ?? "0"
            let sizeBytes = Self.parseSizeToBytes(sizeStr)

            let inferred = ModelCatalogService.inferOS(fromFileName: "\(title) \(version)")
            let majorFromVer = Int(version.split(separator: ".").first ?? "") ?? inferred.major

            let matchedLocal = inspectedLocals.first { app in
                guard app.name.localizedCaseInsensitiveContains(inferred.name) else { return false }
                // If we know the local app's exact build or full point version, require it to match
                if let localBuild = app.build, !localBuild.isEmpty, build != "Unknown" {
                    if localBuild.caseInsensitiveCompare(build) == .orderedSame {
                        return true
                    }
                    if let localVer = app.version, localVer == version {
                        return true
                    }
                    return false
                }
                if let localVer = app.version, !localVer.isEmpty, localVer != "\(majorFromVer).0" {
                    return localVer == version
                }
                return true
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
                    localAppPath: matchedLocal?.path,
                    sourceKind: matchedLocal != nil ? .applicationsFolder : .appleCatalog,
                    isUserAddedLocal: false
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
