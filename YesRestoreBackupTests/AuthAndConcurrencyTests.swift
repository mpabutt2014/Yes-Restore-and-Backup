//
//  AuthAndConcurrencyTests.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation
import Testing
@testable import YesRestoreBackup

@Suite("Authentication, RBAC & User Management")
struct AuthAndRBACTests {

    private static let testHMACSecret = Data("YesRestoreBackup-UnitTest-HMAC32".utf8)

    @MainActor
    private func makeIsolatedAuthController() -> (controller: AppAuthController, storageURL: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YesRestoreAuthTests-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("users.json")
        let secret = Self.testHMACSecret
        let controller = AppAuthController(storageURL: url, hmacKeyProvider: { secret })
        return (controller, url)
    }

    @Test @MainActor
    func defaultSeedAdminEnforcesFirstLoginPasswordChange() throws {
        let (auth, url) = makeIsolatedAuthController()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(auth.isAuthenticated == false)
        #expect(auth.isDefaultSeedAdminPendingSetup == true)
        #expect(auth.users.count == 1)
        #expect(auth.users.first?.username == AppAuthController.defaultSeedAdminUsername)
        #expect(auth.users.first?.mustChangePassword == true)

        // First login with seed password must require password change before authenticating
        let outcome = try auth.login(
            username: AppAuthController.defaultSeedAdminUsername,
            password: AppAuthController.defaultSeedAdminPassword
        )
        if case .mustChangePassword(let pending) = outcome {
            #expect(pending.username == "admin")
        } else {
            Issue.record("Expected .mustChangePassword for default seeded admin")
        }
        #expect(auth.isAuthenticated == false)
        #expect(auth.pendingPasswordChangeUser?.username == "admin")

        // Reusing temporary password must fail
        #expect(throws: AppAuthError.sameAsTemporaryPassword) {
            try auth.completeForcedPasswordChange(
                newPassword: AppAuthController.defaultSeedAdminPassword,
                confirmPassword: AppAuthController.defaultSeedAdminPassword
            )
        }

