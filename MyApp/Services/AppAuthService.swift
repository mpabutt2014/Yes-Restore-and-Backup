//
//  AppAuthService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import CommonCrypto
import CryptoKit
import Foundation
import Observation
import Security

nonisolated enum AppAuthCrypto {
    static let defaultIterations = 100_000
    static let minPBKDF2Iterations = 100_000
    static let maxPBKDF2Iterations = 2_000_000
    static let derivedKeyBytes = 64
    static let saltBytes = 32
    static let currentStoreSchemaVersion = 2
    static let currentRosterSchemaVersion = 2

    /// Canonical representation of `AppUserAccount` used exclusively for HMAC-SHA256 signing.
    /// Serializes `customPermissions` as a deterministically sorted `[String]` so Swift's
    /// per-process randomized `Set` iteration order never causes false tamper failures across
    /// app relaunches, while omitting `customPermissions` when `nil` to remain byte-for-byte
    /// compatible with legacy user store signatures.
    private struct CanonicalSignedUserAccount: Codable {
        let id: UUID
        let username: String
        let displayName: String
        let role: AppUserRole
        let isActive: Bool
        let mustChangePassword: Bool
        let passwordSaltBase64: String
        let passwordHashBase64: String
        let iterations: Int
        let createdAt: Date
        let lastLoginAt: Date?
        let customPermissions: [String]?

        init(_ user: AppUserAccount) {
            self.id = user.id
            self.username = user.username
            self.displayName = user.displayName
            self.role = user.role
            self.isActive = user.isActive
            self.mustChangePassword = user.mustChangePassword
            self.passwordSaltBase64 = user.passwordSaltBase64
            self.passwordHashBase64 = user.passwordHashBase64
            self.iterations = user.iterations
            self.createdAt = user.createdAt
            self.lastLoginAt = user.lastLoginAt
            self.customPermissions = user.customPermissions.map { perms in
                perms.map(\.rawValue).sorted()
            }
        }
    }

    private struct SignedStorePayloadV2: Codable {
        let schemaVersion: Int
        let users: [CanonicalSignedUserAccount]
        let failedLoginAttempts: Int?
        let lockoutUntil: Date?
        let inactivityLockMinutes: Int?
    }

    static func validateUsername(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 && trimmed.count <= 32 else {
            throw AppAuthError.invalidUsername("Username must be between 2 and 32 characters.")
        }
        guard trimmed.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
            throw AppAuthError.invalidUsername("Username may only contain letters, numbers, '.', '_', and '-'.")
        }
        return trimmed
    }

    static func validatePassword(_ password: String) throws {
        guard password.count >= 6 else {
            throw AppAuthError.weakPassword("Password must be at least 6 characters long.")
        }
        guard !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppAuthError.weakPassword("Password cannot be only whitespace.")
        }
    }

    static func isValidPBKDF2Iterations(_ iterations: Int) -> Bool {
        (minPBKDF2Iterations...maxPBKDF2Iterations).contains(iterations)
            && UInt32(exactly: iterations) != nil
    }

    static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status == errSecSuccess {
            return Data(bytes)
        }
        // Fallback CSPRNG via SystemRandomNumberGenerator
        var rng = SystemRandomNumberGenerator()
        for i in 0..<count {
            bytes[i] = UInt8.random(in: 0...255, using: &rng)
        }
        return Data(bytes)
    }

    static func derivePasswordHash(
        password: String,
        salt: Data,
        iterations: Int = defaultIterations
    ) -> Data? {
        guard !salt.isEmpty,
              (minPBKDF2Iterations...maxPBKDF2Iterations).contains(iterations),
              let rounds = UInt32(exactly: iterations) else {
            return nil
        }

        let passwordData = Data(password.utf8)
        var derived = Data(count: derivedKeyBytes)
        let status: Int32 = derived.withUnsafeMutableBytes { derivedBuf in
            salt.withUnsafeBytes { saltBuf in
                passwordData.withUnsafeBytes { pwBuf in
                    guard let pwPtr = pwBuf.bindMemory(to: Int8.self).baseAddress,
                          let saltPtr = saltBuf.bindMemory(to: UInt8.self).baseAddress,
                          let outPtr = derivedBuf.bindMemory(to: UInt8.self).baseAddress else {
                        return Int32(kCCParamError)
                    }
                    return CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pwPtr,
                        passwordData.count,
                        saltPtr,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512),
                        rounds,
                        outPtr,
                        derivedKeyBytes
                    )
                }
            }
        }
        return status == kCCSuccess ? derived : nil
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= (a ^ b)
        }
        return diff == 0
    }

    static func computeStoreHMAC(for users: [AppUserAccount], secret: Data) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let canonicalUsers = users.map(CanonicalSignedUserAccount.init)
        let payload = try encoder.encode(canonicalUsers)
        let key = SymmetricKey(data: secret)
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    static func computeStoreHMAC(
        schemaVersion: Int,
        users: [AppUserAccount],
        failedLoginAttempts: Int?,
        lockoutUntil: Date?,
        inactivityLockMinutes: Int?,
        secret: Data
    ) throws -> String {
        if schemaVersion <= 1 {
            return try computeStoreHMAC(for: users, secret: secret)
        }
        let signedPayload = SignedStorePayloadV2(
            schemaVersion: schemaVersion,
            users: users.map(CanonicalSignedUserAccount.init),
            failedLoginAttempts: failedLoginAttempts,
            lockoutUntil: lockoutUntil,
            inactivityLockMinutes: inactivityLockMinutes
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(signedPayload)
        let key = SymmetricKey(data: secret)
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    static let rosterEnvelopeFormat = "yes-restore-users-v1"

    private static func rosterAAD(
        format: String,
        schemaVersion: Int,
        exportedAt: Date,
        exportedByUsername: String,
        userCount: Int,
        iterations: Int,
        saltBase64: String
    ) -> Data {
        let iso = ISO8601DateFormatter().string(from: exportedAt)
        let canonical = "\(format)|\(schemaVersion)|\(iso)|\(exportedByUsername)|\(userCount)|\(iterations)|\(saltBase64)"
        return Data(canonical.utf8)
    }

    /// Derives a 256-bit AES-GCM key from a transfer passphrase via PBKDF2-HMAC-SHA512.
    static func deriveAES256Key(
        passphrase: String,
        salt: Data,
        iterations: Int = defaultIterations
    ) -> SymmetricKey? {
        guard let derived64 = derivePasswordHash(password: passphrase, salt: salt, iterations: iterations),
              derived64.count >= 32 else {
            return nil
        }
        return SymmetricKey(data: derived64.prefix(32))
    }

    static func encryptUserRoster(
        users: [AppUserAccount],
        passphrase: String,
        exportedByUsername: String
    ) throws -> Data {
        try validatePassword(passphrase)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(users)

        let salt = randomBytes(count: saltBytes)
        let saltBase64 = salt.base64EncodedString()
        let exportedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let schemaVersion = currentRosterSchemaVersion

        guard let key = deriveAES256Key(passphrase: passphrase, salt: salt, iterations: defaultIterations) else {
            throw AppAuthError.rosterTransferFailed("Failed to derive encryption key for user roster export.")
        }

        let aad = rosterAAD(
            format: rosterEnvelopeFormat,
            schemaVersion: schemaVersion,
            exportedAt: exportedAt,
            exportedByUsername: exportedByUsername,
            userCount: users.count,
            iterations: defaultIterations,
            saltBase64: saltBase64
        )
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        guard let combined = sealed.combined else {
            throw AppAuthError.rosterTransferFailed("Failed to seal encrypted user roster payload.")
        }

        let envelope = EncryptedUserRosterEnvelope(
            format: rosterEnvelopeFormat,
            schemaVersion: schemaVersion,
            saltBase64: saltBase64,
            iterations: defaultIterations,
            combinedCiphertextBase64: combined.base64EncodedString(),
            exportedAt: exportedAt,
            exportedByUsername: exportedByUsername,
            userCount: users.count
        )
        let prettyEncoder = JSONEncoder()
        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        prettyEncoder.dateEncodingStrategy = .iso8601
        return try prettyEncoder.encode(envelope)
    }

    static func decryptUserRoster(data: Data, passphrase: String) throws -> [AppUserAccount] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope: EncryptedUserRosterEnvelope
        do {
            envelope = try decoder.decode(EncryptedUserRosterEnvelope.self, from: data)
        } catch {
            throw AppAuthError.rosterTransferFailed("Invalid or corrupted .yesusers roster file.")
        }

        guard envelope.format == rosterEnvelopeFormat,
              (1...currentRosterSchemaVersion).contains(envelope.schemaVersion) else {
            throw AppAuthError.rosterTransferFailed("Unsupported or corrupted .yesusers roster format.")
        }

        guard isValidPBKDF2Iterations(envelope.iterations) else {
            throw AppAuthError.rosterTransferFailed(
                "Roster file PBKDF2 iteration count (\(envelope.iterations)) is outside allowed bounds (\(minPBKDF2Iterations)...\(maxPBKDF2Iterations))."
            )
        }

        guard let salt = Data(base64Encoded: envelope.saltBase64),
              salt.count >= 16,
              let combined = Data(base64Encoded: envelope.combinedCiphertextBase64),
              let key = deriveAES256Key(
                passphrase: passphrase,
                salt: salt,
                iterations: envelope.iterations
              ) else {
            throw AppAuthError.rosterTransferFailed("Unsupported or corrupted .yesusers roster format.")
        }

        let aad = rosterAAD(
            format: envelope.format,
            schemaVersion: envelope.schemaVersion,
            exportedAt: envelope.exportedAt,
            exportedByUsername: envelope.exportedByUsername,
            userCount: envelope.userCount,
            iterations: envelope.iterations,
            saltBase64: envelope.saltBase64
        )

        do {
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            let plaintext: Data
            if envelope.schemaVersion >= 2 {
                plaintext = try AES.GCM.open(sealedBox, using: key, authenticating: aad)
            } else {
                // Backward compatibility for legacy schemaVersion == 1 envelopes without AAD
                if let authenticatedPlaintext = try? AES.GCM.open(sealedBox, using: key, authenticating: aad) {
                    plaintext = authenticatedPlaintext
                } else {
                    plaintext = try AES.GCM.open(sealedBox, using: key)
                }
            }
            let decodedUsers = try decoder.decode([AppUserAccount].self, from: plaintext)
            guard !decodedUsers.isEmpty else {
                throw AppAuthError.rosterTransferFailed("Roster file contains no user accounts.")
            }
            if envelope.schemaVersion >= 2 && decodedUsers.count != envelope.userCount {
                throw AppAuthError.rosterTransferFailed("Roster file user count metadata does not match decrypted payload.")
            }
            return decodedUsers
        } catch let authErr as AppAuthError {
            throw authErr
        } catch {
            throw AppAuthError.rosterTransferFailed("Decryption failed — verify the transfer passphrase and try again.")
        }
    }
}

