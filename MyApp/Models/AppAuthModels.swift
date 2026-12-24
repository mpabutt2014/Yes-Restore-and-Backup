//
//  AppAuthModels.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation

nonisolated enum AppUserRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case admin
    case standard

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .admin: return "Administrator"
        case .standard: return "Standard User"
        }
    }

    var shortBadge: String {
        switch self {
        case .admin: return "Admin"
        case .standard: return "User"
        }
    }

    var systemImage: String {
        switch self {
        case .admin: return "person.badge.shield.checkmark.fill"
        case .standard: return "person.fill"
        }
    }

    var allowedSections: [AppSection] {
        switch self {
        case .admin:
            return AppSection.allCases
        case .standard:
            return [.dashboard, .tdmRestore, .intelT2DFU, .appleSilicon, .restoreImages]
        }
    }

    var canViewConsole: Bool { self == .admin }
    var canManageUsers: Bool { self == .admin }
    var canRunBackup: Bool { self == .admin }
    var canUseAdvancedControls: Bool { self == .admin }
    var canSelectRestoreImages: Bool { true }
    var canRunClearData: Bool { true }
    var canUseInternetRecoveryRescue: Bool { true }
    var canModifyImageLibrary: Bool { self == .admin }
    var canUseHostContentCache: Bool { self == .admin }
}

nonisolated struct AppUserAccount: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var username: String
    var displayName: String
    var role: AppUserRole
    var isActive: Bool
    var mustChangePassword: Bool
    var passwordSaltBase64: String
    var passwordHashBase64: String
    var iterations: Int
    var createdAt: Date
    var lastLoginAt: Date?

    var normalizedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var effectiveDisplayName: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? username : trimmed
    }
}

nonisolated struct SignedUserStoreEnvelope: Codable, Sendable {
    let schemaVersion: Int
    let users: [AppUserAccount]
    let failedLoginAttempts: Int?
    let lockoutUntil: Date?
    let inactivityLockMinutes: Int?
    let hmacHex: String

    nonisolated init(
        schemaVersion: Int,
        users: [AppUserAccount],
        failedLoginAttempts: Int? = nil,
        lockoutUntil: Date? = nil,
        inactivityLockMinutes: Int? = nil,
        hmacHex: String
    ) {
        self.schemaVersion = schemaVersion
        self.users = users
        self.failedLoginAttempts = failedLoginAttempts
        self.lockoutUntil = lockoutUntil
        self.inactivityLockMinutes = inactivityLockMinutes
        self.hmacHex = hmacHex
    }
}

/// Passphrase-encrypted AES-GCM user roster bundle (`.yesusers`) for cloning technician accounts
/// securely across multiple workshop bench Macs without sharing per-Mac Keychain HMAC secrets.
nonisolated struct EncryptedUserRosterEnvelope: Codable, Sendable {
    let format: String
    let schemaVersion: Int
    let saltBase64: String
    let iterations: Int
    let combinedCiphertextBase64: String
    let exportedAt: Date
    let exportedByUsername: String
    let userCount: Int
}

nonisolated struct RosterImportSummary: Equatable, Sendable {
    let importedCount: Int
    let updatedCount: Int
    let skippedCount: Int
    let totalUsersAfterImport: Int
}

nonisolated enum AuthLoginOutcome: Equatable, Sendable {
    case authenticated(AppUserAccount)
    case mustChangePassword(AppUserAccount)
}

nonisolated enum AppAuthError: LocalizedError, Equatable, Sendable {
    case invalidCredentials
    case accountDisabled
    case rateLimited(seconds: Int)
    case invalidUsername(String)
    case duplicateUsername(String)
    case weakPassword(String)
    case passwordMismatch
    case sameAsTemporaryPassword
    case cannotModifyLastAdmin
    case cannotModifySelf
    case unauthorized
    case userNotFound
    case storeTampered
    case persistenceFailed(String)
    case systemAuthFailed(String)
    case rosterTransferFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidCredentials:
            return "Invalid username or password."
        case .accountDisabled:
            return "This account has been disabled by an administrator."
        case .rateLimited(let seconds):
            return "Too many failed login attempts. Try again in \(seconds) second(s)."
        case .invalidUsername(let reason):
            return reason
        case .duplicateUsername(let name):
            return "Username '\(name)' already exists."
        case .weakPassword(let reason):
            return reason
        case .passwordMismatch:
            return "Passwords do not match."
        case .sameAsTemporaryPassword:
            return "Choose a new password that differs from your temporary password."
        case .cannotModifyLastAdmin:
            return "Cannot remove, disable, or demote the last active Administrator account."
        case .cannotModifySelf:
            return "You cannot disable or delete your own currently signed-in account."
        case .unauthorized:
            return "Administrator privileges are required for this action."
        case .userNotFound:
            return "User account not found."
        case .storeTampered:
            return "User database integrity check failed. Re-verify with macOS Administrator recovery."
        case .persistenceFailed(let msg):
            return "Failed to save user accounts: \(msg)"
        case .systemAuthFailed(let msg):
            return "macOS Administrator verification failed: \(msg)"
        case .rosterTransferFailed(let msg):
            return msg
        }
    }
}