        // Mismatched confirmation must fail
        #expect(throws: AppAuthError.passwordMismatch) {
            try auth.completeForcedPasswordChange(
                newPassword: "StrongPassword#2026",
                confirmPassword: "DifferentPassword#2026"
            )
        }

        // Valid new password completes setup and signs in as Admin
        try auth.completeForcedPasswordChange(
            newPassword: "StrongPassword#2026",
            confirmPassword: "StrongPassword#2026"
        )
        #expect(auth.isAuthenticated == true)
        #expect(auth.isAdmin == true)
        #expect(auth.isDefaultSeedAdminPendingSetup == false)
        #expect(auth.pendingPasswordChangeUser == nil)

        // Reloading from disk verifies PBKDF2 hash + HMAC persistence
        let secret = Self.testHMACSecret
        let reloaded = AppAuthController(storageURL: url, hmacKeyProvider: { secret })
        #expect(reloaded.storeTamperWarning == nil)
        #expect(reloaded.isDefaultSeedAdminPendingSetup == false)
        let secondOutcome = try reloaded.login(username: "admin", password: "StrongPassword#2026")
        if case .authenticated(let user) = secondOutcome {
            #expect(user.role == .admin)
        } else {
            Issue.record("Expected .authenticated after reload with updated password")
        }
    }

    @Test @MainActor
    func standardUserRBACCapabilitiesAndSectionLocking() throws {
        let (auth, url) = makeIsolatedAuthController()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        // Setup admin
        _ = try auth.login(username: "admin", password: AppAuthController.defaultSeedAdminPassword)
        try auth.completeForcedPasswordChange(newPassword: "AdminStrong!99", confirmPassword: "AdminStrong!99")

        // Create Standard User
        let tech = try auth.createUser(
            username: "tech01",
            displayName: "Bench Tech 01",
            password: "TechPass!2026",
            confirmPassword: "TechPass!2026",
            role: .standard,
            mustChangePassword: false
        )
        #expect(tech.role == .standard)

        // Switch to Standard User
        auth.logout()
        #expect(auth.isAuthenticated == false)

        let outcome = try auth.login(username: "tech01", password: "TechPass!2026")
        if case .authenticated(let loggedIn) = outcome {
            #expect(loggedIn.username == "tech01")
            #expect(loggedIn.role == .standard)
        } else {
            Issue.record("Expected direct authentication for standard user with mustChangePassword=false")
        }

        #expect(auth.isAdmin == false)
        #expect(auth.isStandardUser == true)
        #expect(auth.visibleSections == [.dashboard, .tdmRestore, .intelT2DFU, .appleSilicon])

        // Allowed restore sections
        #expect(auth.canAccess(.dashboard) == true)
        #expect(auth.canAccess(.tdmRestore) == true)
        #expect(auth.canAccess(.intelT2DFU) == true)
        #expect(auth.canAccess(.appleSilicon) == true)

        // Blocked admin-only sections (including Backup & Images and User Management)
        #expect(auth.canAccess(.backupAndImages) == false)
        #expect(auth.canAccess(.modelRules) == false)
        #expect(auth.canAccess(.auditHistory) == false)
        #expect(auth.canAccess(.userManagement) == false)
        #expect(auth.canAccess(.permissions) == false)
        #expect(auth.canAccess(.updates) == false)
        #expect(auth.canAccess(.settings) == false)

        // Role capabilities
        #expect(AppUserRole.standard.canViewConsole == false)
        #expect(AppUserRole.standard.canRunBackup == false)
        #expect(AppUserRole.standard.canManageUsers == false)
        #expect(AppUserRole.standard.canUseAdvancedControls == false)
        #expect(AppUserRole.admin.canViewConsole == true)
        #expect(AppUserRole.admin.canRunBackup == true)
        #expect(AppUserRole.admin.canManageUsers == true)

        // Standard User must be blocked from all Admin CRUD methods
        #expect(throws: AppAuthError.unauthorized) {
            try auth.createUser(
                username: "sneaky",
                displayName: "Sneaky",
                password: "Password123",
                confirmPassword: "Password123",
                role: .admin
            )
        }
        #expect(throws: AppAuthError.unauthorized) {
            try auth.updateUserRole(userID: tech.id, newRole: .admin)
        }
        #expect(throws: AppAuthError.unauthorized) {
            try auth.setUserActive(userID: tech.id, isActive: false)
        }
        #expect(throws: AppAuthError.unauthorized) {
            try auth.resetUserPassword(
                userID: tech.id,
                newPassword: "NewPassword123",
                confirmPassword: "NewPassword123",
                forceChangeOnNextLogin: false
            )
        }
        #expect(throws: AppAuthError.unauthorized) {
            try auth.deleteUser(userID: tech.id)
        }
    }

    @Test @MainActor
    func adminCRUDAndLastAdminSelfProtection() throws {
        let (auth, url) = makeIsolatedAuthController()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        _ = try auth.login(username: "admin", password: AppAuthController.defaultSeedAdminPassword)
        try auth.completeForcedPasswordChange(newPassword: "AdminStrong!99", confirmPassword: "AdminStrong!99")
        let adminID = try #require(auth.currentUser?.id)

        // Last-admin and self-protection guards
        #expect(throws: AppAuthError.cannotModifyLastAdmin) {
            try auth.updateUserRole(userID: adminID, newRole: .standard)
        }
        #expect(throws: AppAuthError.cannotModifySelf) {
            try auth.setUserActive(userID: adminID, isActive: false)
        }
        #expect(throws: AppAuthError.cannotModifySelf) {
            try auth.deleteUser(userID: adminID)
        }

        // Create second user, promote to Admin, disable, reset password, delete
        let user = try auth.createUser(
            username: "tech02",
            displayName: "Tech Two",
            password: "InitialPassword1",
            confirmPassword: "InitialPassword1",
            role: .standard
        )

        // Duplicate username (case-insensitive) rejected
        #expect(throws: AppAuthError.duplicateUsername("TECH02")) {
            try auth.createUser(
                username: "TECH02",
                displayName: "Dup",
                password: "Password123",
                confirmPassword: "Password123",
                role: .standard
            )
        }

        try auth.updateUserRole(userID: user.id, newRole: .admin)
        #expect(auth.activeAdminCount == 2)

        try auth.setUserActive(userID: user.id, isActive: false)
        #expect(auth.activeAdminCount == 1)

        // Disabled account cannot log in
        auth.logout()
        #expect(throws: AppAuthError.accountDisabled) {
            try auth.login(username: "tech02", password: "InitialPassword1")
        }

        // Re-sign in as Admin, re-enable and force password reset
        _ = try auth.login(username: "admin", password: "AdminStrong!99")
        try auth.setUserActive(userID: user.id, isActive: true)
        try auth.resetUserPassword(
            userID: user.id,
            newPassword: "TempReset!2026",
            confirmPassword: "TempReset!2026",
            forceChangeOnNextLogin: true
        )

        // Verify forced password change triggers on next login
        auth.logout()
        let resetOutcome = try auth.login(username: "tech02", password: "TempReset!2026")
        if case .mustChangePassword(let pending) = resetOutcome {
            #expect(pending.username == "tech02")
        } else {
            Issue.record("Expected .mustChangePassword after admin password reset")
        }
        auth.cancelForcedPasswordChange()

        // Admin deletes tech02
        _ = try auth.login(username: "admin", password: "AdminStrong!99")
        try auth.deleteUser(userID: user.id)
        #expect(auth.users.count == 1)
    }

    @Test @MainActor
    func rateLimitingAndHMACTamperDetection() throws {
        let (auth, url) = makeIsolatedAuthController()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        // 5 failed attempts trigger lockout
        for _ in 0..<5 {
            #expect(throws: AppAuthError.invalidCredentials) {
                try auth.login(username: "admin", password: "WrongPassword!")
            }
        }
        #expect(auth.lockoutUntil != nil)
        do {
            _ = try auth.login(username: "admin", password: AppAuthController.defaultSeedAdminPassword)
            Issue.record("Expected rateLimited error after 5 failed attempts")
        } catch let err as AppAuthError {
            if case .rateLimited(let seconds) = err {
                #expect(seconds > 0)
            } else {
                Issue.record("Expected .rateLimited, got \(err)")
            }
        }

        // Tamper with users.json on disk and reload
        var rawJSON = try String(contentsOf: url, encoding: .utf8)
        rawJSON = rawJSON.replacingOccurrences(of: "\"Administrator\"", with: "\"TamperedName\"")
        try rawJSON.write(to: url, atomically: true, encoding: .utf8)

        let secret = Self.testHMACSecret
        let tamperedAuth = AppAuthController(storageURL: url, hmacKeyProvider: { secret })
        #expect(tamperedAuth.storeTamperWarning != nil)
        #expect(throws: AppAuthError.storeTampered) {
            try tamperedAuth.login(username: "admin", password: AppAuthController.defaultSeedAdminPassword)
        }
    }

    @Test
    func auditCSVOperatorStampingIsIdempotent() {
        let rawRow = "\"2026-12-24T10:00:00Z\",\"TDM\",\"C02XYZ123456\",\"MacBookPro16,1\",\"MacBook Pro 16\",\"Intel\",\"16\",\"512GB\",\"Verified\",\"120\",\"Sequoia.dmg\",\"macOS 15\",\"420\",\"SUCCESS\",\"Restore OK\""
        let stamped = AuditAndSyncService.stampOperator("tech01", intoCSVRow: rawRow)
        #expect(stamped.contains("Restore OK | Operator=tech01"))

        // Second stamp must not duplicate Operator=
        let stampedAgain = AuditAndSyncService.stampOperator("admin", intoCSVRow: stamped)
        #expect(stampedAgain.contains("Operator=tech01"))
        #expect(!stampedAgain.contains("Operator=admin"))
    }
}