nonisolated final class AppAuthKeychainStore: Sendable {
    private let service: String
    private let account: String
    private let sentinelAccount: String

    init(
        service: String = "com.muzammal.yes-restore-backup.auth",
        account: String = "user-store-hmac-key",
        sentinelAccount: String = "yes-restore-store-initialized"
    ) {
        self.service = service
        self.account = account
        self.sentinelAccount = sentinelAccount
    }

    func loadOrCreateHMACKey() -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, data.count == 32 {
            return data
        }

        // Only generate and insert a new key when the item genuinely does not exist.
        // Never overwrite an existing key via SecItemUpdate on transient Keychain errors!
        guard status == errSecItemNotFound else {
            return Data()
        }

        let newKey = AppAuthCrypto.randomBytes(count: 32)
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: newKey,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return newKey
        }
        if addStatus == errSecDuplicateItem {
            // Concurrent creation race: re-read the winning key without overwriting it.
            var existingItem: CFTypeRef?
            if SecItemCopyMatching(query as CFDictionary, &existingItem) == errSecSuccess,
               let existingData = existingItem as? Data,
               existingData.count == 32 {
                return existingData
            }
        }
        return Data()
    }

    func isStoreInitialized() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: sentinelAccount,
            kSecReturnData as String: false,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    func markStoreInitialized() {
        guard !isStoreInitialized() else { return }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: sentinelAccount,
            kSecValueData as String: Data("1".utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        _ = SecItemAdd(addQuery as CFDictionary, nil)
    }
}

