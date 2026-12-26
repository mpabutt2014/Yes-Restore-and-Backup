//
//  OfflineUserHashGenerator.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//
//  Generates native Apple OpenDirectory `SALTED-SHA512-PBKDF2` ShadowHashData
//  binary plists using CommonCrypto (zero third-party dependencies) so local
//  macOS accounts can be provisioned offline on Target Disk Mode drives without
//  ever passing plaintext passwords on the command line or writing plaintext
//  secrets to logs or disk.
//

import CommonCrypto
import Foundation
import Security

nonisolated enum TargetUserConflictPolicy: String, CaseIterable, Identifiable, Sendable {
    case skipIfExists = "skip"
    case resetPasswordAndEnsureAdmin = "reset-password"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .skipIfExists:
            return "Skip Safely (Keep Existing Account)"
        case .resetPasswordAndEnsureAdmin:
            return "Reset Password & Make Admin (Keep Files)"
        }
    }

    var shortLabel: String {
        switch self {
        case .skipIfExists:
            return "Skip if Exists"
        case .resetPasswordAndEnsureAdmin:
            return "Reset Password & Make Admin"
        }
    }

    var descriptionText: String {
        switch self {
        case .skipIfExists:
            return "If this username already exists on the drive, stop safely without changing its password or files."
        case .resetPasswordAndEnsureAdmin:
            return "If this username already exists, update its password to the one above and grant Admin — all existing user files stay untouched."
        }
    }
}

nonisolated struct TargetUserProvisioningConfig: Equatable, Sendable {
    var username: String = "admin"
    var fullName: String = "Admin"
    var password: String = "hello"
    var isAdmin: Bool = true
    var skipSetupAssistant: Bool = true
    var hideFromLoginWindow: Bool = false
    var conflictPolicy: TargetUserConflictPolicy = .skipIfExists
    var autoEject: Bool = true

    static let defaultPreset = TargetUserProvisioningConfig()

    var normalizedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var normalizedFullName: String {
        let trimmed = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let u = normalizedUsername
        return u.isEmpty ? "Admin" : u.prefix(1).uppercased() + u.dropFirst()
    }
}

nonisolated enum OfflineUserHashError: LocalizedError, Sendable {
    case invalidUsername(String)
    case invalidFullName(String)
    case invalidPassword(String)
    case randomGenerationFailed(OSStatus)
    case pbkdf2DerivationFailed(Int32)
    case plistSerializationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidUsername(let reason): return reason
        case .invalidFullName(let reason): return reason
        case .invalidPassword(let reason): return reason
        case .randomGenerationFailed(let status):
            return "Cryptographic salt generation failed (SecRandomCopyBytes status \(status))."
        case .pbkdf2DerivationFailed(let status):
            return "PBKDF2-SHA512 key derivation failed (CommonCrypto status \(status))."
        case .plistSerializationFailed(let detail):
            return "Failed to encode Apple ShadowHashData plist: \(detail)"
        }
    }
}