@Suite("Simultaneous Concurrency & Security Regressions")
struct ConcurrencyAndSecurityRegressionTests {

    @Test @MainActor
    func logoutPreservesRunningJobsAndRoleNavigationLocksStandardUsers() throws {
        let controller = AppController()

        // Authenticate default admin and create a Standard User
        _ = try controller.auth.login(username: "admin", password: AppAuthController.defaultSeedAdminPassword)
        try controller.auth.completeForcedPasswordChange(newPassword: "AdminStrong!99", confirmPassword: "AdminStrong!99")
        _ = try controller.auth.createUser(
            username: "tech_bench",
            displayName: "Bench Operator",
            password: "BenchUser!2026",
            confirmPassword: "BenchUser!2026",
            role: .standard,
            mustChangePassword: false
        )

        // Simulate simultaneous Intel TDM restore + TDM backup on two distinct disks
        let tdmJob = ParallelJobState(
            id: UUID(),
            category: .tdmRestore,
            resourceKey: "disk4",
            targetDiskID: "disk4",
            title: "TDM Restore -> disk4",
            currentStep: "Restoring APFS blocks...",
            progress: 0.45,
            isRunning: true,
            isDryRun: false,
            didFail: false,
            lastResultMessage: nil,
            startedAt: Date(),
            completedAt: nil,
            consoleLines: [],
            savedLogURL: nil
        )
        controller.jobs = [tdmJob]
        #expect(controller.hasRunningJob == true)
        #expect(controller.hasRunningLibraryWriterJob == false)
        #expect(controller.runningTargetDiskIDs == ["disk4"])

        let backupJob = ParallelJobState(
            id: UUID(),
            category: .backup,
            resourceKey: "disk5s1",
            targetDiskID: "disk5",
            title: "Backup -> Sequoia.dmg",
            currentStep: "Capturing SSV image...",
            progress: 0.25,
            isRunning: true,
            isDryRun: false,
            didFail: false,
            lastResultMessage: nil,
            startedAt: Date(),
            completedAt: nil,
            consoleLines: [],
            savedLogURL: nil
        )
        controller.jobs.append(backupJob)
        #expect(controller.runningJobsCount == 2)
        #expect(controller.hasRunningLibraryWriterJob == true)
        #expect(controller.runningTargetDiskIDs == ["disk4", "disk5"])

        // Logout must lock UI without cancelling running background operations
        controller.selectedSection = .backupAndImages
        controller.dryRunMode = true
        controller.appleSilicon.selectedTab = .oobeDataClear
        controller.logoutCurrentUser()

        #expect(controller.auth.isAuthenticated == false)
        #expect(controller.runningJobsCount == 2)
        #expect(controller.hasAnyActiveOperation == true)

        // Signing in as Standard User snaps out of Admin-only tabs/sections and disables Dry-Run
        _ = try controller.auth.login(username: "tech_bench", password: "BenchUser!2026")
        controller.enforceRoleNavigation()
        #expect(controller.selectedSection == .dashboard)
        #expect(controller.dryRunMode == false)
        #expect(controller.appleSilicon.selectedTab == .dfuRestore)
        #expect(controller.runningJobsCount == 2)
    }

