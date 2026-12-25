//
//  AppAuthModels.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation

nonisolated enum AppPermissionCategory: String, CaseIterable, Identifiable, Sendable {
    case workbenches = "Workbenches & Screens"
    case actions = "Restore & QC Actions"
    case delegatedAdmin = "Delegated Admin Tools"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .workbenches: return "sidebar.left"
        case .actions: return "wrench.and.screwdriver"
        case .delegatedAdmin: return "shield.lefthalf.filled"
        }
    }
}

/// Granular per-function permissions configurable per Standard User in User Management (⌘8).
/// Administrators (`role == .admin`) always retain all permissions plus exclusive User Management access.
nonisolated enum AppFunctionPermission: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    // Workbenches & Screens
    case tdmRestore
    case intelT2DFU
    case appleSilicon
    case restoreImages
    case modelRules
    case auditHistory
    case liveConsole

    // Restore & QC Actions
    case runRestore
    case clearDataSysprep
    case internetRecoveryRescue
    case appleSiliconVDM
    case shiftQRReprint
    case erasePanicLogs

    // Delegated Admin Tools
    case backupAndImageLibrary
    case deploySyncAndMasterDrive
    case hostContentCacheControl
    case settingsAndBenchConfig
    case permissionsAndUpdates

    var id: String { rawValue }

    var category: AppPermissionCategory {
        switch self {
        case .tdmRestore, .intelT2DFU, .appleSilicon, .restoreImages, .modelRules, .auditHistory, .liveConsole:
            return .workbenches
        case .runRestore, .clearDataSysprep, .internetRecoveryRescue, .appleSiliconVDM, .shiftQRReprint, .erasePanicLogs:
            return .actions
        case .backupAndImageLibrary, .deploySyncAndMasterDrive, .hostContentCacheControl, .settingsAndBenchConfig, .permissionsAndUpdates:
            return .delegatedAdmin
        }
    }

    var displayName: String {
        switch self {
        case .tdmRestore: return "Intel Target Disk Restore (⌘2)"
        case .intelT2DFU: return "Intel T2 DFU Restore (⌘3)"
        case .appleSilicon: return "Apple Silicon DFU & OOBE (⌘4)"
        case .restoreImages: return "Restore Images Library (⌘5, Read-Only)"
        case .modelRules: return "Model Rules Catalog (⌘6)"
        case .auditHistory: return "Audit History & QC Reports (⌘7)"
        case .liveConsole: return "Live Console Output"
        case .runRestore: return "Erase & Restore Execution (TDM / T2 / M-Series)"
        case .clearDataSysprep: return "Clear Data / Sysprep (OOBE → \"Hello\")"
        case .internetRecoveryRescue: return "Internet Recovery Rescue (⇧⌘R)"
        case .appleSiliconVDM: return "1-Click USB-PD VDM DFU / Restart"
        case .shiftQRReprint: return "My Shift Today QR / QC PDF Reprint"
        case .erasePanicLogs: return "Panic Log Scanner & Eraser (TDM + OOBE)"
        case .backupAndImageLibrary: return "Backup & Image Library Mutations (Capture / Download / Delete)"
        case .deploySyncAndMasterDrive: return "Deploy, Two-Way Sync & Master Bench Drive"
        case .hostContentCacheControl: return "Host OS Content Cache Control"
        case .settingsAndBenchConfig: return "Settings, Webhooks & Bench Port Labels"
        case .permissionsAndUpdates: return "Permissions, Zero-Prompt & App Updates"
        }
    }

    var shortLabel: String {
        switch self {
        case .tdmRestore: return "TDM"
        case .intelT2DFU: return "T2 DFU"
        case .appleSilicon: return "M-Series"
        case .restoreImages: return "Images"
        case .modelRules: return "Rules"
        case .auditHistory: return "Audit"
        case .liveConsole: return "Console"
        case .runRestore: return "Restore"
        case .clearDataSysprep: return "Clear Data"
        case .internetRecoveryRescue: return "Rescue"
        case .appleSiliconVDM: return "VDM"
        case .shiftQRReprint: return "Shift QC"
        case .erasePanicLogs: return "Panic Eraser"
        case .backupAndImageLibrary: return "Backup/Lib"
        case .deploySyncAndMasterDrive: return "Deploy/Sync"
        case .hostContentCacheControl: return "OS Cache"
        case .settingsAndBenchConfig: return "Settings"
        case .permissionsAndUpdates: return "Perms/Updates"
        }
    }

    var detailDescription: String {
        switch self {
        case .tdmRestore: return "Access the Intel Target Disk Mode restore workbench."
        case .intelT2DFU: return "Access the Intel T2 BridgeOS DFU restore & revive workbench."
        case .appleSilicon: return "Access the Apple Silicon (M1–M5) DFU, OOBE & read-only Cache status workbench."
        case .restoreImages: return "Browse and select cached local .dmg and .ipsw restore images."
        case .modelRules: return "Inspect the Intel & Apple Silicon model compatibility catalog."
        case .auditHistory: return "View full multi-technician audit history, two-stage tickets, and PDF QC exports."
        case .liveConsole: return "Open the live command & cfgutil terminal output stream."
        case .runRestore: return "Start Erase & Restore and DFU Restore/Revive jobs on connected Macs."
        case .clearDataSysprep: return "Run Clear Data / Sysprep (TDM) and Clean User Data (Apple Silicon OOBE)."
        case .internetRecoveryRescue: return "Use the guided Internet Recovery Rescue wizard (⇧⌘R)."
        case .appleSiliconVDM: return "Trigger 1-click USB-PD VDM Put Mac into DFU and Restart Target Mac."
        case .shiftQRReprint: return "Reprint QR stickers and export QC PDFs for the user's own shift completions."
        case .erasePanicLogs: return "Scan and permanently erase macOS & T2 kernel panic logs on TDM and OOBE Macs (Admin-only by default)."
        case .backupAndImageLibrary: return "Create Golden Master backups, download IPSWs/DMGs, import, verify, or delete library images."
        case .deploySyncAndMasterDrive: return "Deploy CLI/App to drives, run Two-Way Sync, and build Master Multi-Boot Drives."
        case .hostContentCacheControl: return "Start, stop, bind, warm, move, or reset Host macOS Content Caching."
        case .settingsAndBenchConfig: return "Edit Completion Webhooks, Thermal Printer, Bench Port Labels, and App Settings."
        case .permissionsAndUpdates: return "Manage Full Disk Access, Bench Signer, Zero-Prompt Runner, and App Updates."
        }
    }

    static let standardDefaults: Set<AppFunctionPermission> = [
        .tdmRestore,
        .intelT2DFU,
        .appleSilicon,
        .restoreImages,
        .runRestore,
        .clearDataSysprep,
        .internetRecoveryRescue,
        .appleSiliconVDM,
        .shiftQRReprint
    ]

    static let allPermissions: Set<AppFunctionPermission> = Set(allCases)

    static func permissions(in category: AppPermissionCategory) -> [AppFunctionPermission] {
        allCases.filter { $0.category == category }
    }
}

