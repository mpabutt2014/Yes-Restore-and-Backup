//
//  AppUpdateService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import CryptoKit
import Foundation

/// Self-contained native macOS Auto App Updater (zero third-party frameworks like Sparkle).
/// Supports:
/// 1. Custom `update.json` HTTPS feeds
/// 2. Standard GitHub Releases API feeds (`https://api.github.com/repos/<owner>/<repo>/releases/latest`)
/// 3. Offline local `.app` / `.zip` / `.dmg` updates from the imaging drive or Finder
nonisolated struct AppUpdateService: Sendable {

    static let defaultFeedURL = "https://api.github.com/repos/mpabutt2014/Yes-Restore-and-Backup/releases/latest"

    private static let feedURLKey = "YesRestoreBackup.UpdateFeedURL"
    private static let frequencyKey = "YesRestoreBackup.UpdateCheckFrequency"
    private static let lastCheckedKey = "YesRestoreBackup.UpdateLastChecked"
    private static let skippedVersionKey = "YesRestoreBackup.SkippedVersion"

    nonisolated static var currentAppVersion: String {
        let bundleVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        if let bundleVer, !bundleVer.isEmpty, compareVersions(bundleVer, AppMetadata.baseVersion) != .orderedAscending {
            return bundleVer
        }
        return AppMetadata.version
    }

    nonisolated static var currentAppBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    // MARK: - Persisted Preferences

    nonisolated func loadFeedURL() -> String {
        if let saved = UserDefaults.standard.string(forKey: Self.feedURLKey) {
            return saved
        }
        return Self.defaultFeedURL
    }

    nonisolated func saveFeedURL(_ url: String) {
        UserDefaults.standard.set(url.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.feedURLKey)
    }

    nonisolated func loadFrequency() -> UpdateCheckFrequency {
        guard let raw = UserDefaults.standard.string(forKey: Self.frequencyKey),
              let freq = UpdateCheckFrequency(rawValue: raw) else {
            return .daily
        }
        return freq
    }

    nonisolated func saveFrequency(_ freq: UpdateCheckFrequency) {
        UserDefaults.standard.set(freq.rawValue, forKey: Self.frequencyKey)
    }

    nonisolated func loadLastCheckedDate() -> Date? {
        UserDefaults.standard.object(forKey: Self.lastCheckedKey) as? Date
    }

    nonisolated func saveLastCheckedDate(_ date: Date) {
        UserDefaults.standard.set(date, forKey: Self.lastCheckedKey)
    }

    nonisolated func loadSkippedVersion() -> String? {
        UserDefaults.standard.string(forKey: Self.skippedVersionKey)
    }

    nonisolated func saveSkippedVersion(_ version: String?) {
        UserDefaults.standard.set(version, forKey: Self.skippedVersionKey)
    }

    nonisolated func shouldAutoCheckNow() -> Bool {
        let freq = loadFrequency()
        guard let interval = freq.intervalSeconds else { return false }
        guard let lastChecked = loadLastCheckedDate() else { return true }
        return Date().timeIntervalSince(lastChecked) >= interval
    }

    // MARK: - Semantic Version Comparison

    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let cleanL = lhs.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let cleanR = rhs.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "vV"))

        let partsL = cleanL.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let partsR = cleanR.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let maxCount = max(partsL.count, partsR.count)

        for i in 0..<maxCount {
            let a = i < partsL.count ? partsL[i] : 0
            let b = i < partsR.count ? partsR[i] : 0
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
        }
        return .orderedSame
    }

    // MARK: - Manifest Parsing (Custom update.json + GitHub Releases API)

    nonisolated static func parseUpdateManifestData(_ data: Data, sourceLabel: String = "Remote Feed") throws -> AppUpdateRelease {
        // 1. Try custom Yes Restore & Backup `update.json` schema
        if let manifest = try? JSONDecoder().decode(AppUpdateManifest.self, from: data),
           let url = URL(string: manifest.downloadURL) {
            return AppUpdateRelease(
                version: manifest.version,
                build: manifest.build ?? "1",
                releaseNotes: manifest.releaseNotes ?? "Bug fixes and improvements.",
                downloadURL: url,
                expectedSHA256: manifest.sha256,
                publishedAt: manifest.publishedAt,
                sourceLabel: sourceLabel,
                isLocalBundle: false
            )
        }

        // 2. Fallback: parse standard GitHub Releases API JSON
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let tagName = json["tag_name"] as? String,
           let assets = json["assets"] as? [[String: Any]] {
            let preferredAsset = assets.first { asset in
                guard let name = (asset["name"] as? String)?.lowercased() else { return false }
                return name.hasSuffix(".zip") || name.hasSuffix(".dmg")
            }
            if let downloadStr = preferredAsset?["browser_download_url"] as? String,
               let url = URL(string: downloadStr) {
                let notes = (json["body"] as? String) ?? "GitHub Release \(tagName)"
                let published = json["published_at"] as? String
                return AppUpdateRelease(
                    version: tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV")),
                    build: "1",
                    releaseNotes: notes,
                    downloadURL: url,
                    expectedSHA256: nil,
                    publishedAt: published,
                    sourceLabel: "GitHub Releases",
                    isLocalBundle: false
                )
            }
        }

        throw NSError(domain: "YesRestoreBackup.Updater", code: 1001, userInfo: [
            NSLocalizedDescriptionKey: "Unrecognized update manifest JSON. Expected Yes Restore & Backup update.json or GitHub Releases JSON."
        ])
    }

    // MARK: - Check for Updates (Remote Feed + Imaging Drive Offline Check)

    nonisolated func checkForUpdates(feedURLString: String, activeDrivePath: String) async throws -> AppUpdateRelease? {
        let currentVersion = Self.currentAppVersion
        saveLastCheckedDate(Date())

        // 1. Check remote feed if configured
        let trimmedURL = feedURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedURL.isEmpty, let feedURL = URL(string: trimmedURL) {
            var request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("YesRestoreBackup/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw NSError(domain: "YesRestoreBackup.Updater", code: http.statusCode, userInfo: [
                    NSLocalizedDescriptionKey: "Update server returned HTTP \(http.statusCode)."
                ])
            }
            let release = try Self.parseUpdateManifestData(data, sourceLabel: feedURL.host ?? "Remote Feed")
            if Self.compareVersions(release.version, currentVersion) == .orderedDescending {
                return release
            }
        }

        // 2. Offline check: inspect imaging drive for a newer standalone bundle or update.json
        let driveURL = URL(fileURLWithPath: activeDrivePath, isDirectory: true)
        let driveAppURL = driveURL.appendingPathComponent("Yes Restore & Backup.app", isDirectory: true)
        if driveAppURL.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL,
           let driveInfo = Self.readAppBundleVersion(at: driveAppURL),
           Self.compareVersions(driveInfo.version, currentVersion) == .orderedDescending {
            return AppUpdateRelease(
                version: driveInfo.version,
                build: driveInfo.build,
                releaseNotes: "Newer version found offline on imaging drive (\(activeDrivePath)).",
                downloadURL: driveAppURL,
                expectedSHA256: nil,
                publishedAt: nil,
                sourceLabel: "Imaging Drive (\(driveURL.lastPathComponent))",
                isLocalBundle: true
            )
        }

        return nil
    }

    // MARK: - Download, Verify SHA-256 & Atomic Self-Replace + Relaunch

    nonisolated func downloadAndInstall(
        release: AppUpdateRelease,
        onProgress: @escaping @Sendable (Double) -> Void,
        onStageChange: @escaping @Sendable (UpdateStatus) -> Void
    ) async throws {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YesRestoreUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let extractedAppURL: URL

        if release.isLocalBundle || release.downloadURL.isFileURL {
            let localURL = release.downloadURL
            if localURL.pathExtension.lowercased() == "app" {
                onStageChange(.installing(version: release.version))
                extractedAppURL = localURL
            } else {
                onStageChange(.verifying(version: release.version))
                if let expected = release.expectedSHA256, !expected.isEmpty {
                    let actual = try await Self.computeSHA256(for: localURL)
                    guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
                        throw NSError(domain: "YesRestoreBackup.Updater", code: 1002, userInfo: [
                            NSLocalizedDescriptionKey: "SHA-256 checksum mismatch! Expected \(expected.prefix(16))…, got \(actual.prefix(16))…"
                        ])
                    }
                }
                onStageChange(.installing(version: release.version))
                extractedAppURL = try Self.extractAppBundle(fromArchive: localURL, into: stagingDir)
            }
        } else {
            // Stream remote download with real progress
            onStageChange(.downloading(progress: 0, version: release.version))
            let downloadDest = stagingDir.appendingPathComponent(release.downloadURL.lastPathComponent)
            try await Self.downloadFile(from: release.downloadURL, to: downloadDest, onProgress: onProgress)

            // Verify SHA-256 if provided by manifest
            onStageChange(.verifying(version: release.version))
            if let expected = release.expectedSHA256, !expected.isEmpty {
                let actual = try await Self.computeSHA256(for: downloadDest)
                guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
                    throw NSError(domain: "YesRestoreBackup.Updater", code: 1002, userInfo: [
                        NSLocalizedDescriptionKey: "SHA-256 verification failed! Update aborted for safety."
                    ])
                }
            }

            onStageChange(.installing(version: release.version))
            extractedAppURL = try Self.extractAppBundle(fromArchive: downloadDest, into: stagingDir)
        }

        // Launch detached atomic replacement & relaunch helper script
        try Self.scheduleAtomicReplaceAndRelaunch(newAppURL: extractedAppURL, stagingDir: stagingDir)
        onStageChange(.readyToRelaunch(version: release.version))
    }

    nonisolated static func generateSampleManifestJSON() -> String {
        let sample = AppUpdateManifest(
            version: "2.1.0",
            build: "2",
            releaseNotes: "• Updated Intel Mac model catalog\n• Improved Target Disk Mode & ASR backup verification\n• Developed by Muhammad Muzammal Ashraf",
            downloadURL: "https://your-server-or-github.com/releases/YesRestoreBackup-2.1.0.zip",
            sha256: "REPLACE_WITH_SHASUM_A_256_HEX_OF_ZIP_FILE",
            publishedAt: ISO8601DateFormatter().string(from: Date()),
            minimumMacOS: "14.0"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sample),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    // MARK: - Private Helpers

    private nonisolated static func readAppBundleVersion(at appURL: URL) -> (version: String, build: String)? {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = dict["CFBundleShortVersionString"] as? String else {
            return nil
        }
        let build = (dict["CFBundleVersion"] as? String) ?? "1"
        return (version, build)
    }

    private nonisolated static func downloadFile(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let (bytes, response) = try await URLSession.shared.bytes(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "YesRestoreBackup.Updater", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "Download failed with HTTP \(http.statusCode)."
            ])
        }

        let expectedLength = response.expectedContentLength
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(256 * 1024)
        var received: Int64 = 0

        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 256 * 1024 {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if expectedLength > 0 {
                    onProgress(min(Double(received) / Double(expectedLength), 1.0))
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
        }
        onProgress(1.0)
    }

    private nonisolated static func computeSHA256(for fileURL: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                let data = try handle.read(upToCount: 4 * 1024 * 1024) ?? Data()
                if data.isEmpty { break }
                hasher.update(data: data)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    private nonisolated static func extractAppBundle(fromArchive archiveURL: URL, into stagingDir: URL) throws -> URL {
        let ext = archiveURL.pathExtension.lowercased()
        let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        if ext == "zip" {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-xk", archiveURL.path, extractDir.path]
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                throw NSError(domain: "YesRestoreBackup.Updater", code: 1003, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to extract ZIP update archive."
                ])
            }
        } else if ext == "dmg" {
            let mountDir = stagingDir.appendingPathComponent("dmg_mount", isDirectory: true)
            try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)

            let attach = Process()
            attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            attach.arguments = ["attach", archiveURL.path, "-nobrowse", "-noverify", "-mountpoint", mountDir.path]
            try attach.run()
            attach.waitUntilExit()
            guard attach.terminationStatus == 0 else {
                throw NSError(domain: "YesRestoreBackup.Updater", code: 1004, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to mount DMG update image."
                ])
            }
            defer {
                let detach = Process()
                detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                detach.arguments = ["detach", mountDir.path, "-force"]
                try? detach.run()
                detach.waitUntilExit()
            }

            if let foundInDMG = findAppBundle(inside: mountDir) {
                let copied = extractDir.appendingPathComponent(foundInDMG.lastPathComponent)
                try FileManager.default.copyItem(at: foundInDMG, to: copied)
                return copied
            }
        } else {
            throw NSError(domain: "YesRestoreBackup.Updater", code: 1005, userInfo: [
                NSLocalizedDescriptionKey: "Unsupported update package format '.\(ext)'. Use .zip, .dmg, or .app."
            ])
        }

        guard let appURL = findAppBundle(inside: extractDir) else {
            throw NSError(domain: "YesRestoreBackup.Updater", code: 1006, userInfo: [
                NSLocalizedDescriptionKey: "No valid .app bundle found inside the update package."
            ])
        }
        return appURL
    }

    private nonisolated static func findAppBundle(inside directory: URL) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for url in entries where url.pathExtension.lowercased() == "app" {
            let plist = url.appendingPathComponent("Contents/Info.plist")
            if FileManager.default.fileExists(atPath: plist.path) {
                return url
            }
        }
        return nil
    }

    private nonisolated static func scheduleAtomicReplaceAndRelaunch(newAppURL: URL, stagingDir: URL) throws {
        let currentAppURL = Bundle.main.bundleURL
        let parentDir = currentAppURL.deletingLastPathComponent()
        let needsAdmin = !FileManager.default.isWritableFile(atPath: parentDir.path)
        let currentPID = ProcessInfo.processInfo.processIdentifier

        let updaterScriptURL = stagingDir.appendingPathComponent("apply_update.sh")
        let qCurrent = CommandExecutionService.shellQuote(currentAppURL.path)
        let qNew = CommandExecutionService.shellQuote(newAppURL.path)
        let qBackup = CommandExecutionService.shellQuote(currentAppURL.path + ".bak")
        let qStaging = CommandExecutionService.shellQuote(stagingDir.path)

        let swapBlock = """
        /bin/rm -rf \(qBackup)
        /bin/mv \(qCurrent) \(qBackup)
        if /usr/bin/ditto \(qNew) \(qCurrent); then
            /bin/chmod +x \(CommandExecutionService.shellQuote(currentAppURL.path + "/Contents/Resources/macdeploy.sh")) 2>/dev/null || true
            /bin/chmod +x \(CommandExecutionService.shellQuote(currentAppURL.path + "/Contents/Resources/sysprep.sh")) 2>/dev/null || true
            /bin/rm -rf \(qBackup)
        else
            /bin/mv \(qBackup) \(qCurrent)
            exit 1
        fi
        """

        let scriptBody: String
        if needsAdmin {
            let escapedSwap = swapBlock
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            scriptBody = """
            #!/bin/zsh
            while /bin/kill -0 \(currentPID) 2>/dev/null; do /bin/sleep 0.25; done
            /usr/bin/osascript -e "do shell script \\"\(escapedSwap)\\" with administrator privileges"
            /usr/bin/open \(qCurrent)
            /bin/rm -rf \(qStaging)
            """
        } else {
            scriptBody = """
            #!/bin/zsh
            while /bin/kill -0 \(currentPID) 2>/dev/null; do /bin/sleep 0.25; done
            \(swapBlock)
            /usr/bin/open \(qCurrent)
            /bin/rm -rf \(qStaging)
            """
        }

        try scriptBody.write(to: updaterScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: updaterScriptURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/zsh")
        launcher.arguments = ["-c", "/usr/bin/nohup \(CommandExecutionService.shellQuote(updaterScriptURL.path)) >/dev/null 2>&1 &"]
        try launcher.run()
    }
}
