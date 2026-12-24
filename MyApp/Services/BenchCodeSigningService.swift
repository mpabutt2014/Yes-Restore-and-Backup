//
//  BenchCodeSigningService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import CryptoKit
import Foundation
import Security

// MARK: - Models

nonisolated enum AppSignatureKind: String, Equatable, Sendable {
    case persistentBenchSigner = "Persistent Bench Signer"
    case developerIDOrTrustedCert = "Trusted Certificate"
    case adHoc = "Ad-Hoc (Resets on Update)"
    case unsigned = "Unsigned"
}

nonisolated struct BenchSigningStatus: Equatable, Sendable {
    let signatureKind: AppSignatureKind
    let authorityName: String?
    let designatedRequirement: String?
    let benchCertificateInstalled: Bool
    let benchCertificateSHA1: String?
    let isSIPEnabled: Bool
    let isRunningFromAppBundle: Bool
    let isBundleOnReadOnlyVolume: Bool
    let bundlePath: String

    /// True when macOS TCC binds Full Disk Access to a stable certificate identity
    /// instead of a per-build ad-hoc CDHash.
    var isFDAUpdateProof: Bool {
        switch signatureKind {
        case .persistentBenchSigner, .developerIDOrTrustedCert:
            return true
        case .adHoc, .unsigned:
            return false
        }
    }

    /// Best designated requirement available for MDM PPPC profile generation.
    var effectivePPPCRequirement: String {
        if let sha1 = benchCertificateSHA1, BenchCodeSigningService.isValidCertSHA1(sha1) {
            return BenchCodeSigningService.designatedRequirement(forCertSHA1: sha1)
        }
        if let dr = designatedRequirement, !dr.isEmpty {
            return dr
        }
        return BenchCodeSigningService.fallbackCommonNameRequirement
    }
}

nonisolated struct BenchFDASetupResult: Equatable, Sendable {
    let success: Bool
    let message: String
    let upgradedFromAdHoc: Bool
    let directTCCGrantApplied: Bool
    let certificateSHA1: String?
    let requiresRelaunch: Bool
}

// MARK: - Service