nonisolated enum OfflineUserHashGenerator {
    static let defaultIterations: Int = 100_000
    static let minIterations: Int = 50_000
    static let maxIterations: Int = 2_000_000
    static let saltByteCount: Int = 32
    static let entropyByteCount: Int = 128

    private static let reservedUsernames: Set<String> = [
        "root", "daemon", "nobody", "guest", "shared", "local",
        "system", "wheel", "staff", "operator", "bin", "sys",
        "uucp", "mail", "www", "sync", "halt", "shutdown"
    ]

    /// Validates a POSIX macOS short username. Returns `nil` when valid, or a user-friendly error message.
    static func validateUsername(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Username cannot be empty (default: admin)."
        }
        guard trimmed == trimmed.lowercased() else {
            return "Username must be lowercase letters, numbers, '.', '_', or '-' (e.g. admin)."
        }
        guard trimmed.count <= 31 else {
            return "Username must be 31 characters or fewer."
        }
        guard let first = trimmed.first, first.isASCII && first.isLowercase else {
            return "Username must start with a lowercase letter (a–z)."
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
        if trimmed.unicodeScalars.contains(where: { !allowed.contains($0) }) {
            return "Username can only contain lowercase letters, numbers, '.', '_', and '-'."
        }
        if reservedUsernames.contains(trimmed) {
            return "'\(trimmed)' is a reserved macOS system name and cannot be used."
        }
        return nil
    }

    /// Validates the account display / full name. Returns `nil` when valid.
    static func validateFullName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Full Name cannot be empty (default: Admin)."
        }
        guard trimmed.count <= 128 else {
            return "Full Name must be 128 characters or fewer."
        }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return "Full Name cannot contain control characters."
        }
        return nil
    }

    /// Validates the account password. Returns `nil` when valid.
    static func validatePassword(_ raw: String) -> String? {
        guard !raw.isEmpty else {
            return "Password cannot be empty (default: hello)."
        }
        guard raw.utf8.count <= 256 else {
            return "Password must be 256 bytes or fewer."
        }
        if raw.utf8.contains(0) {
            return "Password cannot contain null characters."
        }
        return nil
    }

    /// Validates the full configuration before starting provisioning.
    static func validate(config: TargetUserProvisioningConfig) -> String? {
        if let err = validateUsername(config.normalizedUsername) { return err }
        if let err = validateFullName(config.normalizedFullName) { return err }
        if let err = validatePassword(config.password) { return err }
        return nil
    }

    /// Generates the inner Apple `SALTED-SHA512-PBKDF2` binary plist data stored inside
    /// a DSLocal user record's `ShadowHashData` array.
    static func generateInnerShadowHashData(
        password: String,
        iterations: Int = defaultIterations,
        saltOverride: Data? = nil
    ) throws -> Data {
        if let err = validatePassword(password) {
            throw OfflineUserHashError.invalidPassword(err)
        }
        let effectiveIterations = min(max(minIterations, iterations), maxIterations)
        guard let rounds = UInt32(exactly: effectiveIterations) else {
            throw OfflineUserHashError.pbkdf2DerivationFailed(Int32(kCCParamError))
        }

        let salt: Data
        if let saltOverride, !saltOverride.isEmpty {
            salt = saltOverride
        } else {
            var bytes = [UInt8](repeating: 0, count: saltByteCount)
            let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            guard status == errSecSuccess else {
                throw OfflineUserHashError.randomGenerationFailed(status)
            }
            salt = Data(bytes)
        }

        let passwordBytes = Array(password.utf8)
        let saltBytes = [UInt8](salt)
        var derivedKey = [UInt8](repeating: 0, count: entropyByteCount)

        let pbkdfStatus: Int32 = passwordBytes.withUnsafeBufferPointer { passPtr in
            saltBytes.withUnsafeBufferPointer { saltPtr in
                derivedKey.withUnsafeMutableBufferPointer { outPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passPtr.baseAddress.map { UnsafePointer<Int8>(OpaquePointer($0)) },
                        passPtr.count,
                        saltPtr.baseAddress,
                        saltPtr.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512),
                        rounds,
                        outPtr.baseAddress,
                        outPtr.count
                    )
                }
            }
        }

        guard pbkdfStatus == kCCSuccess else {
            throw OfflineUserHashError.pbkdf2DerivationFailed(pbkdfStatus)
        }

        let innerDict: [String: Any] = [
            "SALTED-SHA512-PBKDF2": [
                "entropy": Data(derivedKey),
                "iterations": effectiveIterations,
                "salt": salt
            ]
        ]

        do {
            return try PropertyListSerialization.data(
                fromPropertyList: innerDict,
                format: .binary,
                options: 0
            )
        } catch {
            throw OfflineUserHashError.plistSerializationFailed(error.localizedDescription)
        }
    }

    /// Generates the outer binary plist payload `{ "ShadowHashData": [ <inner binary plist> ] }`
    /// ready to be merged directly into an offline DSLocal user `.plist` via `PlistBuddy -c "Merge"`.
    static func generateShadowHashPayloadPlist(
        password: String,
        iterations: Int = defaultIterations,
        saltOverride: Data? = nil
    ) throws -> Data {
        let innerBlob = try generateInnerShadowHashData(
            password: password,
            iterations: iterations,
            saltOverride: saltOverride
        )
        let wrapper: [String: Any] = [
            "ShadowHashData": [innerBlob]
        ]
        do {
            return try PropertyListSerialization.data(
                fromPropertyList: wrapper,
                format: .binary,
                options: 0
            )
        } catch {
            throw OfflineUserHashError.plistSerializationFailed(error.localizedDescription)
        }
    }

    /// Writes the ephemeral `0600` ShadowHashData payload plist to a temporary file
    /// (owned by the current user, readable only by owner & root). Caller must remove it when done.
    static func writeTemporaryShadowHashPayload(password: String) throws -> URL {
        let payloadData = try generateShadowHashPayloadPlist(password: password)
        let fileName = "yesrb_shadowhash_\(UUID().uuidString).plist"
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(fileName)

        let fm = FileManager.default
        if fm.fileExists(atPath: tempURL.path) {
            try? fm.removeItem(at: tempURL)
        }

        guard fm.createFile(
            atPath: tempURL.path,
            contents: payloadData,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw OfflineUserHashError.plistSerializationFailed("Unable to create 0600 temporary payload file at \(tempURL.path).")
        }
        return tempURL
    }

    /// Verifies that a generated `ShadowHashData` wrapper payload matches `candidatePassword`
    /// by re-running PBKDF2-SHA512 with the stored salt & iteration count.
    static func verifyShadowHashPayload(_ payloadPlistData: Data, matchesPassword candidatePassword: String) -> Bool {
        guard
            let top = try? PropertyListSerialization.propertyList(from: payloadPlistData, format: nil) as? [String: Any],
            let array = top["ShadowHashData"] as? [Data],
            let innerData = array.first,
            let inner = try? PropertyListSerialization.propertyList(from: innerData, format: nil) as? [String: Any],
            let pbkdf = inner["SALTED-SHA512-PBKDF2"] as? [String: Any],
            let storedSalt = pbkdf["salt"] as? Data,
            let storedEntropy = pbkdf["entropy"] as? Data,
            let storedIterations = pbkdf["iterations"] as? Int,
            storedSalt.count == saltByteCount,
            storedEntropy.count == entropyByteCount,
            (minIterations...maxIterations).contains(storedIterations),
            UInt32(exactly: storedIterations) != nil
        else {
            return false
        }

        guard let recomputedInner = try? generateInnerShadowHashData(
            password: candidatePassword,
            iterations: storedIterations,
            saltOverride: storedSalt
        ),
              let recomputedDict = try? PropertyListSerialization.propertyList(from: recomputedInner, format: nil) as? [String: Any],
              let recomputedPBKDF = recomputedDict["SALTED-SHA512-PBKDF2"] as? [String: Any],
              let recomputedEntropy = recomputedPBKDF["entropy"] as? Data,
              storedEntropy.count == recomputedEntropy.count
        else {
            return false
        }

        var diff: UInt8 = 0
        for (lhs, rhs) in zip(storedEntropy, recomputedEntropy) {
            diff |= (lhs ^ rhs)
        }
        return diff == 0
    }
}