@Observable
@MainActor
final class AppAuthController {
    static let defaultSeedAdminUsername = "admin"
    static let defaultSeedAdminPassword = "Admin@1234"
    private static let dummyTimingSalt = Data("YesRestoreBackup-DummyTimingSalt".utf8)

    var users: [AppUserAccount] = []
    var currentUser: AppUserAccount? = nil
    var pendingPasswordChangeUser: AppUserAccount? = nil
    var storeTamperWarning: String? = nil
    var failedLoginAttempts: Int = 0
    var lockoutUntil: Date? = nil
    var inactivityLockMinutes: Int {
        didSet {
            guard !isLoadingStore else { return }
            guard isAuthenticated && hasPermission(.settingsAndBenchConfig) else {
                if inactivityLockMinutes != oldValue {
                    isLoadingStore = true
                    inactivityLockMinutes = oldValue
                    isLoadingStore = false
                }
                return
            }
            let clamped = max(0, inactivityLockMinutes)
            if clamped != inactivityLockMinutes {
                isLoadingStore = true
                inactivityLockMinutes = clamped
                isLoadingStore = false
            }
            UserDefaults.standard.set(inactivityLockMinutes, forKey: "YesRestoreBackup.InactivityLockMinutes")
            if storeTamperWarning == nil && !users.isEmpty {
                try? saveUsers()
            }
        }
    }

    @ObservationIgnored private let storageURL: URL
    @ObservationIgnored private let isUsingDefaultStore: Bool
    @ObservationIgnored private let keychainStore: AppAuthKeychainStore?
    @ObservationIgnored private let hmacKeyProvider: @Sendable () -> Data
    @ObservationIgnored private var pendingTempPasswordForChange: String? = nil
    @ObservationIgnored private var isLoadingStore: Bool = false

    var isAuthenticated: Bool { currentUser != nil }
    var isAdmin: Bool { currentUser?.role == .admin }
    var isStandardUser: Bool { currentUser?.role == .standard }
    var currentRole: AppUserRole? { currentUser?.role }
    var currentUsername: String { currentUser?.username ?? "" }

    /// True only while the initial seeded `admin` account still has its temporary password unchanged.
    var isDefaultSeedAdminPendingSetup: Bool {
        users.count == 1
            && users.first?.normalizedUsername == Self.defaultSeedAdminUsername
            && users.first?.role == .admin
            && users.first?.mustChangePassword == true
    }

    var activeAdminCount: Int {
        users.filter { $0.role == .admin && $0.isActive }.count
    }

    init(
        storageURL: URL? = nil,
        hmacKeyProvider: (@Sendable () -> Data)? = nil
    ) {
        self.isLoadingStore = true
        self.inactivityLockMinutes = max(0, UserDefaults.standard.integer(forKey: "YesRestoreBackup.InactivityLockMinutes"))

        if let storageURL {
            self.storageURL = storageURL
            self.isUsingDefaultStore = false
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            let dir = appSupport.appendingPathComponent("YesRestoreBackup", isDirectory: true)
            self.storageURL = dir.appendingPathComponent("users.json")
            self.isUsingDefaultStore = true
        }

        if let hmacKeyProvider {
            self.keychainStore = nil
            self.hmacKeyProvider = hmacKeyProvider
        } else {
            let keychain = AppAuthKeychainStore()
            self.keychainStore = keychain
            self.hmacKeyProvider = { keychain.loadOrCreateHMACKey() }
        }

        loadOrSeedUsers()
        self.isLoadingStore = false
    }