    @Test
    func sshArgumentsUseDoubleDashAndRejectFlagInjection() {
        let args = AppleSiliconOOBEService.buildRemoteSSHArguments(
            host: "169.254.10.20",
            adminUser: "tech",
            remoteCommand: "uname -m"
        )
        #expect(args.contains("--"))
        if let sepIdx = args.firstIndex(of: "--") {
            #expect(args[sepIdx + 1] == "tech@169.254.10.20")
            #expect(args[sepIdx + 2] == "uname -m")
        } else {
            Issue.record("Missing '--' option separator before SSH target")
        }

        #expect(AppleSiliconOOBEService.validateRemoteTargetHost("-oProxyCommand=id").allowed == false)
        #expect(AppleSiliconOOBEService.validateRemoteTargetHost("169.254.1.2\necho pwn").allowed == false)
        #expect(AppleSiliconOOBEService.validateRemoteTargetHost("host with spaces").allowed == false)
        #expect(AppleSiliconOOBEService.validateRemoteTargetHost("127.0.0.1").allowed == false)
        #expect(AppleSiliconOOBEService.validateRemoteTargetHost("169.254.10.20").allowed == true)
    }

    @Test
    func zeroPromptRunnerEnforcesWhitelistHeaderAndBundleIdentifier() {
        let script = ZeroPromptAuthService.runnerScriptContent()
        #expect(script.contains(ZeroPromptAuthService.whitelistedScriptHeader))
        #expect(script.contains("com.muzammal.yes-restore-backup"))
        #expect(script.contains("reject_path_traversal"))
        #expect(script.contains("codesign --verify --strict"))
    }

    @Test
    func appUpdateSHA256ParserSupportsFilenamesWithSpaces() {
        let expected = String(repeating: "a", count: 64)
        let sums = """
        \(expected)  Yes Restore & Backup-2.8.0.zip
        \(String(repeating: "b", count: 64)) *Other Archive.dmg
        """
        let parsed = AppUpdateService.parseSHA256FromSums(sums, matchingFileName: "Yes Restore & Backup-2.8.0.zip")
        #expect(parsed == expected)

        let parsedStar = AppUpdateService.parseSHA256FromSums(sums, matchingFileName: "Other Archive.dmg")
        #expect(parsedStar == String(repeating: "b", count: 64))
    }

    @Test
    func amRestoreECIDNormalizationHandlesDecimalAndZeroPaddedHex() {
        #expect(AMRestoreLiveLogParser.normalizedECIDHex("255") == "FF")
        #expect(AMRestoreLiveLogParser.normalizedECIDHex("0x0001A2B3") == "1A2B3")
        #expect(AMRestoreLiveLogParser.normalizedECIDHex("0000123456789012") == "123456789012")
    }

    @Test
    func bundledSysprepRejectsReservedUsersCaseInsensitively() throws {
        let appBundle = Bundle(for: AppController.self)
        let sysprepURL = try #require(appBundle.url(forResource: "sysprep", withExtension: "sh"))
        let content = try String(contentsOf: sysprepURL, encoding: .utf8)
        #expect(content.contains("TEMP_USER_LOWER=\"${TEMP_USER:l}\""))
        #expect(content.contains("\"$TEMP_USER_LOWER\" == \"shared\""))
        #expect(content.contains("\"$TEMP_USER_LOWER\" == \"guest\""))

        for reserved in ["Shared", "ROOT", "Guest"] {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = [sysprepURL.path, "--user", reserved, "--dry-run", "--yes"]
            let errPipe = Pipe()
            proc.standardOutput = Pipe()
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            #expect(proc.terminationStatus != 0)
            #expect(errText.contains("Refusing unsafe or system username"))
        }
    }
}