/// Manages a free, persistent, machine-local Code Signing identity in `/Library/Keychains/System.keychain`
/// so Full Disk Access (TCC `kTCCServiceSystemPolicyAllFiles`) survives every future in-app update
/// without requiring an Apple Developer ID or shared `.p12` secret.
///
/// How it works:
/// 1. One-time Mac admin password creates & trusts a 10-year `"Yes Restore & Backup Bench Signer"`
///    Code Signing certificate in `/Library/Keychains/System.keychain` (ACL restricted to `/usr/bin/codesign`).
/// 2. Signs `Yes Restore & Backup.app` with a stable Designated Requirement pinned to this Mac's exact
///    certificate SHA-1 (`identifier "com.muzammal.yes-restore-backup" and certificate leaf = H"<SHA1>"`).
/// 3. Automatically clears stale/broken old FDA entries via `tccutil reset SystemPolicyAllFiles`.
/// 4. On every future in-app update, `AppUpdateService` automatically re-signs the newly downloaded `.app`
///    with the same certificate SHA-1 before atomic swap & relaunch — preserving FDA permanently.
nonisolated enum BenchCodeSigningService {
    static let certificateCommonName = "Yes Restore & Backup Bench Signer"
    static let certificateOrganization = "Yes Restore & Backup Local Bench"
    static let bundleIdentifier = "com.muzammal.yes-restore-backup"
    static let systemKeychainPath = "/Library/Keychains/System.keychain"

    static var fallbackCommonNameRequirement: String {
        "identifier \"\(bundleIdentifier)\" and certificate leaf[subject.CN] = \"\(certificateCommonName)\""
    }

    /// Builds a strict, CDHash-free Designated Requirement pinned to the bench certificate's SHA-1 fingerprint.
    static func designatedRequirement(forCertSHA1 sha1: String) -> String {
        let normalized = sha1.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return "identifier \"\(bundleIdentifier)\" and certificate leaf = H\"\(normalized)\""
    }

    static func isValidCertSHA1(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 40 else { return false }
        return trimmed.allSatisfy { $0.isHexDigit }
    }

    // MARK: - Inspection

    /// Inspects the running app bundle's code signature (including `codesign --verify --deep --strict`
    /// and cryptographic leaf SHA-1 match against `System.keychain`), Bench Signer state, and SIP status.
    static func evaluateStatus(bundleURL: URL = Bundle.main.bundleURL) -> BenchSigningStatus {
        let standardizedURL = bundleURL.standardizedFileURL
        let bundlePath = standardizedURL.path
        let isAppBundle = standardizedURL.pathExtension.lowercased() == "app"
        let isReadOnly = isVolumeReadOnly(at: standardizedURL)
        let installedSHA1 = installedBenchCertificateSHA1()

        let (sigKind, authority): (AppSignatureKind, String?)
        let designatedReq: String?
        if isAppBundle {
            let verifyResult = runSync("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", bundlePath])
            let details = runSync("/usr/bin/codesign", arguments: ["-dvv", bundlePath])
            if verifyResult.exitCode == 0 {
                let leafSHA1 = extractLeafCertificateSHA1(forBundleAt: standardizedURL)
                (sigKind, authority) = parseCodesignDetails(
                    details.output,
                    exitCode: details.exitCode,
                    bundleLeafCertSHA1: leafSHA1,
                    expectedBenchCertSHA1: installedSHA1 ?? ""
                )
            } else {
                let lowerDetails = details.output.lowercased()
                if details.exitCode != 0 && (lowerDetails.contains("code object is not signed") || lowerDetails.contains("not signed at all")) {
                    (sigKind, authority) = (.unsigned, nil)
                } else {
                    // Signed but failed strict/deep verification — treat as non-FDA-proof ad-hoc/invalid
                    (sigKind, authority) = (.adHoc, nil)
                }
            }
            let reqResult = runSync("/usr/bin/codesign", arguments: ["-d", "-r", "-", bundlePath])
            designatedReq = parseDesignatedRequirement(reqResult.output)
        } else {
            (sigKind, authority) = (.unsigned, nil)
            designatedReq = nil
        }

        let sipResult = runSync("/usr/bin/csrutil", arguments: ["status"])
        let sipEnabled = parseSIPStatus(sipResult.output)

        return BenchSigningStatus(
            signatureKind: sigKind,
            authorityName: authority,
            designatedRequirement: designatedReq,
            benchCertificateInstalled: installedSHA1 != nil,
            benchCertificateSHA1: installedSHA1,
            isSIPEnabled: sipEnabled,
            isRunningFromAppBundle: isAppBundle,
            isBundleOnReadOnlyVolume: isReadOnly,
            bundlePath: bundlePath
        )
    }

    /// Extracts the uppercase 40-char hex SHA-1 fingerprint of the bundle's leaf code-signing certificate.
    static func extractLeafCertificateSHA1(forBundleAt bundleURL: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else {
            return nil
        }
        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any],
              let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certs.first else {
            return nil
        }
        let der = SecCertificateCopyData(leaf) as Data
        let digest = Insecure.SHA1.hash(data: der)
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    /// Returns the 40-character uppercase hex SHA-1 hash of the installed, valid `"Yes Restore & Backup Bench Signer"`
    /// code-signing identity in `/Library/Keychains/System.keychain` (nil if absent or missing private key).
    static func installedBenchCertificateSHA1() -> String? {
        let identityScan = runSync(
            "/usr/bin/security",
            arguments: ["find-identity", "-v", "-p", "codesigning", systemKeychainPath]
        )
        if let sha1 = parseCodeSigningIdentitySHA1(identityScan.output, commonName: certificateCommonName) {
            return sha1
        }
        return nil
    }

    // MARK: - Pure Parsers (Unit-Testable)

    static func parseCodesignDetails(
        _ output: String,
        exitCode: Int32 = 0,
        bundleLeafCertSHA1: String? = nil,
        expectedBenchCertSHA1: String? = nil
    ) -> (kind: AppSignatureKind, authority: String?) {
        let lower = output.lowercased()
        if exitCode != 0 && (lower.contains("code object is not signed") || lower.contains("not signed at all")) {
            return (.unsigned, nil)
        }

        var authorities: [String] = []
        var isAdHoc = false

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("Signature=") {
                let value = String(line.dropFirst("Signature=".count)).trimmingCharacters(in: .whitespaces)
                if value.lowercased() == "adhoc" {
                    isAdHoc = true
                }
            } else if line.hasPrefix("Authority=") {
                let value = String(line.dropFirst("Authority=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty {
                    authorities.append(value)
                }
            }
        }

        if let leafAuthority = authorities.first {
            if leafAuthority == certificateCommonName {
                // When expectedBenchCertSHA1 is provided (runtime verification), require an exact leaf SHA-1 match
                // so a forged certificate with the same Common Name cannot impersonate the local Bench Signer.
                if let expectedSHA1 = expectedBenchCertSHA1 {
                    guard isValidCertSHA1(expectedSHA1),
                          let actualSHA1 = bundleLeafCertSHA1,
                          isValidCertSHA1(actualSHA1),
                          actualSHA1.caseInsensitiveCompare(expectedSHA1) == .orderedSame else {
                        return (.adHoc, leafAuthority)
                    }
                }
                return (.persistentBenchSigner, leafAuthority)
            }
            return (.developerIDOrTrustedCert, leafAuthority)
        }
        if isAdHoc {
            return (.adHoc, nil)
        }
        return exitCode == 0 ? (.adHoc, nil) : (.unsigned, nil)
    }

    static func parseDesignatedRequirement(_ output: String) -> String? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = line.range(of: "designated =>") {
                let expr = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !expr.isEmpty {
                    return expr
                }
            }
        }
        return nil
    }

    /// Parses `security find-identity -v -p codesigning` output for a matching common name.
    static func parseCodeSigningIdentitySHA1(_ output: String, commonName: String = certificateCommonName) -> String? {
        let quotedName = "\"\(commonName)\""
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.contains(quotedName) else { continue }
            guard !line.contains("CSSMERR_") else { continue }
            // Format: `1) 0123456789ABCDEF... "Yes Restore & Backup Bench Signer"`
            for token in line.split(whereSeparator: { $0.isWhitespace }) {
                let candidate = String(token)
                if isValidCertSHA1(candidate) {
                    return candidate.uppercased()
                }
            }
        }
        return nil
    }

    /// Parses `security find-certificate -Z` output for the `SHA-1 hash:` line.
    static func parseCertificateSHA1(_ output: String) -> String? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("SHA-1 hash:") {
                let hash = String(line.dropFirst("SHA-1 hash:".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                if isValidCertSHA1(hash) {
                    return hash
                }
            }
        }
        return nil
    }

    static func parseSIPStatus(_ output: String) -> Bool {
        let lower = output.lowercased()
        if lower.contains("status: disabled") {
            return false
        }
        // Treat enabled, custom/unknown, or empty output as SIP enabled (safe default).
        return true
    }

    // MARK: - One-Click Permanent FDA Setup

    /// Prompts-free (takes already-validated `adminPassword`) elevated setup that:
    /// 1. Creates or reuses `"Yes Restore & Backup Bench Signer"` in `/Library/Keychains/System.keychain`.
    /// 2. Re-signs `bundleURL` (plus bundled C helpers) with a CDHash-free Designated Requirement.
    /// 3. Clears any stale/broken FDA entry via `tccutil reset SystemPolicyAllFiles`.
    /// 4. If Zero-Prompt runner is already installed, upgrades it in place to support passwordless update re-signing.
    /// 5. Guides the admin to enable Full Disk Access once in System Settings or deploy an MDM PPPC `.mobileconfig` profile.
    static func setupPermanentFDA(
        adminPassword: String,
        bundleURL: URL = Bundle.main.bundleURL
    ) async -> BenchFDASetupResult {
        let standardizedURL = bundleURL.standardizedFileURL
        guard standardizedURL.pathExtension.lowercased() == "app" else {
            return BenchFDASetupResult(
                success: false,
                message: "Permanent Full Disk Access signing requires running from the packaged Yes Restore & Backup.app bundle.",
                upgradedFromAdHoc: false,
                directTCCGrantApplied: false,
                certificateSHA1: nil,
                requiresRelaunch: false
            )
        }
        if isVolumeReadOnly(at: standardizedURL) {
            return BenchFDASetupResult(
                success: false,
                message: "Yes Restore & Backup.app is running from a read-only disk image. Copy it to /Applications first, open it from /Applications, and retry.",
                upgradedFromAdHoc: false,
                directTCCGrantApplied: false,
                certificateSHA1: nil,
                requiresRelaunch: false
            )
        }

        let beforeStatus = evaluateStatus(bundleURL: standardizedURL)
        let wasAdHoc = !beforeStatus.isFDAUpdateProof

        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let tempDir = fm.temporaryDirectory.appendingPathComponent(
                "YesRestoreBenchSign-\(UUID().uuidString)",
                isDirectory: true
            )
            defer { try? fm.removeItem(at: tempDir) }

            let opensslCfgURL = tempDir.appendingPathComponent("openssl.cnf")
            let setupScriptURL = tempDir.appendingPathComponent("setup_permanent_fda.sh")
            let upgradeRunnerURL = tempDir.appendingPathComponent("runner_upgrade.sh")
            let p12Password = randomHexToken(byteCount: 24)
            let shouldUpgradeExistingRunner = fm.fileExists(atPath: ZeroPromptAuthService.runnerPath)

            do {
                try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)

                try generateOpenSSLConfig().write(to: opensslCfgURL, atomically: true, encoding: .utf8)
                if shouldUpgradeExistingRunner {
                    try ZeroPromptAuthService.runnerScriptContent().write(
                        to: upgradeRunnerURL,
                        atomically: true,
                        encoding: .utf8
                    )
                }

                let scriptBody = generateSetupScriptBody(
                    appBundlePath: standardizedURL.path,
                    tempDirPath: tempDir.path,
                    openSSLConfigPath: opensslCfgURL.path,
                    p12Password: p12Password,
                    upgradeRunnerSourcePath: shouldUpgradeExistingRunner ? upgradeRunnerURL.path : nil
                )
                try scriptBody.write(to: setupScriptURL, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: setupScriptURL.path)
            } catch {
                return BenchFDASetupResult(
                    success: false,
                    message: "Failed to stage Local Bench Signer setup: \(error.localizedDescription)",
                    upgradedFromAdHoc: false,
                    directTCCGrantApplied: false,
                    certificateSHA1: nil,
                    requiresRelaunch: false
                )
            }

            let res = runSudoWithPassword(password: adminPassword, scriptPath: setupScriptURL.path)
            guard res.exitCode == 0 else {
                let errText = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
                return BenchFDASetupResult(
                    success: false,
                    message: errText.isEmpty
                        ? "Local Bench Signer setup failed (exit code \(res.exitCode))."
                        : errText,
                    upgradedFromAdHoc: false,
                    directTCCGrantApplied: false,
                    certificateSHA1: nil,
                    requiresRelaunch: false
                )
            }

            var resolvedSHA1: String?
            for line in res.output.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("YES_BENCH_CERT_SHA1=") {
                    let sha = String(trimmed.dropFirst("YES_BENCH_CERT_SHA1=".count)).uppercased()
                    if isValidCertSHA1(sha) { resolvedSHA1 = sha }
                }
            }

            let msg: String
            if wasAdHoc {
                msg = "Local Bench Signer installed, app signed permanently, and old stale FDA entry cleared! Enable 'Yes Restore & Backup.app' once in System Settings -> Privacy & Security -> Full Disk Access (or deploy the MDM PPPC profile) and relaunch — future updates will keep FDA automatically."
            } else {
                msg = "App re-signed with Local Bench Signer and stale FDA entry cleared. Enable 'Yes Restore & Backup.app' once in System Settings -> Privacy & Security -> Full Disk Access (or deploy the MDM PPPC profile) — future updates will keep FDA automatically."
            }

            return BenchFDASetupResult(
                success: true,
                message: msg,
                upgradedFromAdHoc: wasAdHoc,
                directTCCGrantApplied: false,
                certificateSHA1: resolvedSHA1 ?? installedBenchCertificateSHA1(),
                requiresRelaunch: wasAdHoc
            )
        }.value
    }

    // MARK: - OpenSSL Config, Setup Script & MDM PPPC Profile Builders

    static func generateOpenSSLConfig() -> String {
        """
        [ req ]
        default_bits       = 2048
        distinguished_name = req_distinguished_name
        x509_extensions    = v3_codesign
        prompt             = no

        [ req_distinguished_name ]
        CN = \(certificateCommonName)
        O  = \(certificateOrganization)

        [ v3_codesign ]
        basicConstraints       = critical, CA:FALSE
        keyUsage               = critical, digitalSignature
        extendedKeyUsage       = critical, codeSigning
        subjectKeyIdentifier   = hash
        authorityKeyIdentifier = keyid:always
        """ + "\n"
    }

    static func generateSetupScriptBody(
        appBundlePath: String,
        tempDirPath: String,
        openSSLConfigPath: String,
        p12Password: String,
        upgradeRunnerSourcePath: String?
    ) -> String {
        let qApp = shellQuote(appBundlePath)
        let qTemp = shellQuote(tempDirPath)
        let qCfg = shellQuote(openSSLConfigPath)
        let qP12Pass = shellQuote(p12Password)
        let qCN = shellQuote(certificateCommonName)
        let qBundleID = shellQuote(bundleIdentifier)
        let qKeychain = shellQuote(systemKeychainPath)
        let qRunnerDest = shellQuote(ZeroPromptAuthService.runnerPath)

        let runnerUpgradeBlock: String
        if let src = upgradeRunnerSourcePath {
            let qSrc = shellQuote(src)
            runnerUpgradeBlock = """
            if [[ -f \(qRunnerDest) ]]; then
                /usr/bin/install -o root -g wheel -m 0755 \(qSrc) \(qRunnerDest)
            fi
            """
        } else {
            runnerUpgradeBlock = ""
        }

        return """
        #!/bin/zsh -f
        set -euo pipefail
        export PATH="/usr/sbin:/usr/bin:/sbin:/bin"

        APP_PATH=\(qApp)
        WORK_DIR=\(qTemp)
        OPENSSL_CFG=\(qCfg)
        P12_PASS=\(qP12Pass)
        CERT_CN=\(qCN)
        BUNDLE_ID=\(qBundleID)
        SYS_KC=\(qKeychain)

        PASS_FILE="$WORK_DIR/p12.pass"
        IMPORT_CMD_FILE="$WORK_DIR/security_import.cmd"
        KEY_PEM="$WORK_DIR/bench.key"
        CERT_PEM="$WORK_DIR/bench.crt"
        SIGNER_P12="$WORK_DIR/bench.p12"

        cleanup_secrets() {
            /bin/rm -f "$PASS_FILE" "$IMPORT_CMD_FILE" "$KEY_PEM" "$SIGNER_P12" 2>/dev/null || true
        }
        trap cleanup_secrets EXIT

        find_existing_sha1() {
            /usr/bin/security find-identity -v -p codesigning "$SYS_KC" 2>/dev/null \\
                | /usr/bin/grep -F "\\"$CERT_CN\\"" \\
                | /usr/bin/grep -v "CSSMERR_" \\
                | /usr/bin/awk '{ for (i=1; i<=NF; i++) if ($i ~ /^[0-9A-Fa-f]{40}$/) { print toupper($i); exit } }' || true
        }

        CERT_SHA1="$(find_existing_sha1)"

        if [[ -z "$CERT_SHA1" ]]; then
            (
                umask 077
                printf '%s\\n' "$P12_PASS" > "$PASS_FILE"
                printf 'import "%s" -k "%s" -f pkcs12 -P "%s" -T /usr/bin/codesign\\n' "$SIGNER_P12" "$SYS_KC" "$P12_PASS" > "$IMPORT_CMD_FILE"
            )
            /bin/chmod 600 "$PASS_FILE" "$IMPORT_CMD_FILE"

            /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes \\
                -keyout "$KEY_PEM" -out "$CERT_PEM" \\
                -days 3650 -config "$OPENSSL_CFG" -sha256 >/dev/null 2>&1

            /usr/bin/openssl pkcs12 -export \\
                -inkey "$KEY_PEM" -in "$CERT_PEM" \\
                -out "$SIGNER_P12" -passout "file:$PASS_FILE" >/dev/null 2>&1

            # Import via stdin interactive mode so passphrase never appears in argv/ps; restrict ACL strictly to /usr/bin/codesign.
            /usr/bin/security -i < "$IMPORT_CMD_FILE" >/dev/null
            cleanup_secrets

            /usr/bin/security add-trusted-cert \\
                -d -r trustRoot -p codeSign \\
                -k "$SYS_KC" "$CERT_PEM"

            /bin/sleep 0.4
            CERT_SHA1="$(find_existing_sha1)"
            if [[ -z "$CERT_SHA1" ]]; then
                CERT_SHA1="$(/usr/bin/security find-certificate -c "$CERT_CN" -Z "$SYS_KC" 2>/dev/null \\
                    | /usr/bin/awk '/^SHA-1 hash:/ { print toupper($3); exit }' || true)"
            fi
        fi

        if [[ -z "$CERT_SHA1" || ! "$CERT_SHA1" =~ ^[0-9A-Fa-f]{40}$ ]]; then
            echo "ERROR: Could not locate or verify Local Bench Signer certificate SHA-1 in System.keychain." >&2
            exit 1
        fi

        # Clear quarantine / Finder xattrs and seal +x script permissions before signing
        if [[ ! -L "$APP_PATH" ]]; then
            /usr/bin/xattr -cr "$APP_PATH" 2>/dev/null || true
        fi
        for script_file in \\
            "$APP_PATH/Contents/Resources/macdeploy.sh" \\
            "$APP_PATH/Contents/Resources/recovery_restore.sh" \\
            "$APP_PATH/Contents/Resources/sysprep.sh" \\
            "$APP_PATH/Contents/Resources/yes-vdm-helper" \\
            "$APP_PATH/Contents/Resources/yes-apfs-efi-embed"; do
            if [[ -f "$script_file" && ! -L "$script_file" ]]; then
                /bin/chmod 755 "$script_file" 2>/dev/null || true
            fi
        done

        # Sign nested Mach-O helpers first
        for helper in \\
            "$APP_PATH/Contents/Resources/yes-vdm-helper" \\
            "$APP_PATH/Contents/Resources/yes-apfs-efi-embed"; do
            if [[ -x "$helper" && ! -L "$helper" ]]; then
                /usr/bin/codesign --force --sign "$CERT_SHA1" --keychain "$SYS_KC" "$helper"
            fi
        done

        DESIGNATED_REQ="identifier \\"$BUNDLE_ID\\" and certificate leaf = H\\"$CERT_SHA1\\""
        /usr/bin/codesign --force --sign "$CERT_SHA1" --keychain "$SYS_KC" \\
            --requirements "=designated => $DESIGNATED_REQ" \\
            "$APP_PATH"

        /usr/bin/codesign --verify --deep --strict "$APP_PATH"

        # Upgrade existing Zero-Prompt runner (if present) so future Auto-Updates re-sign with zero prompts
        \(runnerUpgradeBlock)

        # Automatically clear any stale/broken FDA entries from older ad-hoc builds.
        # Full Disk Access must be granted via System Settings -> Privacy & Security -> Full Disk Access
        # or deployed via an Apple MDM PPPC (.mobileconfig) profile (never mutate TCC.db directly).
        /usr/bin/tccutil reset SystemPolicyAllFiles "$BUNDLE_ID" >/dev/null 2>&1 || true

        echo "YES_BENCH_CERT_SHA1=$CERT_SHA1"
        echo "YES_PERMANENT_FDA_SETUP_OK"
        """
    }

    /// Generates an Apple MDM Privacy Preferences Policy Control (`.mobileconfig`) profile granting
    /// Full Disk Access (`SystemPolicyAllFiles`) and Removable Volumes (`SystemPolicyRemovableVolumes`)
    /// for supervised fleet Macs (Jamf, Kandji, Mosyle, Apple Business Manager).
    static func generatePPPCMobileConfig(
        designatedRequirement: String,
        organizationName: String = "Yes Restore & Backup Workshop",
        topLevelUUID: String = UUID().uuidString.uppercased(),
        pppcPayloadUUID: String = UUID().uuidString.uppercased()
    ) -> String {
        let escapedOrg = xmlEscape(organizationName)
        let escapedReq = xmlEscape(designatedRequirement)
        let escapedBundleID = xmlEscape(bundleIdentifier)

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>PayloadContent</key>
            <array>
                <dict>
                    <key>PayloadDescription</key>
                    <string>Grants Full Disk Access and Removable Volumes access to Yes Restore &amp; Backup across updates.</string>
                    <key>PayloadDisplayName</key>
                    <string>Yes Restore &amp; Backup — Full Disk Access (PPPC)</string>
                    <key>PayloadIdentifier</key>
                    <string>\(escapedBundleID).pppc.\(pppcPayloadUUID)</string>
                    <key>PayloadOrganization</key>
                    <string>\(escapedOrg)</string>
                    <key>PayloadType</key>
                    <string>com.apple.TCC.configuration-profile-policy</string>
                    <key>PayloadUUID</key>
                    <string>\(pppcPayloadUUID)</string>
                    <key>PayloadVersion</key>
                    <integer>1</integer>
                    <key>Services</key>
                    <dict>
                        <key>SystemPolicyAllFiles</key>
                        <array>
                            <dict>
                                <key>Allowed</key>
                                <true/>
                                <key>CodeRequirement</key>
                                <string>\(escapedReq)</string>
                                <key>Comment</key>
                                <string>Required for Target Disk Mode asr restores, APFS/EFI boot repairs, and backup imaging.</string>
                                <key>Identifier</key>
                                <string>\(escapedBundleID)</string>
                                <key>IdentifierType</key>
                                <string>bundleID</string>
                                <key>StaticCode</key>
                                <false/>
                            </dict>
                        </array>
                        <key>SystemPolicyRemovableVolumes</key>
                        <array>
                            <dict>
                                <key>Allowed</key>
                                <true/>
                                <key>CodeRequirement</key>
                                <string>\(escapedReq)</string>
                                <key>Comment</key>
                                <string>Allows scanning external imaging SSDs and Target Disk Mode volumes.</string>
                                <key>Identifier</key>
                                <string>\(escapedBundleID)</string>
                                <key>IdentifierType</key>
                                <string>bundleID</string>
                                <key>StaticCode</key>
                                <false/>
                            </dict>
                        </array>
                    </dict>
                </dict>
            </array>
            <key>PayloadDescription</key>
            <string>Zero-touch Full Disk Access configuration profile for Yes Restore &amp; Backup bench Macs.</string>
            <key>PayloadDisplayName</key>
            <string>Yes Restore &amp; Backup — Permanent Full Disk Access</string>
            <key>PayloadIdentifier</key>
            <string>\(escapedBundleID).profile.\(topLevelUUID)</string>
            <key>PayloadOrganization</key>
            <string>\(escapedOrg)</string>
            <key>PayloadScope</key>
            <string>System</string>
            <key>PayloadType</key>
            <string>Configuration</string>
            <key>PayloadUUID</key>
            <string>\(topLevelUUID)</string>
            <key>PayloadVersion</key>
            <integer>1</integer>
        </dict>
        </plist>
        """ + "\n"
    }

    // MARK: - Private Helpers

    private static func xmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func randomHexToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            let uuidEntropy = Array((UUID().uuidString + UUID().uuidString).utf8)
            for i in 0..<byteCount {
                bytes[i] = UInt8.random(in: 0...255, using: &rng) ^ uuidEntropy[i % uuidEntropy.count]
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func isVolumeReadOnly(at url: URL) -> Bool {
        if let values = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           let ro = values.volumeIsReadOnly {
            return ro
        }
        return false
    }

    private static func runSync(_ executable: String, arguments: [String]) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            try? pipe.fileHandleForWriting.close()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            try? pipe.fileHandleForReading.close()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (1, error.localizedDescription)
        }
    }

    private static func runSudoWithPassword(password: String, scriptPath: String) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-k", "-S", "-p", "", "--", "/bin/zsh", "-f", scriptPath]
        let inPipe = Pipe()
        let outPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = outPipe
        do {
            try process.run()
            if let data = (password + "\n").data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
            try? inPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForWriting.close()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            try? outPipe.fileHandleForReading.close()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            try? inPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForWriting.close()
            return (1, error.localizedDescription)
        }
    }
}