    // MARK: - Section & Capability Authorization

    func hasPermission(_ permission: AppFunctionPermission) -> Bool {
        currentUser?.hasPermission(permission) ?? false
    }

    func canAccess(_ section: AppSection) -> Bool {
        currentUser?.canAccess(section) ?? false
    }

    var allowedSections: [AppSection] {
        currentUser?.allowedSections ?? []
    }

    var visibleSections: [AppSection] {
        allowedSections
    }

    var canErasePanicLogs: Bool { hasPermission(.erasePanicLogs) }
    var canRunRestore: Bool { hasPermission(.runRestore) }
    var canRunClearData: Bool { hasPermission(.clearDataSysprep) }
    var canUseInternetRecoveryRescue: Bool { hasPermission(.internetRecoveryRescue) }
    var canUseAppleSiliconVDM: Bool { hasPermission(.appleSiliconVDM) }
    var canReprintShiftQC: Bool { hasPermission(.shiftQRReprint) }
    var canManageBackupAndLibrary: Bool { hasPermission(.backupAndImageLibrary) }
    var canDeployAndSync: Bool { hasPermission(.deploySyncAndMasterDrive) }
    var canControlHostContentCache: Bool { hasPermission(.hostContentCacheControl) }
    var canConfigureSettings: Bool { hasPermission(.settingsAndBenchConfig) }
    var canManagePermissionsAndUpdates: Bool { hasPermission(.permissionsAndUpdates) }
    var canViewConsole: Bool { hasPermission(.liveConsole) }
    var canManageUsers: Bool { isAdmin }

    private static func normalizeCustomPermissions(
        _ permissions: Set<AppFunctionPermission>?,
        for role: AppUserRole
    ) -> Set<AppFunctionPermission>? {
        guard role != .admin, let permissions else { return nil }
        return permissions == role.defaultPermissions ? nil : permissions
    }

    // MARK: - Authentication Lifecycle

    @discardableResult
    func login(username: String, password: String) throws -> AuthLoginOutcome {
        if let until = lockoutUntil, until > Date() {
            let remaining = max(1, Int(ceil(until.timeIntervalSinceNow)))
            throw AppAuthError.rateLimited(seconds: remaining)
        }
        guard storeTamperWarning == nil else {
            throw AppAuthError.storeTampered
        }

        let normalized = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = users.firstIndex(where: { $0.normalizedUsername == normalized }) else {
            // Run a constant-cost dummy PBKDF2 derivation to mitigate username enumeration via timing.
            _ = AppAuthCrypto.derivePasswordHash(
                password: password,
                salt: Self.dummyTimingSalt,
                iterations: AppAuthCrypto.defaultIterations
            )
            recordFailedLogin()
            throw AppAuthError.invalidCredentials
        }

        let account = users[idx]
        guard verifyPassword(password, against: account) else {
            recordFailedLogin()
            throw AppAuthError.invalidCredentials
        }

        guard account.isActive else {
            recordFailedLogin()
            throw AppAuthError.accountDisabled
        }

        let hadLockoutState = failedLoginAttempts != 0 || lockoutUntil != nil
        failedLoginAttempts = 0
        lockoutUntil = nil

        if account.mustChangePassword {
            if hadLockoutState {
                try? saveUsers()
            }
            pendingPasswordChangeUser = account
            pendingTempPasswordForChange = password
            return .mustChangePassword(account)
        }

        users[idx].lastLoginAt = Date()
        try? saveUsers()
        let loggedIn = users[idx]
        currentUser = loggedIn
        pendingPasswordChangeUser = nil
        pendingTempPasswordForChange = nil
        return .authenticated(loggedIn)
    }

    func completeForcedPasswordChange(newPassword: String, confirmPassword: String) throws {
        guard let pending = pendingPasswordChangeUser,
              let idx = users.firstIndex(where: { $0.id == pending.id }) else {
            throw AppAuthError.userNotFound
        }
        try AppAuthCrypto.validatePassword(newPassword)
        guard newPassword == confirmPassword else {
            throw AppAuthError.passwordMismatch
        }
        if let temp = pendingTempPasswordForChange, newPassword == temp {
            throw AppAuthError.sameAsTemporaryPassword
        }
        if newPassword == Self.defaultSeedAdminPassword && pending.normalizedUsername == Self.defaultSeedAdminUsername {
            throw AppAuthError.sameAsTemporaryPassword
        }

        let (saltB64, hashB64) = try hashPassword(newPassword)
        let previousUsers = users
        let previousCurrentUser = currentUser
        users[idx].passwordSaltBase64 = saltB64
        users[idx].passwordHashBase64 = hashB64
        users[idx].iterations = AppAuthCrypto.defaultIterations
        users[idx].mustChangePassword = false
        users[idx].lastLoginAt = Date()
        do {
            try saveUsers()
        } catch {
            users = previousUsers
            currentUser = previousCurrentUser
            throw error
        }

        currentUser = users[idx]
        pendingPasswordChangeUser = nil
        pendingTempPasswordForChange = nil
    }

    func cancelForcedPasswordChange() {
        pendingPasswordChangeUser = nil
        pendingTempPasswordForChange = nil
    }

