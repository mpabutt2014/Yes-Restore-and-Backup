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
    static let expectedBundleIdentifier = "com.muzammal.yes-restore-backup"

    private static let feedURLKey = "YesRestoreBackup.UpdateFeedURL"
    private static let frequencyKey = "YesRestoreBackup.UpdateCheckFrequency"
    private static let lastCheckedKey = "YesRestoreBackup.UpdateLastChecked"
    private static let skippedVersionKey = "YesRestoreBackup.SkippedVersion"

    nonisolated static var currentAppVersion: String {
        let bundleVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        if let bundleVer, !bundleVer.isEmpty, compareVersions(bundleVer, AppMetadata.baseVersion) != .orderedAscending {
            return bundleVer
        }
        return AppMetadata.baseVersion
    }

    nonisolated static var currentAppBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    /// Validates that an update feed or download URL uses HTTPS (or `file://` for explicit local packages,
    /// or `http://localhost` / `http://127.0.0.1` for local development testing).
    nonisolated static func isAllowedUpdateURL(_ url: URL, allowLocalFile: Bool = false) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" {
            return !(url.host?.isEmpty ?? true)
        }
        if allowLocalFile && scheme == "file" {
            return true
        }
        if scheme == "http", let host = url.host?.lowercased(),
           host == "localhost" || host == "127.0.0.1" || host == "::1" {
            return true
        }
        return false
    }

    /// Extracts an optional `ed25519SignatureBase64` field from raw update manifest JSON.
    nonisolated static func extractEd25519Signature(fromManifestData data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sig = json["ed25519SignatureBase64"] as? String else {
            return nil
        }
        let trimmed = sig.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Verifies a detached Ed25519 signature over `data` using a base64-encoded raw 32-byte public key.
    nonisolated static func verifyEd25519Signature(
        data: Data,
        signatureBase64: String,
        publicKeyBase64: String
    ) throws -> Bool {
        guard let sigData = Data(base64Encoded: signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let pubKeyData = Data(base64Encoded: publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw NSError(domain: "YesRestoreBackup.Updater", code: 1011, userInfo: [
                NSLocalizedDescriptionKey: "Malformed base64 Ed25519 signature or public key."
            ])
        }
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: pubKeyData)
        return publicKey.isValidSignature(sigData, for: data)
    }

    /// Verifies a detached Ed25519 signature over the SHA-256 digest (or raw bytes) of a downloaded file.
    nonisolated static func verifyEd25519Signature(
        forFileAt fileURL: URL,
        signatureBase64: String,
        publicKeyBase64: String
    ) throws -> Bool {
        let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
        return try verifyEd25519Signature(
            data: data,
            signatureBase64: signatureBase64,
            publicKeyBase64: publicKeyBase64
        )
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

    /// Returns true iff `value` is a 64-character hexadecimal SHA-256 digest.
    nonisolated static func isValidSHA256Hex(_ value: String?) -> Bool {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count == 64 else { return false }
        return raw.allSatisfy(\.isHexDigit)
    }

    // MARK: - Manifest Parsing (Custom update.json + GitHub Releases API)

    nonisolated static func parseUpdateManifestData(
        _ data: Data,
        sourceLabel: String = "Remote Feed",
        allowLocalFile: Bool = false
    ) throws -> AppUpdateRelease {
        // 1. Try custom Yes Restore & Backup `update.json` schema
        if let manifest = try? JSONDecoder().decode(AppUpdateManifest.self, from: data),
           let url = URL(string: manifest.downloadURL) {
            guard isAllowedUpdateURL(url, allowLocalFile: allowLocalFile) else {
                throw NSError(domain: "YesRestoreBackup.Updater", code: 1001, userInfo: [
                    NSLocalizedDescriptionKey: "Refused insecure update download URL in manifest (HTTPS is required)."
                ])
            }
            return AppUpdateRelease(
                version: manifest.version,
                build: manifest.build ?? "1",
                releaseNotes: manifest.releaseNotes ?? "Bug fixes and improvements.",
                downloadURL: url,
                expectedSHA256: manifest.sha256,
                publishedAt: manifest.publishedAt,
                sourceLabel: sourceLabel,
                isLocalBundle: url.isFileURL
            )
        }

        // 2. Fallback: parse standard GitHub Releases API JSON (prefer .zip over .dmg)
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let tagName = json["tag_name"] as? String,
           let assets = json["assets"] as? [[String: Any]] {
            let zipAsset = assets.first { asset in
                ((asset["name"] as? String)?.lowercased() ?? "").hasSuffix(".zip")
            }
            let dmgAsset = assets.first { asset in
                ((asset["name"] as? String)?.lowercased() ?? "").hasSuffix(".dmg")
            }
            let preferredAsset = zipAsset ?? dmgAsset
            if let downloadStr = preferredAsset?["browser_download_url"] as? String,
               let url = URL(string: downloadStr) {
                guard isAllowedUpdateURL(url, allowLocalFile: false) else {
                    throw NSError(domain: "YesRestoreBackup.Updater", code: 1001, userInfo: [
                        NSLocalizedDescriptionKey: "Refused insecure GitHub Release download URL (HTTPS is required)."
                    ])
                }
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

    /// Extracts companion checksum/manifest asset URLs (`update.json` or `SHA256SUMS.txt`) from a GitHub Release response.
    private nonisolated static func extractGitHubCompanionSHA256URL(
        from data: Data,
        assetFileName: String
    ) -> (updateJSONURL: URL?, shaSumsURL: URL?) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = json["assets"] as? [[String: Any]] else {
            return (nil, nil)
        }
        var updateJSON: URL?
        var shaSums: URL?
        for asset in assets {
            guard let name = (asset["name"] as? String)?.lowercased(),
                  let urlStr = asset["browser_download_url"] as? String,
                  let url = URL(string: urlStr),
                  isAllowedUpdateURL(url, allowLocalFile: false) else { continue }
            if name == "update.json" {
                updateJSON = url
            } else if name.contains("sha256") && name.hasSuffix(".txt") {
                shaSums = url
            }
        }
        _ = assetFileName
        return (updateJSON, shaSums)
    }

    nonisolated static func parseSHA256FromSums(_ text: String, matchingFileName fileName: String) -> String? {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard let firstSpace = line.firstIndex(where: { $0.isWhitespace }) else { continue }
            let hash = String(line[..<firstSpace])
            let target = String(line[firstSpace...])
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            if hash.count == 64,
               hash.allSatisfy({ $0.isHexDigit }),
               target.caseInsensitiveCompare(fileName) == .orderedSame || target.hasSuffix("/" + fileName) {
                return hash
            }
        }
        return nil
    }

    // MARK: - Check for Updates (Remote Feed + Imaging Drive Offline Check)

    nonisolated func checkForUpdates(feedURLString: String, activeDrivePath: String) async throws -> AppUpdateRelease? {
        let currentVersion = Self.currentAppVersion
        saveLastCheckedDate(Date())

        var remoteError: Error?

        // 1. Check remote feed if configured (failures fall through to offline check before rethrowing)
        let trimmedURL = feedURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedURL.isEmpty, let feedURL = URL(string: trimmedURL) {
            do {
                guard Self.isAllowedUpdateURL(feedURL, allowLocalFile: false) else {
                    throw NSError(domain: "YesRestoreBackup.Updater", code: 1001, userInfo: [
                        NSLocalizedDescriptionKey: "Refused insecure update feed URL (HTTPS is required)."
                    ])
                }
                var request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                request.setValue("YesRestoreBackup/\(currentVersion)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw NSError(domain: "YesRestoreBackup.Updater", code: http.statusCode, userInfo: [
                        NSLocalizedDescriptionKey: "Update server returned HTTP \(http.statusCode)."
                    ])
                }
                var release = try Self.parseUpdateManifestData(
                    data,
                    sourceLabel: feedURL.host ?? "Remote Feed",
                    allowLocalFile: false
                )

                // If GitHub Releases JSON omitted a valid 64-hex expectedSHA256, fetch companion update.json / SHA256SUMS.txt
                if !Self.isValidSHA256Hex(release.expectedSHA256) {
                    let companions = Self.extractGitHubCompanionSHA256URL(
                        from: data,
                        assetFileName: release.downloadURL.lastPathComponent
                    )
                    var resolvedSHA: String?
                    if let manifestURL = companions.updateJSONURL {
                        var mReq = URLRequest(url: manifestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                        mReq.setValue("YesRestoreBackup/\(currentVersion)", forHTTPHeaderField: "User-Agent")
                        if let (mData, mResp) = try? await URLSession.shared.data(for: mReq),
                           (mResp as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? true,
                           let manifest = try? JSONDecoder().decode(AppUpdateManifest.self, from: mData),
                           let manifestDownloadURL = URL(string: manifest.downloadURL),
                           manifestDownloadURL.lastPathComponent.caseInsensitiveCompare(release.downloadURL.lastPathComponent) == .orderedSame,
                           let sha = manifest.sha256?.trimmingCharacters(in: .whitespacesAndNewlines),
                           Self.isValidSHA256Hex(sha) {
                            resolvedSHA = sha.lowercased()
                        }
                    }
                    if resolvedSHA == nil, let sumsURL = companions.shaSumsURL {
                        var sReq = URLRequest(url: sumsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                        sReq.setValue("YesRestoreBackup/\(currentVersion)", forHTTPHeaderField: "User-Agent")
                        if let (sData, sResp) = try? await URLSession.shared.data(for: sReq),
                           (sResp as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? true,
                           let sText = String(data: sData, encoding: .utf8) {
                            resolvedSHA = Self.parseSHA256FromSums(sText, matchingFileName: release.downloadURL.lastPathComponent)
                        }
                    }
                    if let resolvedSHA {
                        release = AppUpdateRelease(
                            version: release.version,
                            build: release.build,
                            releaseNotes: release.releaseNotes,
                            downloadURL: release.downloadURL,
                            expectedSHA256: resolvedSHA,
                            publishedAt: release.publishedAt,
                            sourceLabel: release.sourceLabel,
                            isLocalBundle: release.isLocalBundle
                        )
                    }
                }

                if Self.compareVersions(release.version, currentVersion) == .orderedDescending {
                    return release
                }
            } catch {
                remoteError = error
            }
        }

        // 2. Offline check: inspect imaging drive for a newer standalone bundle or local update.json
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

        let driveManifestURL = driveURL.appendingPathComponent("update.json")
        if let manifestData = try? Data(contentsOf: driveManifestURL),
           let offlineRelease = try? Self.parseUpdateManifestData(
               manifestData,
               sourceLabel: "Imaging Drive (\(driveURL.lastPathComponent))",
               allowLocalFile: true
           ),
           Self.compareVersions(offlineRelease.version, currentVersion) == .orderedDescending {
            return offlineRelease
        }

        if let remoteError {
            throw remoteError
        }

        return nil
    }

    // MARK: - Download, Verify SHA-256 & Atomic Self-Replace + Relaunch

    nonisolated func downloadAndInstall(
        release: AppUpdateRelease,
        onProgress: @escaping @Sendable (Double) -> Void,
        onStageChange: @escaping @Sendable (UpdateStatus) -> Void
    ) async throws {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("YesRestoreUpdate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stagingDir.path)

        do {
            let extractedAppURL: URL

            if release.downloadURL.isFileURL {
                let localURL = release.downloadURL
                if localURL.pathExtension.lowercased() == "app" {
                    onStageChange(.installing(version: release.version))
                    extractedAppURL = localURL
                } else {
                    onStageChange(.verifying(version: release.version))
                    if let expected = release.expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines), !expected.isEmpty {
                        guard Self.isValidSHA256Hex(expected) else {
                            throw NSError(domain: "YesRestoreBackup.Updater", code: 1002, userInfo: [
                                NSLocalizedDescriptionKey: "Local update manifest contains a malformed SHA-256 checksum."
                            ])
                        }
                        let actual = try await Self.computeSHA256(for: localURL)
                        guard Self.constantTimeHexEqual(actual, expected) else {
                            throw NSError(domain: "YesRestoreBackup.Updater", code: 1002, userInfo: [
                                NSLocalizedDescriptionKey: "SHA-256 checksum mismatch! Expected \(expected.prefix(16))…, got \(actual.prefix(16))…"
                            ])
                        }
                    }
                    onStageChange(.installing(version: release.version))
                    extractedAppURL = try await Task.detached(priority: .userInitiated) {
                        try Self.extractAppBundle(fromArchive: localURL, into: stagingDir)
                    }.value
                }
            } else {
                guard Self.isAllowedUpdateURL(release.downloadURL, allowLocalFile: false) else {
                    throw NSError(domain: "YesRestoreBackup.Updater", code: 1001, userInfo: [
                        NSLocalizedDescriptionKey: "Refused insecure update download URL (HTTPS is required)."
                    ])
                }
                // Fail closed: remote HTTPS downloads MUST provide a valid 64-char hex SHA-256 checksum.
                guard let expected = release.expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines),
                      Self.isValidSHA256Hex(expected) else {
                    throw NSError(domain: "YesRestoreBackup.Updater", code: 1002, userInfo: [
                        NSLocalizedDescriptionKey: "Remote update is missing a valid SHA-256 checksum. Update aborted for safety."
                    ])
                }

                // Download remote update package using URLSession.download
                onStageChange(.downloading(progress: 0, version: release.version))
                let downloadDest = stagingDir.appendingPathComponent(release.downloadURL.lastPathComponent)
                try await Self.downloadFile(from: release.downloadURL, to: downloadDest, onProgress: onProgress)

                // Verify SHA-256 strictly before extracting
                onStageChange(.verifying(version: release.version))
                let actual = try await Self.computeSHA256(for: downloadDest)
                guard Self.constantTimeHexEqual(actual, expected) else {
                    throw NSError(domain: "YesRestoreBackup.Updater", code: 1002, userInfo: [
                        NSLocalizedDescriptionKey: "SHA-256 verification failed! Update aborted for safety."
                    ])
                }

                onStageChange(.installing(version: release.version))
                extractedAppURL = try await Task.detached(priority: .userInitiated) {
                    try Self.extractAppBundle(fromArchive: downloadDest, into: stagingDir)
                }.value
            }

            // Validate extracted bundle identity and strict code signature integrity before swapping
            try await Task.detached(priority: .userInitiated) {
                try Self.verifyExtractedBundle(at: extractedAppURL)
            }.value

            // Preserve Full Disk Access across updates when Local Bench Signer is installed on this Mac.
            let pendingBenchResignSHA1: String? = await Task.detached(priority: .userInitiated) { () -> String? in
                guard let certSHA1 = BenchCodeSigningService.installedBenchCertificateSHA1() else {
                    return nil
                }
                let extractedSig = BenchCodeSigningService.evaluateStatus(bundleURL: extractedAppURL)
                if extractedSig.signatureKind == .persistentBenchSigner {
                    return nil
                }
                if ZeroPromptAuthService.supportsBenchResign() {
                    let resign = ZeroPromptAuthService.resignAppBundle(
                        appPath: extractedAppURL.path,
                        certSHA1: certSHA1
                    )
                    if resign.success {
                        return nil
                    }
                }
                // Fallback: re-sign inside elevated swap_bundle.sh during atomic bundle replacement
                return certSHA1
            }.value

            // Launch detached atomic replacement & relaunch helper script
            try Self.scheduleAtomicReplaceAndRelaunch(
                newAppURL: extractedAppURL,
                stagingDir: stagingDir,
                benchResignCertSHA1: pendingBenchResignSHA1
            )
            onStageChange(.readyToRelaunch(version: release.version))
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            throw error
        }
    }

    nonisolated static func generateSampleManifestJSON() -> String {
        let sample = AppUpdateManifest(
            version: "2.3.0",
            build: "20",
            releaseNotes: "• Updated Intel Mac model catalog\n• Improved Target Disk Mode & ASR backup verification\n• Developed by Muhammad Muzammal Ashraf",
            downloadURL: "https://your-server-or-github.com/releases/YesRestoreBackup-2.3.0.zip",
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

    private nonisolated static func constantTimeHexEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.lowercased().utf8)
        let b = Array(rhs.lowercased().utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) {
            diff |= (x ^ y)
        }
        return diff == 0
    }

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

    private struct CodeSignatureMetadata: Sendable {
        let identifier: String?
        let teamIdentifier: String?
        let authorities: [String]
        let isAdHoc: Bool
    }

    private nonisolated static func inspectCodeSignatureMetadata(at bundleURL: URL) -> CodeSignatureMetadata? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["-dvv", bundleURL.path]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return nil
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }

        let combined = (String(data: outData, encoding: .utf8) ?? "") + "\n" + (String(data: errData, encoding: .utf8) ?? "")
        var identifier: String?
        var teamIdentifier: String?
        var authorities: [String] = []
        var isAdHoc = false

        for rawLine in combined.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("Identifier=") {
                let val = String(line.dropFirst("Identifier=".count)).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty { identifier = val }
            } else if line.hasPrefix("TeamIdentifier=") {
                let val = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty && val.lowercased() != "not set" {
                    teamIdentifier = val
                }
            } else if line.hasPrefix("Authority=") {
                let val = String(line.dropFirst("Authority=".count)).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty { authorities.append(val) }
            } else if line.hasPrefix("Signature=adhoc") || line.contains("flags=0x2(adhoc)") {
                isAdHoc = true
            }
        }
        return CodeSignatureMetadata(
            identifier: identifier,
            teamIdentifier: teamIdentifier,
            authorities: authorities,
            isAdHoc: isAdHoc
        )
    }

    nonisolated static func verifyExtractedBundle(
        at appURL: URL,
        allowUnsignedDevBuild: Bool = false,
        hostBundleURL: URL = Bundle.main.bundleURL,
        expectedEd25519PublicKeyBase64: String? = Bundle.main.infoDictionary?["YesRestoreUpdateEd25519PublicKey"] as? String,
        ed25519SignatureBase64: String? = nil,
        signedPayloadURL: URL? = nil
    ) throws {
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoPlistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = dict["CFBundleIdentifier"] as? String else {
            throw NSError(domain: "YesRestoreBackup.Updater", code: 1008, userInfo: [
                NSLocalizedDescriptionKey: "Update package is missing a valid Info.plist."
            ])
        }
        guard bundleID == expectedBundleIdentifier else {
            throw NSError(domain: "YesRestoreBackup.Updater", code: 1009, userInfo: [
                NSLocalizedDescriptionKey: "Update bundle identifier mismatch (expected \(expectedBundleIdentifier), got \(bundleID))."
            ])
        }

        // Fail closed: require strict deep code signature verification unless explicitly flagged for unsigned dev builds.
        guard !allowUnsignedDevBuild else { return }

        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verify.arguments = ["--verify", "--deep", "--strict", appURL.path]
        verify.standardInput = FileHandle.nullDevice
        verify.standardOutput = FileHandle.nullDevice
        verify.standardError = FileHandle.nullDevice
        try verify.run()
        verify.waitUntilExit()
        guard verify.terminationStatus == 0 else {
            throw NSError(domain: "YesRestoreBackup.Updater", code: 1010, userInfo: [
                NSLocalizedDescriptionKey: "Code signature verification failed for update app bundle (unsigned or tampered). Update aborted."
            ])
        }

        // Verify code directory metadata (Identifier matches Info.plist)
        guard let candidateMeta = inspectCodeSignatureMetadata(at: appURL) else {
            throw NSError(domain: "YesRestoreBackup.Updater", code: 1010, userInfo: [
                NSLocalizedDescriptionKey: "Unable to inspect code signature metadata on update bundle. Update aborted."
            ])
        }
        if let signedID = candidateMeta.identifier, signedID != expectedBundleIdentifier {
            throw NSError(domain: "YesRestoreBackup.Updater", code: 1009, userInfo: [
                NSLocalizedDescriptionKey: "Signed code-directory identifier mismatch (expected \(expectedBundleIdentifier), got \(signedID))."
            ])
        }

        // If an Ed25519 update public key is configured, require a valid detached Ed25519 signature.
        var ed25519Verified = false
        if let pubKey = expectedEd25519PublicKeyBase64?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pubKey.isEmpty {
            guard let sig = ed25519SignatureBase64?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !sig.isEmpty,
                  let payloadURL = signedPayloadURL else {
                throw NSError(domain: "YesRestoreBackup.Updater", code: 1011, userInfo: [
                    NSLocalizedDescriptionKey: "Update package is missing a required Ed25519 signature. Update aborted."
                ])
            }
            let valid = try verifyEd25519Signature(forFileAt: payloadURL, signatureBase64: sig, publicKeyBase64: pubKey)
            guard valid else {
                throw NSError(domain: "YesRestoreBackup.Updater", code: 1011, userInfo: [
                    NSLocalizedDescriptionKey: "Ed25519 signature verification failed for update package. Update aborted."
                ])
            }
            ed25519Verified = true
        }

        // Anti-downgrade & signer-trust check: never allow a signed app (Developer ID / trusted cert
        // or Persistent Bench Signer) to be downgraded to an arbitrary ad-hoc or unsigned bundle.
        let candidateStatus = BenchCodeSigningService.evaluateStatus(bundleURL: appURL)
        guard candidateStatus.signatureKind != .unsigned else {
            throw NSError(domain: "YesRestoreBackup.Updater", code: 1010, userInfo: [
                NSLocalizedDescriptionKey: "Refused unsigned update bundle."
            ])
        }

        let hostStatus = BenchCodeSigningService.evaluateStatus(bundleURL: hostBundleURL)
        let hostMeta = inspectCodeSignatureMetadata(at: hostBundleURL)

        switch hostStatus.signatureKind {
        case .developerIDOrTrustedCert:
            guard candidateStatus.signatureKind == .developerIDOrTrustedCert else {
                throw NSError(domain: "YesRestoreBackup.Updater", code: 1012, userInfo: [
                    NSLocalizedDescriptionKey: "Refused signing-level downgrade: update bundle must be signed with a trusted Developer ID certificate matching the installed app."
                ])
            }
            if let hostTeam = hostMeta?.teamIdentifier {
                guard candidateMeta.teamIdentifier == hostTeam else {
                    throw NSError(domain: "YesRestoreBackup.Updater", code: 1012, userInfo: [
                        NSLocalizedDescriptionKey: "Refused update bundle with mismatched TeamIdentifier (expected \(hostTeam), got \(candidateMeta.teamIdentifier ?? "none"))."
                    ])
                }
            }
        case .persistentBenchSigner:
            let hasValidBenchCN = candidateStatus.signatureKind == .persistentBenchSigner
                && candidateMeta.authorities.contains { $0.contains(BenchCodeSigningService.certificateCommonName) }
            let isTrustedUpgrade = candidateStatus.signatureKind == .developerIDOrTrustedCert
            guard hasValidBenchCN || isTrustedUpgrade || ed25519Verified else {
                throw NSError(domain: "YesRestoreBackup.Updater", code: 1012, userInfo: [
                    NSLocalizedDescriptionKey: "Refused signing-level downgrade from Local Bench Signer to an untrusted ad-hoc update bundle."
                ])
            }
        case .adHoc, .unsigned:
            if candidateStatus.signatureKind == .persistentBenchSigner,
               !candidateMeta.authorities.contains(where: { $0.contains(BenchCodeSigningService.certificateCommonName) }) {
                throw NSError(domain: "YesRestoreBackup.Updater", code: 1012, userInfo: [
                    NSLocalizedDescriptionKey: "Update bundle claims bench signer status without expected certificate authority."
                ])
            }
            if let hostTeam = hostMeta?.teamIdentifier,
               let candTeam = candidateMeta.teamIdentifier,
               candTeam != hostTeam {
                throw NSError(domain: "YesRestoreBackup.Updater", code: 1012, userInfo: [
                    NSLocalizedDescriptionKey: "Refused update bundle with mismatched TeamIdentifier."
                ])
            }
        }
    }

    private nonisolated static func downloadFile(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300)
        request.setValue("YesRestoreBackup/\(Self.currentAppVersion)", forHTTPHeaderField: "User-Agent")
        final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
            let onProgress: @Sendable (Double) -> Void
            init(onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }
            func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
            func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
                if totalBytesExpectedToWrite > 0 {
                    onProgress(min(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 1.0))
                }
            }
        }
        let delegate = ProgressDelegate(onProgress: onProgress)
        let (tempURL, response) = try await URLSession.shared.download(for: request, delegate: delegate)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: tempURL)
            throw NSError(domain: "YesRestoreBackup.Updater", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "Download failed with HTTP \(http.statusCode)."
            ])
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: tempURL, to: destination)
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

    /// Detects archive format (`"zip"` or `"dmg"`) from path extension, falling back to
    /// ZIP (`PK\x03\x04`) header magic, UDIF DMG (`koly`) trailer magic, or `hdiutil imageinfo`.
    nonisolated static func detectArchiveFormat(at archiveURL: URL) -> String? {
        let ext = archiveURL.pathExtension.lowercased()
        if ext == "zip" || ext == "dmg" {
            return ext
        }
        if let handle = try? FileHandle(forReadingFrom: archiveURL) {
            defer { try? handle.close() }
            if let header = try? handle.read(upToCount: 4), header.count == 4 {
                let bytes = Array(header)
                // Standard ZIP local file header (PK\x03\x04) or empty archive (PK\x05\x06)
                if bytes == [0x50, 0x4B, 0x03, 0x04] || bytes == [0x50, 0x4B, 0x05, 0x06] {
                    return "zip"
                }
            }
            if let fileSize = try? handle.seekToEnd(), fileSize >= 512 {
                do {
                    try handle.seek(toOffset: fileSize - 512)
                    if let trailer = try handle.read(upToCount: 4), trailer.count == 4,
                       Array(trailer) == [0x6B, 0x6F, 0x6C, 0x79] { // "koly" UDIF trailer
                        return "dmg"
                    }
                } catch {
                    // Fall through to hdiutil probe
                }
            }
        }
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        probe.arguments = ["imageinfo", archiveURL.path]
        probe.standardInput = FileHandle.nullDevice
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        if (try? probe.run()) != nil {
            probe.waitUntilExit()
            if probe.terminationStatus == 0 {
                return "dmg"
            }
        }
        return nil
    }

    private nonisolated static func extractAppBundle(fromArchive archiveURL: URL, into stagingDir: URL) throws -> URL {
        let ext = archiveURL.pathExtension.lowercased()
        let format = detectArchiveFormat(at: archiveURL)
        let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        if format == "zip" {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-xk", archiveURL.path, extractDir.path]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                throw NSError(domain: "YesRestoreBackup.Updater", code: 1003, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to extract ZIP update archive."
                ])
            }
        } else if format == "dmg" {
            let mountDir = stagingDir.appendingPathComponent("dmg_mount", isDirectory: true)
            try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)

            let attach = Process()
            attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            attach.arguments = ["attach", archiveURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path]
            attach.standardInput = FileHandle.nullDevice
            attach.standardOutput = FileHandle.nullDevice
            attach.standardError = FileHandle.nullDevice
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
                detach.standardInput = FileHandle.nullDevice
                detach.standardOutput = FileHandle.nullDevice
                detach.standardError = FileHandle.nullDevice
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

    private nonisolated static func findAppBundle(inside directory: URL, maxDepth: Int = 2) -> URL? {
        guard maxDepth >= 1,
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: [.isDirectoryKey],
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
        guard maxDepth > 1 else { return nil }
        for url in entries where url.pathExtension.lowercased() != "app" {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
               let nested = findAppBundle(inside: url, maxDepth: maxDepth - 1) {
                return nested
            }
        }
        return nil
    }

    /// Builds the atomic bundle replacement script, optionally re-signing with the local Bench Signer
    /// certificate SHA-1 so Full Disk Access (TCC) survives every in-app update automatically.
    nonisolated static func buildSwapScriptBody(
        currentAppPath: String,
        newAppPath: String,
        benchResignCertSHA1: String?
    ) -> String {
        let qCurrent = CommandExecutionService.shellQuote(currentAppPath)
        let qNew = CommandExecutionService.shellQuote(newAppPath)
        let qBackup = CommandExecutionService.shellQuote(currentAppPath + ".bak")
        let qMacdeploy = CommandExecutionService.shellQuote(currentAppPath + "/Contents/Resources/macdeploy.sh")
        let qRecovery = CommandExecutionService.shellQuote(currentAppPath + "/Contents/Resources/recovery_restore.sh")
        let qSysprep = CommandExecutionService.shellQuote(currentAppPath + "/Contents/Resources/sysprep.sh")
        let qVdmHelper = CommandExecutionService.shellQuote(currentAppPath + "/Contents/Resources/yes-vdm-helper")
        let qEfiHelper = CommandExecutionService.shellQuote(currentAppPath + "/Contents/Resources/yes-apfs-efi-embed")

        let postCopyBlock: String
        if let sha1 = benchResignCertSHA1, BenchCodeSigningService.isValidCertSHA1(sha1) {
            let normalizedSHA = sha1.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let qSHA = CommandExecutionService.shellQuote(normalizedSHA)
            let qKeychain = CommandExecutionService.shellQuote(BenchCodeSigningService.systemKeychainPath)
            let qReqArg = CommandExecutionService.shellQuote("=designated => \(BenchCodeSigningService.designatedRequirement(forCertSHA1: normalizedSHA))")
            postCopyBlock = """
                if [[ ! -L \(qCurrent) ]]; then
                    /usr/bin/xattr -cr \(qCurrent) 2>/dev/null || true
                fi
                for res_item in \(qMacdeploy) \(qRecovery) \(qSysprep) \(qVdmHelper) \(qEfiHelper); do
                    if [[ -f "$res_item" && ! -L "$res_item" ]]; then
                        /bin/chmod +x "$res_item" || rollback
                    fi
                done
                if [[ -x \(qVdmHelper) && ! -L \(qVdmHelper) ]]; then
                    /usr/bin/codesign --force --sign \(qSHA) --keychain \(qKeychain) \(qVdmHelper) || rollback
                fi
                if [[ -x \(qEfiHelper) && ! -L \(qEfiHelper) ]]; then
                    /usr/bin/codesign --force --sign \(qSHA) --keychain \(qKeychain) \(qEfiHelper) || rollback
                fi
                /usr/bin/codesign --force --sign \(qSHA) --keychain \(qKeychain) --requirements \(qReqArg) \(qCurrent) || rollback
                /usr/bin/codesign --verify --deep --strict \(qCurrent) || rollback
            """
        } else {
            postCopyBlock = """
                if [[ ! -L \(qCurrent) ]]; then
                    /usr/bin/xattr -dr com.apple.quarantine \(qCurrent) 2>/dev/null || true
                fi
                if ! /usr/bin/codesign -d \(qCurrent) >/dev/null 2>&1; then
                    for res_item in \(qMacdeploy) \(qRecovery) \(qSysprep) \(qVdmHelper) \(qEfiHelper); do
                        if [[ -f "$res_item" && ! -L "$res_item" ]]; then
                            /bin/chmod +x "$res_item" || rollback
                        fi
                    done
                else
                    /usr/bin/codesign --verify --deep --strict \(qCurrent) || rollback
                fi
            """
        }

        return """
        #!/bin/zsh -f
        set -e
        if [[ -L \(qCurrent) || -L \(qNew) ]]; then
            echo "ERROR: Refusing to swap symlinked application bundle." >&2
            exit 1
        fi
        /bin/rm -rf \(qBackup)
        /bin/mv \(qCurrent) \(qBackup)
        rollback() {
            /bin/rm -rf \(qCurrent) 2>/dev/null || true
            /bin/mv \(qBackup) \(qCurrent)
            exit 1
        }
        if /usr/bin/ditto \(qNew) \(qCurrent); then
        \(postCopyBlock)
            /bin/rm -rf \(qBackup)
        else
            rollback
        fi
        """
    }

    private nonisolated static func scheduleAtomicReplaceAndRelaunch(
        newAppURL: URL,
        stagingDir: URL,
        benchResignCertSHA1: String? = nil
    ) throws {
        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
        guard newAppURL.standardizedFileURL != currentAppURL else {
            throw NSError(domain: "YesRestoreBackup.Updater", code: 1007, userInfo: [
                NSLocalizedDescriptionKey: "Selected update bundle is the currently running application."
            ])
        }

        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stagingDir.path)

        let parentDir = currentAppURL.deletingLastPathComponent()
        let needsBenchResign = benchResignCertSHA1.map { BenchCodeSigningService.isValidCertSHA1($0) } ?? false
        let needsAdmin = needsBenchResign || !FileManager.default.isWritableFile(atPath: parentDir.path)
        let currentPID = ProcessInfo.processInfo.processIdentifier

        let swapScriptURL = stagingDir.appendingPathComponent("swap_bundle.sh")
        let updaterScriptURL = stagingDir.appendingPathComponent("apply_update.sh")
        let qCurrent = CommandExecutionService.shellQuote(currentAppURL.path)
        let qStaging = CommandExecutionService.shellQuote(stagingDir.path)

        let swapScriptBody = buildSwapScriptBody(
            currentAppPath: currentAppURL.path,
            newAppPath: newAppURL.path,
            benchResignCertSHA1: benchResignCertSHA1
        )
        try swapScriptBody.write(to: swapScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: swapScriptURL.path)

        let qSwapScript = CommandExecutionService.shellQuote(swapScriptURL.path)
        let scriptBody: String
        if needsAdmin {
            let appleScriptCmd = "do shell script \(CommandExecutionService.appleScriptStringLiteral(qSwapScript)) with administrator privileges"
            let qAppleScript = CommandExecutionService.shellQuote(appleScriptCmd)
            scriptBody = """
            #!/bin/zsh -f
            cleanup() { /bin/rm -rf \(qStaging) >/dev/null 2>&1 || true; }
            trap cleanup EXIT
            while /bin/kill -0 \(currentPID) 2>/dev/null; do /bin/sleep 0.25; done
            if ! /usr/bin/osascript -e \(qAppleScript); then
                /usr/bin/logger -t YesRestoreBackup "App update admin authorization failed or was cancelled."
            fi
            /usr/bin/open \(qCurrent)
            """
        } else {
            scriptBody = """
            #!/bin/zsh -f
            cleanup() { /bin/rm -rf \(qStaging) >/dev/null 2>&1 || true; }
            trap cleanup EXIT
            while /bin/kill -0 \(currentPID) 2>/dev/null; do /bin/sleep 0.25; done
            if ! \(qSwapScript); then
                /usr/bin/logger -t YesRestoreBackup "App update swap script failed; relaunching existing bundle."
            fi
            /usr/bin/open \(qCurrent)
            """
        }

        try scriptBody.write(to: updaterScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: updaterScriptURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/zsh")
        launcher.arguments = ["-f", "-c", "/usr/bin/nohup \(CommandExecutionService.shellQuote(updaterScriptURL.path)) >/dev/null 2>&1 &"]
        launcher.standardInput = FileHandle.nullDevice
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
    }
}
