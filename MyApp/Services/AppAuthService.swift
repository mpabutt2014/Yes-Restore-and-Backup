//
//  AppAuthService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication
import Observation
import Security

nonisolated enum AppAuthCrypto {
    static let defaultIterations = 100_000
    static let derivedKeyBytes = 64
    static let saltBytes = 32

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
                        UInt32(iterations),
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
        let payload = try encoder.encode(users)
        let key = SymmetricKey(data: secret)
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    static let rosterEnvelopeFormat = "yes-restore-users-v1"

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
        guard let key = deriveAES256Key(passphrase: passphrase, salt: salt, iterations: defaultIterations) else {
            throw AppAuthError.rosterTransferFailed("Failed to derive encryption key for user roster export.")
        }

        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw AppAuthError.rosterTransferFailed("Failed to seal encrypted user roster payload.")
        }

        let envelope = EncryptedUserRosterEnvelope(
            format: rosterEnvelopeFormat,
            schemaVersion: 1,
            saltBase64: salt.base64EncodedString(),
            iterations: defaultIterations,
            combinedCiphertextBase64: combined.base64EncodedString(),
            exportedAt: Date(),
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
              let salt = Data(base64Encoded: envelope.saltBase64),
              let combined = Data(base64Encoded: envelope.combinedCiphertextBase64),
              let key = deriveAES256Key(
                passphrase: passphrase,
                salt: salt,
                iterations: max(10_000, envelope.iterations)
              ) else {
            throw AppAuthError.rosterTransferFailed("Unsupported or corrupted .yesusers roster format.")
        }

        do {
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            let plaintext = try AES.GCM.open(sealedBox, using: key)
            let decodedUsers = try decoder.decode([AppUserAccount].self, from: plaintext)
            guard !decodedUsers.isEmpty else {
                throw AppAuthError.rosterTransferFailed("Roster file contains no user accounts.")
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

    init(
        service: String = "com.muzammal.yes-restore-backup.auth",
        account: String = "user-store-hmac-key"
    ) {
        self.service = service
        self.account = account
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

        let newKey = AppAuthCrypto.randomBytes(count: 32)
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: newKey,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let updateQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            SecItemUpdate(updateQuery as CFDictionary, [kSecValueData as String: newKey] as CFDictionary)
        }
        return newKey
    }
}

@Observable
@MainActor
final class AppAuthController {
    static let defaultSeedAdminUsername = "admin"
    static let defaultSeedAdminPassword = "Admin@1234"

    var users: [AppUserAccount] = []
    var currentUser: AppUserAccount? = nil
    var pendingPasswordChangeUser: AppUserAccount? = nil
    var storeTamperWarning: String? = nil
    var failedLoginAttempts: Int = 0
    var lockoutUntil: Date? = nil
    var inactivityLockMinutes: Int {
        didSet {
            UserDefaults.standard.set(inactivityLockMinutes, forKey: "YesRestoreBackup.InactivityLockMinutes")
        }
    }

    @ObservationIgnored private let storageURL: URL
    @ObservationIgnored private let hmacKeyProvider: @Sendable () -> Data
    @ObservationIgnored private var pendingTempPasswordForChange: String? = nil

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
        self.inactivityLockMinutes = UserDefaults.standard.integer(forKey: "YesRestoreBackup.InactivityLockMinutes")

        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            let dir = appSupport.appendingPathComponent("YesRestoreBackup", isDirectory: true)
            self.storageURL = dir.appendingPathComponent("users.json")
        }

        if let hmacKeyProvider {
            self.hmacKeyProvider = hmacKeyProvider
        } else {
            let keychain = AppAuthKeychainStore()
            self.hmacKeyProvider = { keychain.loadOrCreateHMACKey() }
        }

        loadOrSeedUsers()
    }

    // MARK: - Section & Capability Authorization

    func canAccess(_ section: AppSection) -> Bool {
        guard let role = currentUser?.role else { return false }
        return role.allowedSections.contains(section)
    }

    var visibleSections: [AppSection] {
        currentUser?.role.allowedSections ?? []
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
            recordFailedLogin()
            throw AppAuthError.invalidCredentials
        }

        let account = users[idx]
        guard verifyPassword(password, against: account) else {
            recordFailedLogin()
            throw AppAuthError.invalidCredentials
        }

        guard account.isActive else {
            throw AppAuthError.accountDisabled
        }

        failedLoginAttempts = 0
        lockoutUntil = nil

        if account.mustChangePassword {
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
        users[idx].passwordSaltBase64 = saltB64
        users[idx].passwordHashBase64 = hashB64
        users[idx].iterations = AppAuthCrypto.defaultIterations
        users[idx].mustChangePassword = false
        users[idx].lastLoginAt = Date()
        try saveUsers()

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
        users[idx].passwordSaltBase64 = saltB64
        users[idx].passwordHashBase64 = hashB64
        users[idx].iterations = AppAuthCrypto.defaultIterations
        users[idx].mustChangePassword = false
        try saveUsers()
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
        mustChangePassword: Bool = false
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
            lastLoginAt: nil
        )
        users.append(account)
        try saveUsers()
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
        users[idx].role = newRole
        try saveUsers()
        if currentUser?.id == userID {
            currentUser = users[idx]
        }
    }

    func updateDisplayName(userID: UUID, displayName: String) throws {
        guard isAdmin else { throw AppAuthError.unauthorized }
        guard let idx = users.firstIndex(where: { $0.id == userID }) else {
            throw AppAuthError.userNotFound
        }
        users[idx].displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        try saveUsers()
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
        users[idx].isActive = isActive
        try saveUsers()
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
        users[idx].passwordSaltBase64 = saltB64
        users[idx].passwordHashBase64 = hashB64
        users[idx].iterations = AppAuthCrypto.defaultIterations
        users[idx].mustChangePassword = forceChangeOnNextLogin
        try saveUsers()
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
        users.remove(at: idx)
        try saveUsers()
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

        // Ensure incoming roster has at least one active admin when replacing
        let incomingHasActiveAdmin = incoming.contains { $0.role == .admin && $0.isActive }
        if replaceExisting && !incomingHasActiveAdmin {
            throw AppAuthError.rosterTransferFailed("Imported roster has no active Administrator account; cannot replace existing users.")
        }

        var importedCount = 0
        var updatedCount = 0
        var skippedCount = 0

        if replaceExisting {
            var nextUsers: [AppUserAccount] = []
            var seen = Set<String>()
            for acct in incoming {
                let key = acct.normalizedUsername
                guard !key.isEmpty, !seen.contains(key) else {
                    skippedCount += 1
                    continue
                }
                seen.insert(key)
                nextUsers.append(acct)
                importedCount += 1
            }
            if let cur = currentUser, !seen.contains(cur.normalizedUsername) {
                nextUsers.append(cur)
            }
            users = nextUsers
        } else {
            for acct in incoming {
                let key = acct.normalizedUsername
                guard !key.isEmpty else {
                    skippedCount += 1
                    continue
                }
                if let existingIdx = users.firstIndex(where: { $0.normalizedUsername == key }) {
                    if users[existingIdx].id == currentUser?.id {
                        skippedCount += 1
                        continue
                    }
                    users[existingIdx] = acct
                    updatedCount += 1
                } else {
                    users.append(acct)
                    importedCount += 1
                }
            }
        }

        try saveUsers()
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

    /// Verifies the local macOS administrator using Touch ID or macOS login password and resets
    /// (or recreates) the primary `admin` account password, clearing any tamper lock.
    func recoverAdminWithSystemAuth(newPassword: String, confirmPassword: String) async throws {
        try AppAuthCrypto.validatePassword(newPassword)
        guard newPassword == confirmPassword else {
            throw AppAuthError.passwordMismatch
        }

        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            throw AppAuthError.systemAuthFailed(authError?.localizedDescription ?? "System authentication is unavailable.")
        }

        let verified: Bool = try await withCheckedThrowingContinuation { continuation in
            context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Verify macOS Administrator identity to reset the Yes Restore & Backup admin password."
            ) { success, err in
                if success {
                    continuation.resume(returning: true)
                } else {
                    continuation.resume(throwing: AppAuthError.systemAuthFailed(err?.localizedDescription ?? "Authentication cancelled."))
                }
            }
        }
        guard verified else {
            throw AppAuthError.systemAuthFailed("Authentication cancelled.")
        }

        let (saltB64, hashB64) = try hashPassword(newPassword)
        if storeTamperWarning != nil || users.isEmpty {
            users = []
        }

        if let adminIdx = users.firstIndex(where: { $0.role == .admin }) {
            users[adminIdx].passwordSaltBase64 = saltB64
            users[adminIdx].passwordHashBase64 = hashB64
            users[adminIdx].iterations = AppAuthCrypto.defaultIterations
            users[adminIdx].isActive = true
            users[adminIdx].mustChangePassword = false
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
        try saveUsers()
    }

    // MARK: - Persistence & Integrity

    private func loadOrSeedUsers() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: storageURL.path) else {
            seedDefaultAdmin()
            return
        }

        do {
            let data = try Data(contentsOf: storageURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let envelope = try decoder.decode(SignedUserStoreEnvelope.self, from: data)
            let secret = hmacKeyProvider()
            let expectedHMAC = try AppAuthCrypto.computeStoreHMAC(for: envelope.users, secret: secret)
            guard AppAuthCrypto.constantTimeEqual(Data(envelope.hmacHex.utf8), Data(expectedHMAC.utf8)) else {
                users = []
                storeTamperWarning = "User store integrity verification failed (possible external modification). Use macOS Admin Recovery to restore access."
                return
            }
            if envelope.users.isEmpty {
                seedDefaultAdmin()
            } else {
                users = envelope.users
                storeTamperWarning = nil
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
            let hmacHex = try AppAuthCrypto.computeStoreHMAC(for: users, secret: secret)
            let envelope = SignedUserStoreEnvelope(schemaVersion: 1, users: users, hmacHex: hmacHex)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(envelope)
            try data.write(to: storageURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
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
        guard let salt = Data(base64Encoded: account.passwordSaltBase64),
              let expected = Data(base64Encoded: account.passwordHashBase64),
              let derived = AppAuthCrypto.derivePasswordHash(
                password: password,
                salt: salt,
                iterations: max(10_000, account.iterations)
              ) else {
            return false
        }
        return AppAuthCrypto.constantTimeEqual(derived, expected)
    }

    private func recordFailedLogin() {
        failedLoginAttempts += 1
        if failedLoginAttempts >= 5 {
            let penalty = min(60, (failedLoginAttempts - 4) * 10)
            lockoutUntil = Date().addingTimeInterval(TimeInterval(penalty))
        }
    }
}