    /// Locks the UI back to the Login gate without interrupting active background restore/backup operations.
    func logout() {
        currentUser = nil
        pendingPasswordChangeUser = nil
        pendingTempPasswordForChange = nil
    }

    /// Allows the currently signed-in user to change their own password.
    func changeOwnPassword(currentPassword: String, newPassword: String, confirmPassword: String) throws {
        guard let active = currentUser,
              let idx = users.firstIndex(where: { $0.id == active.id }) else {
            throw AppAuthError.unauthorized
        }
        guard verifyPassword(currentPassword, against: users[idx]) else {
            throw AppAuthError.invalidCredentials
        }
        try AppAuthCrypto.validatePassword(newPassword)
        guard newPassword == confirmPassword else {
            throw AppAuthError.passwordMismatch
        }
        let (saltB64, hashB64) = try hashPassword(newPassword)
        let previousUsers = users
        let previousCurrentUser = currentUser
        users[idx].passwordSaltBase64 = saltB64
        users[idx].passwordHashBase64 = hashB64
        users[idx].iterations = AppAuthCrypto.defaultIterations
        users[idx].mustChangePassword = false
        do {
            try saveUsers()
        } catch {
            users = previousUsers
            currentUser = previousCurrentUser
            throw error
        }
        currentUser = users[idx]
    }

    // MARK: - Admin User Management CRUD

    @discardableResult
    func createUser(
        username: String,
        displayName: String,
        password: String,
        confirmPassword: String,
        role: AppUserRole,
        mustChangePassword: Bool = false,
        customPermissions: Set<AppFunctionPermission>? = nil
    ) throws -> AppUserAccount {
        guard isAdmin else { throw AppAuthError.unauthorized }
        let validUsername = try AppAuthCrypto.validateUsername(username)
        guard !users.contains(where: { $0.normalizedUsername == validUsername.lowercased() }) else {
            throw AppAuthError.duplicateUsername(validUsername)
        }
        try AppAuthCrypto.validatePassword(password)
        guard password == confirmPassword else {
            throw AppAuthError.passwordMismatch
        }

        let normalizedCustomPermissions = Self.normalizeCustomPermissions(customPermissions, for: role)
        let (saltB64, hashB64) = try hashPassword(password)
        let account = AppUserAccount(
            id: UUID(),
            username: validUsername,
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            role: role,
            isActive: true,
            mustChangePassword: mustChangePassword,
            passwordSaltBase64: saltB64,
            passwordHashBase64: hashB64,
            iterations: AppAuthCrypto.defaultIterations,
            createdAt: Date(),
            lastLoginAt: nil,
            customPermissions: normalizedCustomPermissions
        )
        let previousUsers = users
        users.append(account)
        do {
            try saveUsers()
        } catch {
            users = previousUsers
            throw error
        }
        return account
    }

    func updateUserRole(userID: UUID, newRole: AppUserRole) throws {
        guard isAdmin else { throw AppAuthError.unauthorized }
        guard let idx = users.firstIndex(where: { $0.id == userID }) else {
            throw AppAuthError.userNotFound
        }
        if users[idx].role == .admin && newRole != .admin && users[idx].isActive && activeAdminCount <= 1 {
            throw AppAuthError.cannotModifyLastAdmin
        }
        let previousUsers = users
        let previousCurrentUser = currentUser
        users[idx].role = newRole
        if newRole == .admin {
            users[idx].customPermissions = nil
        }
        do {
            try saveUsers()
        } catch {
            users = previousUsers
            currentUser = previousCurrentUser
            throw error
        }
        if currentUser?.id == userID {
            currentUser = users[idx]
        }
    }

    func updateUserPermissions(userID: UUID, permissions: Set<AppFunctionPermission>?) throws {
        guard isAdmin else { throw AppAuthError.unauthorized }
        guard let idx = users.firstIndex(where: { $0.id == userID }) else {
            throw AppAuthError.userNotFound
        }
        let previousUsers = users
        let previousCurrentUser = currentUser
        users[idx].customPermissions = Self.normalizeCustomPermissions(permissions, for: users[idx].role)
        do {
            try saveUsers()
        } catch {
            users = previousUsers
            currentUser = previousCurrentUser
            throw error
        }
        if currentUser?.id == userID {
            currentUser = users[idx]
        }
    }