nonisolated enum AppUserPermissionPreset: String, CaseIterable, Identifiable, Sendable {
    case standardBenchTech
    case intelTDMOnly
    case dfuSpecialist
    case seniorQCTech

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standardBenchTech: return "Standard Bench Tech (Default)"
        case .intelTDMOnly: return "Intel TDM Specialist"
        case .dfuSpecialist: return "DFU Specialist (T2 + M-Series)"
        case .seniorQCTech: return "Senior QC Tech (+ Panic Eraser & Audit)"
        }
    }

    var subtitle: String {
        switch self {
        case .standardBenchTech: return "TDM, T2 DFU, M-Series DFU/OOBE, Restore Images, Clear Data, Rescue, VDM, Shift QC"
        case .intelTDMOnly: return "Intel TDM Restore, Clear Data, Restore Images, Rescue & Shift QC only"
        case .dfuSpecialist: return "Intel T2 DFU, Apple Silicon DFU/OOBE, VDM, Restore Images & Shift QC"
        case .seniorQCTech: return "Standard Bench Tech + Panic Log Eraser + Audit History + Model Rules + Console"
        }
    }

    var permissions: Set<AppFunctionPermission> {
        switch self {
        case .standardBenchTech:
            return AppFunctionPermission.standardDefaults
        case .intelTDMOnly:
            return [.tdmRestore, .restoreImages, .runRestore, .clearDataSysprep, .internetRecoveryRescue, .shiftQRReprint]
        case .dfuSpecialist:
            return [.intelT2DFU, .appleSilicon, .restoreImages, .runRestore, .clearDataSysprep, .appleSiliconVDM, .shiftQRReprint]
        case .seniorQCTech:
            return AppFunctionPermission.standardDefaults.union([.erasePanicLogs, .auditHistory, .modelRules, .liveConsole])
        }
    }
}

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

    var defaultPermissions: Set<AppFunctionPermission> {
        switch self {
        case .admin:
            return AppFunctionPermission.allPermissions
        case .standard:
            return AppFunctionPermission.standardDefaults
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
    /// Optional per-user permission overrides (for `.standard` users). When `nil`, omitted from JSON
    /// to remain 100% HMAC-SHA256 compatible with legacy user stores and inherit `role.defaultPermissions`.
    var customPermissions: Set<AppFunctionPermission>?

    init(
        id: UUID,
        username: String,
        displayName: String,
        role: AppUserRole,
        isActive: Bool,
        mustChangePassword: Bool,
        passwordSaltBase64: String,
        passwordHashBase64: String,
        iterations: Int,
        createdAt: Date,
        lastLoginAt: Date?,
        customPermissions: Set<AppFunctionPermission>? = nil
    ) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.role = role
        self.isActive = isActive
        self.mustChangePassword = mustChangePassword
        self.passwordSaltBase64 = passwordSaltBase64
        self.passwordHashBase64 = passwordHashBase64
        self.iterations = iterations
        self.createdAt = createdAt
        self.lastLoginAt = lastLoginAt
        self.customPermissions = customPermissions
    }

    var normalizedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var effectiveDisplayName: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? username : trimmed
    }

    var effectivePermissions: Set<AppFunctionPermission> {
        if role == .admin {
            return AppFunctionPermission.allPermissions
        }
        return customPermissions ?? role.defaultPermissions
    }

    var hasCustomPermissions: Bool {
        guard role != .admin, let custom = customPermissions else { return false }
        return custom != role.defaultPermissions
    }

    func hasPermission(_ permission: AppFunctionPermission) -> Bool {
        if role == .admin { return true }
        return effectivePermissions.contains(permission)
    }

    var allowedSections: [AppSection] {
        if role == .admin {
            return AppSection.allCases
        }
        let perms = effectivePermissions
        var sections: [AppSection] = [.dashboard]
        if perms.contains(.tdmRestore) { sections.append(.tdmRestore) }
        if perms.contains(.intelT2DFU) { sections.append(.intelT2DFU) }
        if perms.contains(.appleSilicon) { sections.append(.appleSilicon) }
        if perms.contains(.backupAndImageLibrary) {
            sections.append(.backupAndImages)
        } else if perms.contains(.restoreImages) {
            sections.append(.restoreImages)
        }
        if perms.contains(.modelRules) { sections.append(.modelRules) }
        if perms.contains(.auditHistory) { sections.append(.auditHistory) }
        if perms.contains(.permissionsAndUpdates) {
            sections.append(.permissions)
            sections.append(.updates)
        }
        if perms.contains(.settingsAndBenchConfig) {
            sections.append(.settings)
        }
        return sections
    }

    func canAccess(_ section: AppSection) -> Bool {
        if role == .admin { return true }
        if section == .userManagement { return false }
        if section == .restoreImages && effectivePermissions.contains(.backupAndImageLibrary) {
            return true
        }
        return allowedSections.contains(section)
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