    func updateDisplayName(userID: UUID, displayName: String) throws {
        guard isAdmin else { throw AppAuthError.unauthorized }
        guard let idx = users.firstIndex(where: { $0.id == userID }) else {
            throw AppAuthError.userNotFound
        }
        let previousUsers = users
        let previousCurrentUser = currentUser
        users[idx].displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try saveUsers()
        } catch {
            users = previousUsers
            currentUser = previousCurrentUser
            throw error
        }
        if currentUser?.id == userID {
            currentUser = users[idx]
        }
    }

    func setUserActive(userID: UUID, isActive: Bool) throws {
        guard isAdmin else { throw AppAuthError.unauthorized }
        guard let idx = users.firstIndex(where: { $0.id == userID }) else {
            throw AppAuthError.userNotFound
        }
        if currentUser?.id == userID && !isActive {
            throw AppAuthError.cannotModifySelf
        }
        if !isActive && users[idx].role == .admin && users[idx].isActive && activeAdminCount <= 1 {
            throw AppAuthError.cannotModifyLastAdmin
        }
        let previousUsers = users
        users[idx].isActive = isActive
        do {
            try saveUsers()
        } catch {
            users = previousUsers
            throw error
        }
    }

    func resetUserPassword(
        userID: UUID,
        newPassword: String,
        confirmPassword: String,
        forceChangeOnNextLogin: Bool
    ) throws {
        guard isAdmin else { throw AppAuthError.unauthorized }
        guard let idx = users.firstIndex(where: { $0.id == userID }) else {
            throw AppAuthError.userNotFound
        }
        try AppAuthCrypto.validatePassword(newPassword)
        guard newPassword == confirmPassword else {
            throw AppAuthError.passwordMismatch
        }
        let (saltB64, hashB64) = try hashPassword(newPassword)
        let previousUsers = users
        let previousCurrentUser = currentUser
        users[idx].passwordSaltBase64 = saltB64
        users[idx].passwordHashBase64 = hashB64
        users[idx].iterations = AppAuthCrypto.defaultIterations
        users[idx].mustChangePassword = forceChangeOnNextLogin
        do {
            try saveUsers()
        } catch {
            users = previousUsers
            currentUser = previousCurrentUser
            throw error
        }
        if currentUser?.id == userID {
            currentUser = users[idx]
        }
    }

    func deleteUser(userID: UUID) throws {
        guard isAdmin else { throw AppAuthError.unauthorized }
        guard let idx = users.firstIndex(where: { $0.id == userID }) else {
            throw AppAuthError.userNotFound
        }
        if currentUser?.id == userID {
            throw AppAuthError.cannotModifySelf
        }
        if users[idx].role == .admin && users[idx].isActive && activeAdminCount <= 1 {
            throw AppAuthError.cannotModifyLastAdmin
        }
        let previousUsers = users
        users.remove(at: idx)
        do {
            try saveUsers()
        } catch {
            users = previousUsers
            throw error
        }
    }

    // MARK: - Encrypted Multi-Bench User Roster Export / Import (.yesusers)

    func exportEncryptedRoster(passphrase: String) throws -> Data {
        guard isAdmin else { throw AppAuthError.unauthorized }
        return try AppAuthCrypto.encryptUserRoster(
            users: users,
            passphrase: passphrase,
            exportedByUsername: currentUsername.isEmpty ? "admin" : currentUsername
        )
    }

    @discardableResult
    func importEncryptedRoster(
        from data: Data,
        passphrase: String,
        replaceExisting: Bool = false
    ) throws -> RosterImportSummary {
        guard isAdmin else { throw AppAuthError.unauthorized }
        let incoming = try AppAuthCrypto.decryptUserRoster(data: data, passphrase: passphrase)

        // Re-validate every imported account before mutating local user state
        for acct in incoming {
            guard (try? AppAuthCrypto.validateUsername(acct.username)) != nil else {
                throw AppAuthError.rosterTransferFailed("Imported roster contains an invalid username ('\(acct.username)').")
            }
            guard AppAuthCrypto.isValidPBKDF2Iterations(acct.iterations) else {
                throw AppAuthError.rosterTransferFailed("Imported account '\(acct.username)' has an invalid PBKDF2 iteration count (\(acct.iterations)).")
            }
            guard let salt = Data(base64Encoded: acct.passwordSaltBase64),
                  (16...128).contains(salt.count),
                  let hash = Data(base64Encoded: acct.passwordHashBase64),
                  hash.count == AppAuthCrypto.derivedKeyBytes else {
                throw AppAuthError.rosterTransferFailed("Imported account '\(acct.username)' has malformed password hash credentials.")
            }
        }

        var importedCount = 0
        var updatedCount = 0
        var skippedCount = 0
        let previousUsers = users
        let previousCurrentUser = currentUser

        if replaceExisting {
            // Deduplicate by normalized username FIRST, then validate active admin presence & self-protection.
            var nextUsers: [AppUserAccount] = []
            var seen = Set<String>()
            for acct in incoming {
                let key = acct.normalizedUsername
                guard !key.isEmpty, !seen.contains(key) else {
                    skippedCount += 1
                    continue
                }
                seen.insert(key)
                var normalizedAcct = acct
                normalizedAcct.customPermissions = Self.normalizeCustomPermissions(acct.customPermissions, for: acct.role)
                nextUsers.append(normalizedAcct)
                importedCount += 1
            }

            let incomingHasActiveAdmin = nextUsers.contains { $0.role == .admin && $0.isActive }
            guard incomingHasActiveAdmin else {
                throw AppAuthError.rosterTransferFailed("Imported roster has no active Administrator account; cannot replace existing users.")
            }

            if let cur = currentUser {
                if let matched = nextUsers.first(where: { $0.normalizedUsername == cur.normalizedUsername || $0.id == cur.id }) {
                    guard matched.role == .admin && matched.isActive else {
                        throw AppAuthError.rosterTransferFailed("Imported roster cannot demote or disable the currently signed-in administrator ('\(cur.username)').")
                    }
                } else {
                    nextUsers.append(cur)
                }
            }
            users = nextUsers
        } else {
            for acct in incoming {
                let key = acct.normalizedUsername
                guard !key.isEmpty else {
                    skippedCount += 1
                    continue
                }
                var normalizedAcct = acct
                normalizedAcct.customPermissions = Self.normalizeCustomPermissions(acct.customPermissions, for: acct.role)
                if let existingIdx = users.firstIndex(where: { $0.normalizedUsername == key }) {
                    if users[existingIdx].id == currentUser?.id || users[existingIdx].normalizedUsername == currentUser?.normalizedUsername {
                        skippedCount += 1
                        continue
                    }
                    users[existingIdx] = normalizedAcct
                    updatedCount += 1
                } else {
                    users.append(normalizedAcct)
                    importedCount += 1
                }
            }
        }

        do {
            try saveUsers()
        } catch {
            users = previousUsers
            currentUser = previousCurrentUser
            throw error
        }
        if let cur = currentUser, let refreshed = users.first(where: { $0.normalizedUsername == cur.normalizedUsername }) {
            currentUser = refreshed
        }

        return RosterImportSummary(
            importedCount: importedCount,
            updatedCount: updatedCount,
            skippedCount: skippedCount,
            totalUsersAfterImport: users.count
        )
    }

    // MARK: - macOS System Admin Recovery

    /// Verifies a real local macOS Administrator account via Security.framework Authorization Services
    /// (`system.privilege.admin`) and resets (or recreates) the primary `admin` account password,
    /// clearing any tamper lock.
    func recoverAdminWithSystemAuth(newPassword: String, confirmPassword: String) async throws {
        try AppAuthCrypto.validatePassword(newPassword)
        guard newPassword == confirmPassword else {
            throw AppAuthError.passwordMismatch
        }

        try await Task.detached(priority: .userInitiated) {
            try Self.verifyMacOSAdministratorAuthorization()
        }.value

        let (saltB64, hashB64) = try hashPassword(newPassword)
        let previousUsers = users
        let previousTamperWarning = storeTamperWarning
        let previousFailedAttempts = failedLoginAttempts
        let previousLockoutUntil = lockoutUntil

        if storeTamperWarning != nil || users.isEmpty {
            users = []
        }

        if let adminIdx = users.firstIndex(where: { $0.role == .admin }) {
            users[adminIdx].passwordSaltBase64 = saltB64
            users[adminIdx].passwordHashBase64 = hashB64
            users[adminIdx].iterations = AppAuthCrypto.defaultIterations
            users[adminIdx].isActive = true
            users[adminIdx].mustChangePassword = false
            users[adminIdx].customPermissions = nil
        } else {
            users.append(AppUserAccount(
                id: UUID(),
                username: Self.defaultSeedAdminUsername,
                displayName: "Administrator",
                role: .admin,
                isActive: true,
                mustChangePassword: false,
                passwordSaltBase64: saltB64,
                passwordHashBase64: hashB64,
                iterations: AppAuthCrypto.defaultIterations,
                createdAt: Date(),
                lastLoginAt: nil
            ))
        }

        storeTamperWarning = nil
        failedLoginAttempts = 0
        lockoutUntil = nil
        do {
            try saveUsers()
        } catch {
            users = previousUsers
            storeTamperWarning = previousTamperWarning
            failedLoginAttempts = previousFailedAttempts
            lockoutUntil = previousLockoutUntil
            throw error
        }
    }

    private nonisolated static func verifyMacOSAdministratorAuthorization() throws {
        var authRef: AuthorizationRef?
        let createStatus = AuthorizationCreate(nil, nil, [], &authRef)
        guard createStatus == errAuthorizationSuccess, let auth = authRef else {
            throw AppAuthError.systemAuthFailed("Failed to initialize macOS Authorization Services (OSStatus \(createStatus)).")
        }
        defer {
            AuthorizationFree(auth, [.destroyRights])
        }

        let rightStatus: OSStatus = "system.privilege.admin".withCString { rightName in
            var item = AuthorizationItem(
                name: rightName,
                valueLength: 0,
                value: nil,
                flags: 0
            )
            return withUnsafeMutablePointer(to: &item) { itemPtr in
                var rights = AuthorizationRights(count: 1, items: itemPtr)
                let flags: AuthorizationFlags = [.interactionAllowed, .extendRights, .preAuthorize]
                return AuthorizationCopyRights(auth, &rights, nil, flags, nil)
            }
        }

        guard rightStatus == errAuthorizationSuccess else {
            if rightStatus == errAuthorizationCanceled {
                throw AppAuthError.systemAuthFailed("macOS Administrator authentication was cancelled.")
            }
            throw AppAuthError.systemAuthFailed("macOS Administrator credentials are required (OSStatus \(rightStatus)).")
        }
    }

    // MARK: - Persistence & Integrity

    private func loadOrSeedUsers() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: storageURL.path) else {
            if isUsingDefaultStore, keychainStore?.isStoreInitialized() == true {
                users = []
                storeTamperWarning = "User database was deleted or removed externally after initial setup. Use macOS Admin Recovery to restore access."
                return
            }
            seedDefaultAdmin()
            return
        }

        do {
            let data = try Data(contentsOf: storageURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let envelope = try decoder.decode(SignedUserStoreEnvelope.self, from: data)
            let secret = hmacKeyProvider()
            guard !secret.isEmpty else {
                users = []
                storeTamperWarning = "Unable to access macOS Keychain integrity key (Keychain may be locked). Unlock Keychain and relaunch, or use macOS Admin Recovery."
                return
            }
            let expectedHMAC = try AppAuthCrypto.computeStoreHMAC(
                schemaVersion: envelope.schemaVersion,
                users: envelope.users,
                failedLoginAttempts: envelope.failedLoginAttempts,
                lockoutUntil: envelope.lockoutUntil,
                inactivityLockMinutes: envelope.inactivityLockMinutes,
                secret: secret
            )
            guard AppAuthCrypto.constantTimeEqual(Data(envelope.hmacHex.utf8), Data(expectedHMAC.utf8)) else {
                users = []
                storeTamperWarning = "User store integrity verification failed (possible external modification). Use macOS Admin Recovery to restore access."
                return
            }
            if envelope.users.isEmpty {
                if isUsingDefaultStore, keychainStore?.isStoreInitialized() == true {
                    users = []
                    storeTamperWarning = "User database is unexpectedly empty after initial setup. Use macOS Admin Recovery to restore access."
                } else {
                    seedDefaultAdmin()
                }
            } else {
                users = envelope.users
                failedLoginAttempts = max(0, envelope.failedLoginAttempts ?? 0)
                lockoutUntil = envelope.lockoutUntil
                if let storedInactivity = envelope.inactivityLockMinutes {
                    inactivityLockMinutes = max(0, storedInactivity)
                    UserDefaults.standard.set(inactivityLockMinutes, forKey: "YesRestoreBackup.InactivityLockMinutes")
                }
                storeTamperWarning = nil
                if isUsingDefaultStore {
                    keychainStore?.markStoreInitialized()
                }
            }
        } catch {
            users = []
            storeTamperWarning = "Unable to read user database (\(error.localizedDescription)). Use macOS Admin Recovery to reset."
        }
    }

    private func seedDefaultAdmin() {
        guard let (saltB64, hashB64) = try? hashPassword(Self.defaultSeedAdminPassword) else { return }
        let seedAdmin = AppUserAccount(
            id: UUID(),
            username: Self.defaultSeedAdminUsername,
            displayName: "Administrator",
            role: .admin,
            isActive: true,
            mustChangePassword: true,
            passwordSaltBase64: saltB64,
            passwordHashBase64: hashB64,
            iterations: AppAuthCrypto.defaultIterations,
            createdAt: Date(),
            lastLoginAt: nil
        )
        users = [seedAdmin]
        storeTamperWarning = nil
        try? saveUsers()
    }

    private func saveUsers() throws {
        let fm = FileManager.default
        let dir = storageURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let secret = hmacKeyProvider()
            guard !secret.isEmpty else {
                throw AppAuthError.persistenceFailed("Keychain HMAC key unavailable (Keychain may be locked).")
            }
            let normalizedLockout = lockoutUntil.map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970)) }
            let schemaVersion = AppAuthCrypto.currentStoreSchemaVersion
            let hmacHex = try AppAuthCrypto.computeStoreHMAC(
                schemaVersion: schemaVersion,
                users: users,
                failedLoginAttempts: failedLoginAttempts,
                lockoutUntil: normalizedLockout,
                inactivityLockMinutes: inactivityLockMinutes,
                secret: secret
            )
            let envelope = SignedUserStoreEnvelope(
                schemaVersion: schemaVersion,
                users: users,
                failedLoginAttempts: failedLoginAttempts,
                lockoutUntil: normalizedLockout,
                inactivityLockMinutes: inactivityLockMinutes,
                hmacHex: hmacHex
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(envelope)
            try data.write(to: storageURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
            if isUsingDefaultStore {
                keychainStore?.markStoreInitialized()
            }
        } catch let authErr as AppAuthError {
            throw authErr
        } catch {
            throw AppAuthError.persistenceFailed(error.localizedDescription)
        }
    }

    private func hashPassword(_ password: String) throws -> (saltBase64: String, hashBase64: String) {
        let salt = AppAuthCrypto.randomBytes(count: AppAuthCrypto.saltBytes)
        guard let derived = AppAuthCrypto.derivePasswordHash(password: password, salt: salt) else {
            throw AppAuthError.persistenceFailed("Cryptographic key derivation failed.")
        }
        return (salt.base64EncodedString(), derived.base64EncodedString())
    }

    private func verifyPassword(_ password: String, against account: AppUserAccount) -> Bool {
        guard AppAuthCrypto.isValidPBKDF2Iterations(account.iterations),
              let salt = Data(base64Encoded: account.passwordSaltBase64),
              salt.count >= 16,
              let expected = Data(base64Encoded: account.passwordHashBase64),
              expected.count == AppAuthCrypto.derivedKeyBytes,
              let derived = AppAuthCrypto.derivePasswordHash(
                password: password,
                salt: salt,
                iterations: account.iterations
              ) else {
            return false
        }
        return AppAuthCrypto.constantTimeEqual(derived, expected)
    }

    private func recordFailedLogin() {
        failedLoginAttempts += 1
        if failedLoginAttempts >= 5 {
            let penalty = min(60, (failedLoginAttempts - 4) * 10)
            lockoutUntil = Date(timeIntervalSince1970: ceil(Date().addingTimeInterval(TimeInterval(penalty)).timeIntervalSince1970))
        }
        if storeTamperWarning == nil && !users.isEmpty {
            try? saveUsers()
        }
    }
}
