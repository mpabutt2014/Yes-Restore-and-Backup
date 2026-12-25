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
        #expect(auth.visibleSections == [.dashboard, .tdmRestore, .intelT2DFU, .appleSilicon, .restoreImages])

        // Allowed restore & read-only image sections
        #expect(auth.canAccess(.dashboard) == true)
        #expect(auth.canAccess(.tdmRestore) == true)
        #expect(auth.canAccess(.intelT2DFU) == true)
        #expect(auth.canAccess(.appleSilicon) == true)
        #expect(auth.canAccess(.restoreImages) == true)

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
        #expect(AppUserRole.standard.canSelectRestoreImages == true)
        #expect(AppUserRole.standard.canRunClearData == true)
        #expect(AppUserRole.standard.canUseInternetRecoveryRescue == true)
        #expect(AppUserRole.standard.canModifyImageLibrary == false)
        #expect(AppUserRole.standard.canUseHostContentCache == false)
        #expect(AppUserRole.admin.canViewConsole == true)
        #expect(AppUserRole.admin.canRunBackup == true)
        #expect(AppUserRole.admin.canManageUsers == true)
        #expect(AppUserRole.admin.canModifyImageLibrary == true)
        #expect(AppUserRole.admin.canUseHostContentCache == true)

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
        controller.preferredTDMOverrideImageID = "Sequoia.dmg"
        controller.appleSilicon.selectedTab = .noDFUHostCache
        controller.logoutCurrentUser()

        #expect(controller.auth.isAuthenticated == false)
        #expect(controller.preferredTDMOverrideImageID == nil)
        #expect(controller.runningJobsCount == 2)
        #expect(controller.hasAnyActiveOperation == true)

        // Signing in as Standard User snaps out of Admin-only tabs/sections and disables Dry-Run
        _ = try controller.auth.login(username: "tech_bench", password: "BenchUser!2026")
        controller.enforceRoleNavigation()
        #expect(controller.selectedSection == .dashboard)
        #expect(controller.dryRunMode == false)
        #expect(controller.appleSilicon.selectedTab == .dfuRestore)
        #expect(controller.runningJobsCount == 2)

        // Standard Users retain access to Restore Images and Apple Silicon Clean User Data (OOBE)
        controller.selectedSection = .restoreImages
        controller.appleSilicon.selectedTab = .oobeDataClear
        controller.enforceRoleNavigation()
        #expect(controller.selectedSection == .restoreImages)
        #expect(controller.appleSilicon.selectedTab == .oobeDataClear)
    }

    @Test @MainActor
    func appleSiliconSharedIPSWSelectionAndSyncFallback() {
        let controller = AppController()
        let mSeries = controller.appleSilicon

        #expect(mSeries.selectedIPSWID == AppleSiliconController.appleLatestIPSWToken)
        #expect(mSeries.selectedLocalIPSW == nil)

        let fakeURL = URL(fileURLWithPath: "/tmp/UniversalMac_15.5_24F74_Restore.ipsw")
        let fakeIPSW = IPSWImageInfo(
            id: fakeURL.path,
            fileURL: fakeURL,
            fileName: fakeURL.lastPathComponent,
            sizeBytes: 15_000_000_000,
            modifiedDate: Date(),
            productVersion: "15.5",
            buildVersion: "24F74",
            supportedProductTypes: ["Mac15,12", "Mac16,1"],
            isValidManifest: true
        )
        mSeries.localIPSWs = [fakeIPSW]
        mSeries.syncSelectedIPSWAfterScan()
        #expect(mSeries.selectedIPSWID == fakeIPSW.id)
        #expect(mSeries.selectedLocalIPSW?.id == fakeIPSW.id)

        // Removing the selected IPSW falls back cleanly to Apple Online Latest
        mSeries.localIPSWs = []
        mSeries.syncSelectedIPSWAfterScan()
        #expect(mSeries.selectedIPSWID == AppleSiliconController.appleLatestIPSWToken)
        #expect(mSeries.selectedLocalIPSW == nil)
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
// MARK: - Permanent Full Disk Access (Local Bench Signer) Tests

@Suite("Permanent Full Disk Access & Bench Signer Tests")
struct PermanentFDABenchSignerTests {

    private func assertValidZshSyntax(_ script: String, label: String) throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("yesrb-zsh-check-\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try script.write(to: tmp, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-n", tmp.path]
        let errPipe = Pipe()
        proc.standardOutput = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(proc.terminationStatus == 0, "\(label) failed zsh syntax check: \(errText)")
    }

    @Test
    func codesignDetailsParserDistinguishesAdHocBenchSignerDeveloperIDAndUnsigned() {
        let adHocOut = """
        Executable=/Applications/Yes Restore & Backup.app/Contents/MacOS/Yes Restore & Backup
        Identifier=com.muzammal.yes-restore-backup
        Signature=adhoc
        """
        let adHoc = BenchCodeSigningService.parseCodesignDetails(adHocOut, exitCode: 0)
        #expect(adHoc.kind == .adHoc)
        #expect(adHoc.authority == nil)

        let benchOut = """
        Identifier=com.muzammal.yes-restore-backup
        Authority=Yes Restore & Backup Bench Signer
        """
        let bench = BenchCodeSigningService.parseCodesignDetails(benchOut, exitCode: 0)
        #expect(bench.kind == .persistentBenchSigner)
        #expect(bench.authority == BenchCodeSigningService.certificateCommonName)

        let devIDOut = """
        Identifier=com.muzammal.yes-restore-backup
        Authority=Developer ID Application: Example Corp (TEAM123456)
        Authority=Developer ID Certification Authority
        """
        let devID = BenchCodeSigningService.parseCodesignDetails(devIDOut, exitCode: 0)
        #expect(devID.kind == .developerIDOrTrustedCert)
        #expect(devID.authority == "Developer ID Application: Example Corp (TEAM123456)")

        let unsigned = BenchCodeSigningService.parseCodesignDetails(
            "/tmp/App.app: code object is not signed at all",
            exitCode: 1
        )
        #expect(unsigned.kind == .unsigned)
        #expect(unsigned.authority == nil)
    }

    @Test
    func identityAndRequirementParsersValidateSHA1AndRejectUntrusted() {
        let validSHA = "0123456789ABCDEF0123456789ABCDEF01234567"
        let untrustedSHA = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        let securityOutput = """
          1) \(untrustedSHA) "Yes Restore & Backup Bench Signer" (CSSMERR_TP_NOT_TRUSTED)
          2) FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF "Some Other Cert"
          3) \(validSHA.lowercased()) "Yes Restore & Backup Bench Signer"
             2 valid identities found
        """
        #expect(BenchCodeSigningService.parseCodeSigningIdentitySHA1(securityOutput) == validSHA)
        #expect(BenchCodeSigningService.isValidCertSHA1(validSHA) == true)
        #expect(BenchCodeSigningService.isValidCertSHA1("short") == false)
        #expect(BenchCodeSigningService.isValidCertSHA1(String(repeating: "Z", count: 40)) == false)

        let reqOut = """
        Executable=/Applications/Yes Restore & Backup.app/Contents/MacOS/Yes Restore & Backup
        designated => identifier "com.muzammal.yes-restore-backup" and certificate leaf = H"\(validSHA)"
        """
        let parsedReq = BenchCodeSigningService.parseDesignatedRequirement(reqOut)
        #expect(parsedReq == BenchCodeSigningService.designatedRequirement(forCertSHA1: validSHA))
        #expect(parsedReq?.contains("cdhash") == false)

        let findCertOut = """
        SHA-256 hash: 123456
        SHA-1 hash: \(validSHA.lowercased())
        """
        #expect(BenchCodeSigningService.parseCertificateSHA1(findCertOut) == validSHA)

        #expect(BenchCodeSigningService.parseSIPStatus("System Integrity Protection status: enabled.") == true)
        #expect(BenchCodeSigningService.parseSIPStatus("System Integrity Protection status: disabled.") == false)
        #expect(BenchCodeSigningService.parseSIPStatus("") == true)
    }

    @Test
    func openSSLConfigAndAllGeneratedShellScriptsPassZshSyntaxValidation() throws {
        let cfg = BenchCodeSigningService.generateOpenSSLConfig()
        #expect(cfg.contains("CN = Yes Restore & Backup Bench Signer"))
        #expect(cfg.contains("extendedKeyUsage       = critical, codeSigning"))
        #expect(cfg.contains("keyUsage               = critical, digitalSignature"))

        let setupScript = BenchCodeSigningService.generateSetupScriptBody(
            appBundlePath: "/Applications/Yes Restore & Backup.app",
            tempDirPath: "/tmp/YesRestoreBenchSign-Test",
            openSSLConfigPath: "/tmp/YesRestoreBenchSign-Test/openssl.cnf",
            p12Password: "deadbeef01234567",
            upgradeRunnerSourcePath: "/tmp/YesRestoreBenchSign-Test/runner_upgrade.sh"
        )
        try assertValidZshSyntax(setupScript, label: "BenchCodeSigningService setup script")
        #expect(setupScript.contains("tccutil reset SystemPolicyAllFiles"))
        #expect(setupScript.contains("codesign --verify --deep --strict"))
        #expect(setupScript.contains("YES_PERMANENT_FDA_SETUP_OK"))

        let runnerScript = ZeroPromptAuthService.runnerScriptContent()
        try assertValidZshSyntax(runnerScript, label: "ZeroPromptAuthService runner script")
        #expect(runnerScript.contains("--supports-resign"))
        #expect(runnerScript.contains("--resign-app"))
        #expect(runnerScript.contains("YES_RESIGN_OK"))

        let validSHA = "0123456789ABCDEF0123456789ABCDEF01234567"
        let swapWithResign = AppUpdateService.buildSwapScriptBody(
            currentAppPath: "/Applications/Yes Restore & Backup.app",
            newAppPath: "/tmp/staging/Yes Restore & Backup.app",
            benchResignCertSHA1: validSHA
        )
        try assertValidZshSyntax(swapWithResign, label: "AppUpdateService bench-resign swap script")
        #expect(swapWithResign.contains(validSHA))
        #expect(swapWithResign.contains("--requirements"))
        #expect(swapWithResign.contains("codesign --verify --deep --strict"))
        #expect(swapWithResign.contains("rollback"))

        let swapStandard = AppUpdateService.buildSwapScriptBody(
            currentAppPath: "/Applications/Yes Restore & Backup.app",
            newAppPath: "/tmp/staging/Yes Restore & Backup.app",
            benchResignCertSHA1: nil
        )
        try assertValidZshSyntax(swapStandard, label: "AppUpdateService standard swap script")
        #expect(swapStandard.contains("com.apple.quarantine"))
    }

    @Test
    func generatedMDMPPPCMobileConfigIsValidPlistXML() throws {
        let validSHA = "0123456789ABCDEF0123456789ABCDEF01234567"
        let req = BenchCodeSigningService.designatedRequirement(forCertSHA1: validSHA)
        let xml = BenchCodeSigningService.generatePPPCMobileConfig(
            designatedRequirement: req,
            organizationName: "Yes & Co <Workshop>",
            topLevelUUID: "11111111-2222-3333-4444-555555555555",
            pppcPayloadUUID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        )
        #expect(xml.contains("com.apple.TCC.configuration-profile-policy"))
        #expect(xml.contains("SystemPolicyAllFiles"))
        #expect(xml.contains("SystemPolicyRemovableVolumes"))
        #expect(xml.contains("com.muzammal.yes-restore-backup"))
        #expect(xml.contains("Yes &amp; Co &lt;Workshop&gt;"))

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("yesrb-pppc-\(UUID().uuidString).mobileconfig")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try xml.write(to: tmp, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
        proc.arguments = ["-lint", tmp.path]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe
        try proc.run()
        proc.waitUntilExit()
        let lintOut = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(proc.terminationStatus == 0, "plutil -lint failed on generated .mobileconfig: \(lintOut)")
    }
}

// MARK: - Phase B, C1, C2, C3 Productivity, Analytics, Encrypted Roster & Telemetry Tests

@Suite("Bench Productivity, Analytics, Encrypted Roster & Hardware Telemetry Tests")
struct BenchProductivityAndTelemetryTests {

    private func makeSampleEntry(
        timestamp: String = "2026-12-24T10:15:00Z",
        mode: String = "TDM",
        serial: String = "C02ZK123MD6R",
        status: String = "SUCCESS",
        notes: String = "Verified | Operator=alex_tech"
    ) -> AuditLogEntry {
        AuditLogEntry(
            id: UUID(),
            timestamp: timestamp,
            mode: mode,
            serial: serial,
            modelID: "MacBookPro16,1",
            modelName: "MacBook Pro 16-inch (2019)",
            cpu: "Intel Core i9",
            ramGB: "16",
            ssd: "APPLE SSD AP0512N",
            smart: "Verified",
            batteryCycles: "112",
            image: "Sequoia_Master.dmg",
            osLabel: "macOS 15 Sequoia",
            durationSeconds: 310,
            status: status,
            notes: notes
        )
    }

    @Test
    func operatorAttributionAnalyticsAndFiltering() {
        let fixedNow = ISO8601DateFormatter().date(from: "2026-12-24T14:00:00Z") ?? Date()
        let e1 = makeSampleEntry(timestamp: "2026-12-24T10:00:00Z", status: "SUCCESS", notes: "Clean OOBE | Operator=alex_tech")
        let e2 = makeSampleEntry(timestamp: "2026-12-24T11:30:00Z", status: "FAILED", notes: "Cable unplugged | Operator=alex_tech")
        let e3 = makeSampleEntry(timestamp: "2026-12-20T09:00:00Z", status: "SUCCESS", notes: "Operator=sara_bench")
        let e4 = makeSampleEntry(timestamp: "2026-12-20T09:15:00Z", status: "SUCCESS", notes: "Legacy run without operator")

        #expect(e1.parsedOperator == "alex_tech")
        #expect(e1.notesWithoutOperator == "Clean OOBE")
        #expect(e3.parsedOperator == "sara_bench")
        #expect(e3.notesWithoutOperator.isEmpty)
        #expect(e4.parsedOperator == nil)
        #expect(e4.notesWithoutOperator == "Legacy run without operator")

        let operators = AuditAndSyncService.distinctOperators(entries: [e1, e2, e3, e4])
        #expect(operators == ["alex_tech", "sara_bench"])

        let stats = AuditAndSyncService.computeOperatorStats(entries: [e1, e2, e3, e4], now: fixedNow)
        #expect(stats.count == 2)
        #expect(stats[0].operatorName == "alex_tech")
        #expect(stats[0].totalCount == 2)
        #expect(stats[0].todayCount == 2)
        #expect(stats[0].successCount == 1)
        #expect(stats[0].passRatePercent == 50.0)
        #expect(stats[1].operatorName == "sara_bench")
        #expect(stats[1].totalCount == 1)
        #expect(stats[1].todayCount == 0)
        #expect(stats[1].passRatePercent == 100.0)

        let onlySara = AuditAndSyncService.filterEntries(
            [e1, e2, e3, e4],
            searchText: "",
            statusFilter: .all,
            dateFilter: .allTime,
            operatorFilter: "sara_bench",
            now: fixedNow
        )
        #expect(onlySara.count == 1)
        #expect(onlySara.first?.parsedOperator == "sara_bench")
    }

    @Test
    @MainActor
    func encryptedUserRosterRoundTripMergeAndWrongPassphraseRejection() throws {
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent("yesrb-roster-a-\(UUID().uuidString)", isDirectory: true)
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent("yesrb-roster-b-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let secretA = Data("BenchA-UnitTest-HMAC-Secret-0001".utf8)
        let secretB = Data("BenchB-UnitTest-HMAC-Secret-0002".utf8)
        let benchA = AppAuthController(
            storageURL: dirA.appendingPathComponent("users.json"),
            hmacKeyProvider: { secretA }
        )
        _ = try benchA.login(
            username: AppAuthController.defaultSeedAdminUsername,
            password: AppAuthController.defaultSeedAdminPassword
        )
        try benchA.completeForcedPasswordChange(
            newPassword: "StrongPassword!1",
            confirmPassword: "StrongPassword!1"
        )
        try benchA.createUser(
            username: "tech_one",
            displayName: "Tech One",
            password: "TechPassword!1",
            confirmPassword: "TechPassword!1",
            role: .standard,
            mustChangePassword: false
        )

        let exportedData = try benchA.exportEncryptedRoster(passphrase: "BenchTransfer!2026")
        #expect(!exportedData.isEmpty)

        // Wrong passphrase must fail cleanly
        #expect(throws: AppAuthError.self) {
            _ = try AppAuthCrypto.decryptUserRoster(data: exportedData, passphrase: "WrongPassword!999")
        }

        // Import onto a second independent bench with its own HMAC secret
        let benchB = AppAuthController(
            storageURL: dirB.appendingPathComponent("users.json"),
            hmacKeyProvider: { secretB }
        )
        _ = try benchB.login(
            username: AppAuthController.defaultSeedAdminUsername,
            password: AppAuthController.defaultSeedAdminPassword
        )
        try benchB.completeForcedPasswordChange(
            newPassword: "LocalPassword!2",
            confirmPassword: "LocalPassword!2"
        )
        let summary = try benchB.importEncryptedRoster(from: exportedData, passphrase: "BenchTransfer!2026", replaceExisting: false)
        #expect(summary.importedCount == 1)
        #expect(summary.totalUsersAfterImport == 2)

        // Imported user can log in immediately on Bench B using their original password
        benchB.logout()
        let outcome = try benchB.login(username: "tech_one", password: "TechPassword!1")
        if case .authenticated(let loggedIn) = outcome {
            #expect(loggedIn.username == "tech_one")
            #expect(loggedIn.role == .standard)
        } else {
            Issue.record("Expected imported standard user to authenticate directly on Bench B")
        }
    }

    @Test
    func serialBarcodeNormalizerStripsAppleBoxPrefixAndValidates() {
        #expect(SerialBarcodeNormalizer.normalize("SC02ZK123MD6R\n") == "C02ZK123MD6R")
        #expect(SerialBarcodeNormalizer.normalize("  sFVFZ9123L414  ") == "FVFZ9123L414")
        #expect(SerialBarcodeNormalizer.normalize("c02-zk123-md6r") == "C02ZK123MD6R")
        #expect(SerialBarcodeNormalizer.normalize("SM4ABCD1234") == "M4ABCD1234")
        #expect(SerialBarcodeNormalizer.isPlausibleAppleSerial("SC02ZK123MD6R") == true)
        #expect(SerialBarcodeNormalizer.isPlausibleAppleSerial("ABC") == false)
        #expect(SerialBarcodeNormalizer.isPlausibleAppleSerial("123456789012") == false)
    }

    @Test
    @MainActor
    func qcLabelAndCertificateGenerateValidPDFData() throws {
        let entry = makeSampleEntry()
        let payload = QCLabelGenerator.qrPayload(for: entry)
        #expect(payload.contains("YESRB|"))
        #expect(payload.contains("SN=C02ZK123MD6R"))
        #expect(payload.contains("TECH=alex_tech"))

        let qrImage = QCLabelGenerator.generateQRImage(from: payload)
        #expect(qrImage != nil)

        let labelPDF = try #require(QCLabelGenerator.generateThermalLabelPDFData(for: entry))
        let labelHeader = String(data: labelPDF.prefix(5), encoding: .ascii)
        #expect(labelHeader == "%PDF-")
        #expect(labelPDF.count > 1000)

        let certPDF = try #require(QCPDFReportGenerator.generatePDFData(for: entry))
        let certHeader = String(data: certPDF.prefix(5), encoding: .ascii)
        #expect(certHeader == "%PDF-")
        #expect(certPDF.count > 2000)
    }

    @Test
    func usbLinkSpeedDetectionFlagsSlowUSB2AndAcceptsFastLinks() {
        #expect(TDMHardwareFingerprintEngine.usbSpeedMbps(fromIOKitSpeedValue: 0) == 2)
        #expect(TDMHardwareFingerprintEngine.usbSpeedMbps(fromIOKitSpeedValue: 1) == 12)
        #expect(TDMHardwareFingerprintEngine.usbSpeedMbps(fromIOKitSpeedValue: 2) == 480)
        #expect(TDMHardwareFingerprintEngine.usbSpeedMbps(fromIOKitSpeedValue: 3) == 5_000)
        #expect(TDMHardwareFingerprintEngine.usbSpeedMbps(fromIOKitSpeedValue: 4) == 10_000)
        #expect(TDMHardwareFingerprintEngine.usbSpeedMbps(fromIOKitSpeedValue: 5) == 20_000)
        #expect(TDMHardwareFingerprintEngine.usbSpeedMbps(fromIOKitSpeedValue: 6) == 40_000)

        let usb2 = USBLinkSpeedInfo.fromMbps(480)
        #expect(usb2.isSlowUSB2 == true)
        #expect(usb2.label.contains("USB 2.0"))

        let usb3 = USBLinkSpeedInfo.fromMbps(10_000)
        #expect(usb3.isSlowUSB2 == false)
        #expect(usb3.label.contains("10 Gb/s"))

        let tb4 = USBLinkSpeedInfo.fromMbps(40_000)
        #expect(tb4.isSlowUSB2 == false)
        #expect(tb4.label.contains("40 Gb/s"))

        var active = ActiveJobState()
        active.throughputMBps = 1280.0
        #expect(active.formattedThroughput == "1.28 GB/s")
        active.throughputMBps = 420.4
        #expect(active.formattedThroughput == "420 MB/s")
    }

    @Test
    @MainActor
    func readyToUnplugBannerAndBarcodeSerialFlow() {
        let controller = AppController()
        controller.clearAllCompletedDevices()

        controller.recordCompletedDevice(
            deviceLabel: "MacBook Pro 16 (disk4)",
            modeLabel: "Intel TDM",
            detail: "macOS 15 Sequoia restored",
            succeeded: true
        )
        #expect(controller.completedReadyToUnplug.count == 1)
        #expect(controller.completedReadyToUnplug.first?.succeeded == true)

        if let firstID = controller.completedReadyToUnplug.first?.id {
            controller.dismissCompletedDevice(id: firstID)
        }
        #expect(controller.completedReadyToUnplug.isEmpty)

        let scanned = controller.applyScannedSerial("SC02ZK123MD6R\n")
        #expect(scanned == "C02ZK123MD6R")
        #expect(controller.lastScannedBarcodeSerial == "C02ZK123MD6R")
    }
}

@Suite("v3.0.0 Hardening, Controllers, Telemetry & Bench Features")
struct V3HardeningAndBenchTests {

    @Test
    func intelModelMinimumOSFloorsAreAccurate() {
        let catalog = ModelCatalogService().loadCatalog(from: Bundle(for: AppController.self))
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.modelIdentifier, $0) })

        if let mbp164 = byID["MacBookPro16,4"] {
            #expect(mbp164.minSupportedOSMinorVersion.major == 10)
            #expect(mbp164.minSupportedOSMinorVersion.minor == 15)
        }
        if let air81 = byID["MacBookAir8,1"] {
            #expect(air81.minSupportedOSMinorVersion.major == 10)
            #expect(air81.minSupportedOSMinorVersion.minor == 14)
        }
        if let mini81 = byID["Macmini8,1"] {
            #expect(mini81.minSupportedOSMinorVersion.major == 10)
            #expect(mini81.minSupportedOSMinorVersion.minor == 14)
        }
        if let imacPro = byID["iMacPro1,1"] {
            #expect(imacPro.minSupportedOSMinorVersion.major == 10)
            #expect(imacPro.minSupportedOSMinorVersion.minor == 13)
        }
    }

    @Test
    func precomputedConsoleLineSeverityClassifiesCorrectly() {
        let err = ConsoleLine(id: 1, text: "[ERROR] AMRestoreErrorDomain code 10")
        let warn = ConsoleLine(id: 2, text: "[WARN] USB 2.0 slow link detected")
        let ok = ConsoleLine(id: 3, text: "[DONE] Restore completed successfully")
        let step = ConsoleLine(id: 4, text: "[STEP 2/5] Flashing APFS container")
        let info = ConsoleLine(id: 5, text: "Reading volume metadata...")

        #expect(err.severity == .error)
        #expect(warn.severity == .warning)
        #expect(ok.severity == .success)
        #expect(step.severity == .milestone)
        #expect(info.severity == .info)
    }

    @Test
    @MainActor
    func crossTabBarcodeDispatchTokenDeliversAndConsumesOnce() {
        let controller = AppController()
        let normalized = controller.applyScannedSerial("SC02ZK123MD6R\n", targetSection: .tdmRestore)
        #expect(normalized == "C02ZK123MD6R")
        #expect(controller.pendingBarcodeDispatch?.serial == "C02ZK123MD6R")
        #expect(controller.pendingBarcodeDispatch?.targetSection == .tdmRestore)

        // Mismatched section must NOT consume the token
        #expect(controller.consumePendingBarcode(for: .auditHistory) == nil)
        #expect(controller.pendingBarcodeDispatch != nil)

        // Matching section consumes once and clears token
        #expect(controller.consumePendingBarcode(for: .tdmRestore) == "C02ZK123MD6R")
        #expect(controller.consumePendingBarcode(for: .tdmRestore) == nil)
    }

    @Test
    func hardwareQCSnapshotAndCompletionWebhookValidation() {
        let qc = HardwareQCSnapshot(
            smartStatus: "Verified",
            ssdMediaName: "APPLE SSD AP0512Q",
            ssdCapacityBytes: 500_000_000_000,
            batteryCycleCount: 42,
            batteryMaxCapacityPercent: 96,
            activationLockSummary: "Unlocked",
            capturedAt: Date()
        )
        #expect(qc.compactSummary.contains("SMART: Verified"))
        #expect(qc.compactSummary.contains("Battery: 96% (42 cyc)"))
        #expect(qc.compactSummary.contains("Lock: Unlocked"))

        var cfg = CompletionWebhookConfig.default
        cfg.endpointURL = "http://evil.example.com/hook"
        #expect(cfg.hasValidHTTPSURL == false)
        cfg.endpointURL = "http://localhost:8080/hook"
        #expect(cfg.hasValidHTTPSURL == true)
        cfg.endpointURL = "https://erp.example.com/api/restore-events"
        #expect(cfg.hasValidHTTPSURL == true)

        let entry = AuditLogEntry(
            id: UUID(),
            timestamp: "2026-12-24 19:00:00",
            mode: "Intel TDM Restore",
            serial: "C02ZK123MD6R",
            modelID: "MacBookPro16,1",
            modelName: "MacBook Pro 16",
            cpu: "Intel Core i9",
            ramGB: "16",
            ssd: "APPLE SSD AP0512Q",
            smart: "Verified",
            batteryCycles: "42",
            image: "Sequoia_15.4.dmg",
            osLabel: "macOS 15 Sequoia",
            durationSeconds: 312,
            status: "SUCCESS",
            notes: "SMART: Verified | Operator=tech1"
        )
        let payload = CompletionWebhookService.buildPayload(from: entry, hostMac: "Bench-Mac-1", hardwareQC: qc)
        #expect(payload.serial == "C02ZK123MD6R")
        #expect(payload.hardwareQC?.smartStatus == "Verified")
        #expect(payload.operatorUsername == "tech1")
    }

    @Test
    func deviceServiceLiveMonitorTracksOver4GiBWithout32BitWrap() {
        var parser = DeviceServiceUnifiedLogParser(
            targetKind: .appleSiliconMac,
            isRevive: false,
            expectedPayloadBytes: 15_000_000_000
        )
        _ = parser.consumeLogLine("12:00:00.000 D DeviceService: connected on %anri19")
        #expect(parser.discoveredInterface == "anri19")
        #expect(parser.isInRestoreOS == true)

        // Feed monotonically increasing 64-bit byte counters crossing the 4 GiB boundary
        _ = parser.consumeInterfaceSample(interfaceName: "anri19", txBytes: 1_000_000_000, sampleTime: 100.0)
        _ = parser.consumeInterfaceSample(interfaceName: "anri19", txBytes: 5_500_000_000, sampleTime: 110.0)
        #expect(parser.lastBytesTransferred >= 4_500_000_000)
        #expect(parser.lastSpeedMBps > 100.0)
    }

    @Test
    @MainActor
    func controllersInitializeCleanlyAndPersistDraftStates() {
        let app = AppController()
        app.tdmDraft.selectedDiskIDs.insert("disk9")
        app.tdmDraft.knownAutoHandledDiskIDs.insert("disk9")
        app.tdmDraft.perDiskSerialInputs["disk9"] = "C02ZK123MD6R"
        #expect(app.tdmDraft.selectedDiskIDs.contains("disk9"))
        #expect(app.tdmDraft.perDiskSerialInputs["disk9"] == "C02ZK123MD6R")

        let t2 = IntelT2DFUController()
        #expect(t2.jobs.isEmpty)
        #expect(t2.jobs.filter(\.isRunning).isEmpty)

        let mSeries = AppleSiliconController()
        #expect(mSeries.jobs.isEmpty)
        #expect(mSeries.jobs.filter(\.isRunning).isEmpty)

        let rescue = InternetRecoveryRescueController()
        #expect(rescue.isSheetPresented == false)
    }

    @Test
    func authServicePBKDF2IterationBoundsEnforced() {
        #expect(AppAuthCrypto.isValidPBKDF2Iterations(10_000) == false)
        #expect(AppAuthCrypto.isValidPBKDF2Iterations(AppAuthCrypto.minPBKDF2Iterations) == true)
        #expect(AppAuthCrypto.isValidPBKDF2Iterations(AppAuthCrypto.maxPBKDF2Iterations) == true)
        #expect(AppAuthCrypto.isValidPBKDF2Iterations(AppAuthCrypto.maxPBKDF2Iterations + 1) == false)
    }
}

@Suite("v3.1.0 No-DFU Cache, Zero-Prompt V3 & Bench Workflows")
struct V31NoDFUCacheAndBenchTests {

    @Test
    func zeroPromptRunnerV3ScriptHardeningAndBenchCacheConfig() throws {
        #expect(ZeroPromptAuthService.pingToken == "YES_ROOT_RUNNER_OK_V3")
        let script = ZeroPromptAuthService.runnerScriptContent()

        #expect(script.contains("YES_ROOT_RUNNER_OK_V3"))
        #expect(script.contains("configure-bench)"))
        #expect(script.contains("reset-datapath)"))
        #expect(script.contains("defaults write"))
        #expect(script.contains("_assetcache"))
        #expect(!script.contains("osascript"))

        // Asset Cache handler must use `defaults` + `_assetcache` ownership with zero PlistBuddy or osascript
        let cacheStart = try #require(script.range(of: "--asset-cache)")?.lowerBound)
        let cacheEnd = try #require(script.range(of: "--supports-resign)", range: cacheStart..<script.endIndex)?.lowerBound)
        let assetCacheSection = String(script[cacheStart..<cacheEnd])
        #expect(assetCacheSection.contains("configure-bench)"))
        #expect(assetCacheSection.contains("reset-datapath)"))
        #expect(assetCacheSection.contains("defaults write"))
        #expect(assetCacheSection.contains("_assetcache"))
        #expect(!assetCacheSection.contains("PlistBuddy"))
        #expect(!assetCacheSection.contains("osascript"))

        // Tick-count whitelist regex must permit both `ticks >= 15` and `cancel_ticks >= 17` while rejecting injection
        let tickRegexPattern = #"^elif \(\( (cancel_)?ticks >= [0-9]+ \)\); then$"#
        #expect(script.contains("re_ticks='\(tickRegexPattern)'"))
        let regex = try NSRegularExpression(pattern: tickRegexPattern)
        for validLine in ["elif (( ticks >= 15 )); then", "elif (( cancel_ticks >= 17 )); then"] {
            let range = NSRange(validLine.startIndex..., in: validLine)
            #expect(regex.firstMatch(in: validLine, range: range) != nil)
        }
        let injectedLine = "elif (( ticks >= 15 )); then /bin/sh"
        #expect(regex.firstMatch(in: injectedLine, range: NSRange(injectedLine.startIndex..., in: injectedLine)) == nil)
    }

    @Test
    func contentCacheLifecycleBandwidthAndNetworkPreflight() {
        // Stopped cache (`activated == false && active == false`) must report `.inactive`, never `.registrationFailed`
        let stoppedStatus = ContentCacheStatus(
            activated: false,
            active: false,
            port: 0,
            cacheUsedBytes: 0,
            cacheFreeBytes: 250_000_000_000,
            bytesReturnedToClients: 0,
            bytesStoredFromOrigin: 0,
            cachePath: "/Library/Application Support/Apple/AssetCache/Data",
            localSubnetsOnly: false,
            thunderboltBridgeActive: false,
            errorMessage: nil,
            startupStatus: "FAILED",
            registrationStatus: -1,
            registrationError: "NOT_ACTIVATED"
        )
        #expect(stoppedStatus.lifecycleState == .inactive)
        #expect(stoppedStatus.bandwidthSavedPercent == 0)

        // Active cache computes bandwidthSavedPercent accurately
        let activeStatus = ContentCacheStatus(
            activated: true,
            active: true,
            port: 54321,
            cacheUsedBytes: 18_000_000_000,
            cacheFreeBytes: 200_000_000_000,
            bytesReturnedToClients: 20_000_000_000,
            bytesStoredFromOrigin: 5_000_000_000,
            cachePath: "/Library/Application Support/Apple/AssetCache/Data",
            localSubnetsOnly: false,
            thunderboltBridgeActive: true,
            errorMessage: nil
        )
        #expect(activeStatus.lifecycleState == .active)
        #expect(activeStatus.bandwidthSavedPercent == 75)

        let zeroSavingsStatus = ContentCacheStatus(
            activated: true,
            active: true,
            port: 54321,
            cacheUsedBytes: 10_000_000_000,
            cacheFreeBytes: 200_000_000_000,
            bytesReturnedToClients: 10_000_000_000,
            bytesStoredFromOrigin: 10_000_000_000,
            cachePath: "/Library/Application Support/Apple/AssetCache/Data",
            localSubnetsOnly: false,
            thunderboltBridgeActive: true,
            errorMessage: nil
        )
        #expect(zeroSavingsStatus.bandwidthSavedPercent == 0)

        // Network preflight prefers active RFC 1918 LAN, then active bridge100
        let activeLAN = HostIPv4InterfaceInfo(
            interfaceName: "en0",
            ipAddress: "192.168.1.50",
            netmask: "255.255.255.0",
            rangeStart: "192.168.1.1",
            rangeEnd: "192.168.1.254",
            isRFC1918Private: true,
            isCGNAT: false,
            isThunderboltBridge: false,
            isVPNTunnel: false,
            isPrimaryRoute: true,
            hasActiveLink: true
        )
        let idleLAN = HostIPv4InterfaceInfo(
            interfaceName: "en0",
            ipAddress: "192.168.1.50",
            netmask: "255.255.255.0",
            rangeStart: "192.168.1.1",
            rangeEnd: "192.168.1.254",
            isRFC1918Private: true,
            isCGNAT: false,
            isThunderboltBridge: false,
            isVPNTunnel: false,
            isPrimaryRoute: false,
            hasActiveLink: false
        )
        let idleBridge0 = HostIPv4InterfaceInfo(
            interfaceName: "bridge0",
            ipAddress: "192.168.3.1",
            netmask: "255.255.255.0",
            rangeStart: "192.168.3.1",
            rangeEnd: "192.168.3.254",
            isRFC1918Private: true,
            isCGNAT: false,
            isThunderboltBridge: true,
            isVPNTunnel: false,
            isPrimaryRoute: false,
            hasActiveLink: false
        )
        let activeBridge100 = HostIPv4InterfaceInfo(
            interfaceName: "bridge100",
            ipAddress: "192.168.2.1",
            netmask: "255.255.255.0",
            rangeStart: "192.168.2.1",
            rangeEnd: "192.168.2.254",
            isRFC1918Private: true,
            isCGNAT: false,
            isThunderboltBridge: true,
            isVPNTunnel: false,
            isPrimaryRoute: false,
            hasActiveLink: true
        )

        let preflightWithActiveLAN = ContentCacheNetworkPreflight(
            interfaces: [activeLAN, idleBridge0, activeBridge100],
            primaryInterface: activeLAN,
            nonRFC1918Interfaces: [],
            rfc1918BridgeInterfaces: [idleBridge0, activeBridge100],
            rfc1918LANInterfaces: [activeLAN],
            activeVPNInterfaces: []
        )
        #expect(preflightWithActiveLAN.recommendedBindInterface?.interfaceName == "en0")

        let preflightWithActiveBridge100 = ContentCacheNetworkPreflight(
            interfaces: [idleLAN, idleBridge0, activeBridge100],
            primaryInterface: nil,
            nonRFC1918Interfaces: [],
            rfc1918BridgeInterfaces: [idleBridge0, activeBridge100],
            rfc1918LANInterfaces: [idleLAN],
            activeVPNInterfaces: []
        )
        #expect(preflightWithActiveBridge100.recommendedBindInterface?.interfaceName == "bridge100")
    }

    @Test
    func serialBarcodeNormalizerPreserves12CharSSerialAndStripsBoxPrefixes() {
        #expect(SerialBarcodeNormalizer.normalize("S02ABCD12345") == "S02ABCD12345")
        #expect(SerialBarcodeNormalizer.normalize("SC02ABCD12345") == "C02ABCD12345")
        #expect(SerialBarcodeNormalizer.normalize("SC02ABCD123") == "C02ABCD123")
        #expect(SerialBarcodeNormalizer.isPlausibleAppleSerial("S02ABCD12345") == true)
    }

    @Test
    func webhookOutboxEnqueueLoadSaveRoundTrip() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("YesRestoreWebhookOutbox-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let payload = CompletionWebhookPayload(
            event: "restore.completed",
            timestamp: "2026-12-25T08:00:00Z",
            appVersion: AppMetadata.baseVersion,
            hostMac: "Bench-Host-01",
            operatorUsername: "tech01",
            action: "TDM",
            status: "SUCCESS",
            modelID: "MacBookPro16,1",
            modelName: "MacBook Pro (16-inch, 2019)",
            serial: "C02ZK123MD6R",
            osName: "macOS 15 Sequoia",
            osVersion: "15.4",
            targetDisk: "APPLE SSD AP1024N",
            imageFile: "Sequoia.dmg",
            durationSec: 280,
            details: "Grade A",
            hardwareQC: nil
        )
        var item1 = WebhookOutboxItem(
            id: UUID(),
            payload: payload,
            endpointURL: "https://erp.example.com/webhooks/restore",
            createdAt: Date(timeIntervalSince1970: 1_766_649_600),
            attemptCount: 1,
            lastError: "Offline"
        )
        AuditAndSyncService.enqueueWebhookOutboxItem(item1, drivePath: tempDir.path)

        let loadedOnce = AuditAndSyncService.loadWebhookOutbox(drivePath: tempDir.path)
        #expect(loadedOnce.count == 1)
        #expect(loadedOnce[0].id == item1.id)
        #expect(loadedOnce[0].payload.serial == "C02ZK123MD6R")
        #expect(loadedOnce[0].attemptCount == 1)

        // Re-enqueuing with the same ID updates in place without duplicating
        item1.attemptCount = 2
        item1.lastError = "HTTP 503"
        AuditAndSyncService.enqueueWebhookOutboxItem(item1, drivePath: tempDir.path)

        let item2 = WebhookOutboxItem(
            id: UUID(),
            payload: payload,
            endpointURL: "https://erp.example.com/webhooks/restore",
            createdAt: Date(timeIntervalSince1970: 1_766_649_660),
            attemptCount: 1,
            lastError: "Timeout"
        )
        AuditAndSyncService.enqueueWebhookOutboxItem(item2, drivePath: tempDir.path)

        let loadedTwice = AuditAndSyncService.loadWebhookOutbox(drivePath: tempDir.path)
        #expect(loadedTwice.count == 2)
        #expect(loadedTwice.first(where: { $0.id == item1.id })?.attemptCount == 2)
        #expect(loadedTwice.first(where: { $0.id == item1.id })?.lastError == "HTTP 503")

        // Saving empty array clears outbox cleanly
        AuditAndSyncService.saveWebhookOutbox([], drivePath: tempDir.path)
        #expect(AuditAndSyncService.loadWebhookOutbox(drivePath: tempDir.path).isEmpty)
    }

    @Test
    @MainActor
    func ecidSerialMappingPersistenceAndTwoStageRefurbTicketPairing() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("YesRestoreECIDMap-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let mapping = ECIDSerialMapping(
            ecid: "0x0011223344556677",
            serial: "SC02ZK123MD6R",
            modelID: "MacBookPro16,1",
            modelName: "MacBook Pro (16-inch, 2019)",
            updatedAt: Date(timeIntervalSince1970: 1_766_649_600)
        )
        let saved = AuditAndSyncService.saveECIDSerialMapping(mapping, drivePath: tempDir.path)
        #expect(saved["11223344556677"]?.serial == "C02ZK123MD6R")

        let reloaded = AuditAndSyncService.loadECIDSerialMappings(drivePath: tempDir.path)
        #expect(reloaded.count == 1)
        #expect(reloaded["11223344556677"]?.serial == "C02ZK123MD6R")
        #expect(reloaded["11223344556677"]?.modelID == "MacBookPro16,1")

        let t2Entry = AuditLogEntry(
            id: UUID(),
            timestamp: "2026-12-25T08:00:00Z",
            mode: "T2_DFU_RESTORE",
            serial: "ECID-0011223344556677",
            modelID: "MacBookPro16,1",
            modelName: "MacBook Pro (16-inch, 2019)",
            cpu: "Intel Core i9",
            ramGB: "16",
            ssd: "N/A",
            smart: "N/A",
            batteryCycles: "N/A",
            image: "iBridge_11.0_Restore.ipsw",
            osLabel: "BridgeOS 11.0",
            durationSeconds: 145,
            status: "SUCCESS",
            notes: "Stage 1 DFU | Operator=tech01"
        )
        let tdmEntry = AuditLogEntry(
            id: UUID(),
            timestamp: "2026-12-25T08:15:00Z",
            mode: "TDM",
            serial: "C02ZK123MD6R",
            modelID: "MacBookPro16,1",
            modelName: "MacBook Pro (16-inch, 2019)",
            cpu: "Intel Core i9",
            ramGB: "16",
            ssd: "APPLE SSD AP1024N",
            smart: "Verified",
            batteryCycles: "88",
            image: "Sequoia_15.4.dmg",
            osLabel: "macOS 15 Sequoia",
            durationSeconds: 310,
            status: "SUCCESS",
            notes: "Grade A | Operator=tech01"
        )

        let tickets = AuditAndSyncService.buildTwoStageRefurbTickets(from: [tdmEntry, t2Entry], mappings: reloaded)
        #expect(tickets.count == 1)
        let ticket = try #require(tickets.first)
        #expect(ticket.serial == "C02ZK123MD6R")
        #expect(ticket.ecid == "11223344556677")
        #expect(ticket.t2Entry?.mode == "T2_DFU_RESTORE")
        #expect(ticket.tdmEntry?.mode == "TDM")
        #expect(ticket.isFullyCompleted == true)
        #expect(ticket.stageSummary == "BridgeOS DFU + macOS TDM Complete")

        let combinedPDF = try #require(QCPDFReportGenerator.generateTwoStageTicketPDFData(for: ticket))
        #expect(String(data: combinedPDF.prefix(5), encoding: .ascii) == "%PDF-")
        #expect(combinedPDF.count > 1024)
    }

    @Test
    func hardwareIntakeScorecardAndBackwardCompatibleWebhookConfigDecoding() throws {
        let emptyCard = HardwareIntakeScorecard()
        #expect(emptyCard.compactSummary.isEmpty)

        let scorecard = HardwareIntakeScorecard(
            cosmeticGrade: .gradeB,
            keyboardOK: false,
            displayOK: true,
            portsOK: false,
            mdmStatus: "Clear",
            activationLockStatus: "Off",
            notes: "Minor top-case scuff"
        )
        #expect(scorecard.compactSummary == "Grade B • KB:Issue/Ports:Issue • MDM:Clear • ActLock:Off")

        let qc = HardwareQCSnapshot(
            smartStatus: "Verified",
            ssdMediaName: "APPLE SSD AP0512Q",
            ssdCapacityBytes: 512_000_000_000,
            batteryCycleCount: 64,
            batteryMaxCapacityPercent: 93,
            activationLockSummary: "Off",
            capturedAt: Date(),
            intakeScorecard: scorecard
        )
        #expect(qc.compactSummary.contains("Grade B • KB:Issue/Ports:Issue • MDM:Clear • ActLock:Off"))

        // Legacy v3.0.0 JSON without `preferredThermalPrinterName` must decode cleanly with empty default
        let legacyJSON = """
        {
          "isEnabled": true,
          "endpointURL": "https://erp.example.com/api/restore",
          "authBearerToken": "tok_12345",
          "includeHardwareQC": true,
          "autoPrintQRStickerOnSuccess": true
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(CompletionWebhookConfig.self, from: legacyJSON)
        #expect(decoded.isEnabled == true)
        #expect(decoded.endpointURL == "https://erp.example.com/api/restore")
        #expect(decoded.authBearerToken == "tok_12345")
        #expect(decoded.includeHardwareQC == true)
        #expect(decoded.autoPrintQRStickerOnSuccess == true)
        #expect(decoded.preferredThermalPrinterName == "")
    }

    @Test
    @MainActor
    func goldenImageCoverageMatrixCoversAllThreePlatforms() {
        let controller = AppController()
        let rows = controller.computeGoldenImageCoverage()

        let expectedCount = controller.intelModels.count
            + controller.intelT2DFU.models.count
            + controller.appleSilicon.models.count
        #expect(rows.count == expectedCount)
        #expect(!rows.isEmpty)

        let platforms = Set(rows.map(\.platform))
        if !controller.intelModels.isEmpty {
            #expect(platforms.contains("Intel TDM"))
        }
        if !controller.intelT2DFU.models.isEmpty {
            #expect(platforms.contains("Intel T2 DFU"))
        }
        if !controller.appleSilicon.models.isEmpty {
            #expect(platforms.contains("Apple Silicon DFU"))
        }

        if let first = rows.first {
            #expect(first.id == "\(first.platform)-\(first.modelIdentifier)")
            #expect(!first.requiredOSLabel.isEmpty)
        }
    }
}

// MARK: - v3.1.1 Adaptive Cache, Panic Log Eraser & Granular RBAC Permissions Tests

@Suite("v3.1.1 Adaptive Cache, Panic Log Eraser & Granular RBAC Permissions")
struct V311AdaptiveCachePanicAndGranularRBACTests {

    @Test
    func zeroPromptAssetCacheDeactivatesBeforeAssetCacheUserDefaultsWrites() {
        let script = ZeroPromptAuthService.runnerScriptContent()

        // Must define ac_defaults running as _assetcache user via /usr/bin/defaults
        #expect(script.contains("ac_defaults()"))
        #expect(script.contains("-u _assetcache /usr/bin/defaults"))
        #expect(script.contains("chown _assetcache:_assetcache"))

        // Locate the --asset-cache handler block (up to --supports-resign) and verify deactivate happens BEFORE ac_defaults writes
        let assetCacheRange = script.range(of: "--asset-cache)")
        let nextBranchRange = script.range(of: "--supports-resign)")
        #expect(assetCacheRange != nil)
        #expect(nextBranchRange != nil)
        if let start = assetCacheRange?.lowerBound, let end = nextBranchRange?.lowerBound, start < end {
            let block = String(script[start..<end])
            let deactivateRange = block.range(of: "AssetCacheManagerUtil deactivate")
            let writeRange = block.range(of: "ac_defaults write")
            let activateRange = block.range(of: "AssetCacheManagerUtil activate")
            #expect(deactivateRange != nil)
            #expect(writeRange != nil)
            #expect(activateRange != nil)
            if let d = deactivateRange?.lowerBound,
               let w = writeRange?.lowerBound,
               let a = activateRange?.lowerBound {
                #expect(d < w, "AssetCacheManagerUtil deactivate must run before defaults writes to prevent cfprefsd overwrite")
                #expect(w < a, "defaults writes must complete before AssetCacheManagerUtil activate")
            }
            #expect(!block.contains("osascript"), "--asset-cache must never invoke osascript")
            #expect(!block.contains("PlistBuddy"), "--asset-cache must never invoke PlistBuddy")
        }
    }

    @Test
    func contentCacheAdaptiveModeResolvesAllThreeHostTopologies() {
        let lanPrimary = HostIPv4InterfaceInfo(
            interfaceName: "en0",
            ipAddress: "192.168.1.50",
            netmask: "255.255.255.0",
            rangeStart: "192.168.1.1",
            rangeEnd: "192.168.1.254",
            isRFC1918Private: true,
            isCGNAT: false,
            isThunderboltBridge: false,
            isVPNTunnel: false,
            isPrimaryRoute: true,
            hasActiveLink: true
        )
        let publicPrimary = HostIPv4InterfaceInfo(
            interfaceName: "en0",
            ipAddress: "198.51.100.42",
            netmask: "255.255.255.0",
            rangeStart: "198.51.100.1",
            rangeEnd: "198.51.100.254",
            isRFC1918Private: false,
            isCGNAT: false,
            isThunderboltBridge: false,
            isVPNTunnel: false,
            isPrimaryRoute: true,
            hasActiveLink: true
        )
        let idleBridge100 = HostIPv4InterfaceInfo(
            interfaceName: "bridge100",
            ipAddress: "192.168.2.1",
            netmask: "255.255.255.0",
            rangeStart: "192.168.2.1",
            rangeEnd: "192.168.2.254",
            isRFC1918Private: true,
            isCGNAT: false,
            isThunderboltBridge: true,
            isVPNTunnel: false,
            isPrimaryRoute: false,
            hasActiveLink: false
        )
        let activeBridge0 = HostIPv4InterfaceInfo(
            interfaceName: "bridge0",
            ipAddress: "192.168.3.1",
            netmask: "255.255.255.0",
            rangeStart: "192.168.3.1",
            rangeEnd: "192.168.3.254",
            isRFC1918Private: true,
            isCGNAT: false,
            isThunderboltBridge: true,
            isVPNTunnel: false,
            isPrimaryRoute: false,
            hasActiveLink: true
        )

        // 1. Standard RFC 1918 host -> .autoDefaultHost
        let normalPreflight = ContentCacheNetworkPreflight(
            interfaces: [lanPrimary],
            primaryInterface: lanPrimary,
            nonRFC1918Interfaces: [],
            rfc1918BridgeInterfaces: [],
            rfc1918LANInterfaces: [lanPrimary],
            activeVPNInterfaces: []
        )
        #expect(normalPreflight.adaptiveMode == .autoDefaultHost(primaryInterface: "en0", ipAddress: "192.168.1.50"))

        // 2. Non-RFC 1918 primary + idle bridge100 + active bridge0 -> prefers active-carrier bridge0!
        let mixedPreflight = ContentCacheNetworkPreflight(
            interfaces: [publicPrimary, idleBridge100, activeBridge0],
            primaryInterface: publicPrimary,
            nonRFC1918Interfaces: [publicPrimary],
            rfc1918BridgeInterfaces: [idleBridge100, activeBridge0],
            rfc1918LANInterfaces: [],
            activeVPNInterfaces: []
        )
        #expect(mixedPreflight.activeRFC1918BindCandidate?.interfaceName == "bridge0")
        #expect(mixedPreflight.adaptiveMode == .autoBindActiveRFC1918(interfaceName: "bridge0", ipAddress: "192.168.3.1", isBridge: true))

        // 3. Non-RFC 1918 primary + only idle bridge100 -> .needsActiveRFC1918Interface
        let idleOnlyPreflight = ContentCacheNetworkPreflight(
            interfaces: [publicPrimary, idleBridge100],
            primaryInterface: publicPrimary,
            nonRFC1918Interfaces: [publicPrimary],
            rfc1918BridgeInterfaces: [idleBridge100],
            rfc1918LANInterfaces: [],
            activeVPNInterfaces: []
        )
        #expect(idleOnlyPreflight.activeRFC1918BindCandidate == nil)
        #expect(idleOnlyPreflight.adaptiveMode == .needsActiveRFC1918Interface(badInterface: "en0", badIP: "198.51.100.42"))
        #expect(idleOnlyPreflight.summaryWarning?.contains("idle") == true)
        #expect(idleOnlyPreflight.summaryWarning?.contains("Configure USB-C / Bench Preset & Activate") == false)
        #expect(mixedPreflight.summaryWarning?.contains("Bind bridge0 Bench Preset & Activate") == true)
    }

    @Test
    func stoppedCacheWithStale403NotActivatedDoesNotTriggerFalseMismatchError() throws {
        // Real macOS AssetCacheManagerUtil status --json payload when cache is deactivated after a prior 403
        let stale403JSON = #"""
        {
          "result": {
            "Activated": false,
            "Active": false,
            "RegistrationError": "NOT_ACTIVATED",
            "RegistrationResponseCode": 403,
            "RegistrationStatus": -1,
            "StartupStatus": "FAILED"
          }
        }
        """#.data(using: .utf8)!

        let stopped = AppleSiliconService.parseAssetCacheStatusJSON(stale403JSON)
        #expect(stopped.activated == false)
        #expect(stopped.active == false)
        #expect(stopped.lifecycleState == .inactive)
        #expect(stopped.hasStalePrior403Error == true)
        #expect(stopped.isPublicAddressMismatchError == false)
        #expect(stopped.humanReadableDiagnosis == nil)
        #expect(stopped.humanReadableDiagnosis(preflight: nil) == nil)

        // Active failed registration (Activated == true, Active == false, HTTP 403) MUST still diagnose cleanly without empty "[]" or "unknown"
        let active403JSON = #"""
        {
          "result": {
            "Activated": true,
            "Active": false,
            "RegistrationError": "HTTP_ERROR 403 MISMATCHED_PUBLIC_ADDRESSES_NOT_SUPPORTED",
            "RegistrationResponseCode": 403,
            "RegistrationStatus": -1,
            "StartupStatus": "FAILED"
          }
        }
        """#.data(using: .utf8)!

        let failed = AppleSiliconService.parseAssetCacheStatusJSON(active403JSON)
        #expect(failed.lifecycleState == .registrationFailed)
        #expect(failed.isPublicAddressMismatchError == true)
        let badPrimary = HostIPv4InterfaceInfo(
            interfaceName: "en0",
            ipAddress: "128.0.136.106",
            netmask: "255.255.240.0",
            rangeStart: "128.0.128.1",
            rangeEnd: "128.0.143.254",
            isRFC1918Private: false,
            isCGNAT: false,
            isThunderboltBridge: false,
            isVPNTunnel: false,
            isPrimaryRoute: true,
            hasActiveLink: true
        )
        let pf = ContentCacheNetworkPreflight(
            interfaces: [badPrimary],
            primaryInterface: badPrimary,
            nonRFC1918Interfaces: [badPrimary],
            rfc1918BridgeInterfaces: [],
            rfc1918LANInterfaces: [],
            activeVPNInterfaces: []
        )
        let diag = try #require(failed.humanReadableDiagnosis(preflight: pf))
        #expect(diag.contains("HTTP 403"))
        #expect(diag.contains("en0 (128.0.136.106)"))
        #expect(!diag.contains("[]"))
        #expect(!diag.contains("behind public IP unknown"))

        // ZeroPromptAuthService runner includes non-activating stage-tb-bridge & reset-config-only subcommands
        let runner = ZeroPromptAuthService.runnerScriptContent()
        #expect(runner.contains("stage-tb-bridge)"))
        #expect(runner.contains("reset-config-only)"))
    }

    @Test
    func panicLogScanAndOOBEInspectionParsersHandleAllFormats() throws {
        // 1. TDM panic scan with macOS + T2 BridgeOS + staged panics
        let scanLines = [
            "PANIC_SCAN_VOLUME=Macintosh HD - Data",
            "PANIC_SCAN_LOCKED=0",
            "PANIC_SCAN_COUNT=5",
            "PANIC_SCAN_BRIDGE=2",
            "PANIC_SCAN_STAGED=1",
            "PANIC_SCAN_FILE=Library/Logs/DiagnosticReports/Kernel_2026-12-25.panic",
            "PANIC_SCAN_FILE=Library/Logs/DiagnosticReports/ProxiedDevice-Bridge/panic-full-2026.ips",
            "PANIC_SCAN_FILE=private/var/db/PanicReporter/staged.panic"
        ]
        let parsed = AppController.parsePanicScanOutput(diskID: "disk4", lines: scanLines, exitCode: 0)
        #expect(parsed.diskID == "disk4")
        #expect(parsed.volumeName == "Macintosh HD - Data")
        #expect(parsed.fileVaultLocked == false)
        #expect(parsed.totalCount == 5)
        #expect(parsed.bridgeCount == 2)
        #expect(parsed.stagedCount == 1)
        #expect(parsed.files.count == 3)
        #expect(parsed.errorMessage == nil)

        // 2. FileVault-locked TDM disk
        let lockedLines = [
            "PANIC_SCAN_VOLUME=Macintosh HD - Data",
            "PANIC_SCAN_LOCKED=1",
            "PANIC_SCAN_COUNT=0"
        ]
        let locked = AppController.parsePanicScanOutput(diskID: "disk5", lines: lockedLines, exitCode: 0)
        #expect(locked.fileVaultLocked == true)
        #expect(locked.totalCount == 0)

        // 3. OOBE SSH inspection with PANIC_LOGS > 0 vs 0
        let dirtyOOBE = try #require(AppleSiliconController.parseOOBEInspectionSnapshot(
            hostAddress: "192.168.50.10",
            lines: [
                "OS_VERSION: 15.4",
                "OS_BUILD: 24E248",
                "USERS: benchadmin",
                "HOME_FOLDERS: benchadmin",
                "ACTIVATION_LOCK: Disabled",
                "MDM_ENROLLED: No",
                "FILEVAULT: Off",
                "PANIC_LOGS: 4"
            ]
        ))
        #expect(dirtyOOBE.panicLogCount == 4)
        #expect(dirtyOOBE.isCleanForHandoff == false)

        let cleanOOBE = try #require(AppleSiliconController.parseOOBEInspectionSnapshot(
            hostAddress: "192.168.50.10",
            lines: [
                "OS_VERSION: 15.4",
                "OS_BUILD: 24E248",
                "USERS: ",
                "HOME_FOLDERS: ",
                "ACTIVATION_LOCK: Disabled",
                "MDM_ENROLLED: No",
                "FILEVAULT: Off",
                "PANIC_LOGS: 0"
            ]
        ))
        #expect(cleanOOBE.panicLogCount == 0)
        #expect(cleanOOBE.isCleanForHandoff == true)
    }

    @Test
    @MainActor
    func granularUserPermissionsDefaultDenyPanicEraserPersistAcrossReloadAndRosterSync() throws {
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent("yesrb-perm-a-\(UUID().uuidString)", isDirectory: true)
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent("yesrb-perm-b-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let secretA = Data("GranularPermA-HMAC-Secret-311001".utf8)
        let secretB = Data("GranularPermB-HMAC-Secret-311002".utf8)
        let storeURLA = dirA.appendingPathComponent("users.json")

        let authA = AppAuthController(storageURL: storeURLA, hmacKeyProvider: { secretA })
        _ = try authA.login(
            username: AppAuthController.defaultSeedAdminUsername,
            password: AppAuthController.defaultSeedAdminPassword
        )
        try authA.completeForcedPasswordChange(
            newPassword: "AdminStrong!311",
            confirmPassword: "AdminStrong!311"
        )

        // Admin always has Panic Eraser + User Management
        #expect(authA.canErasePanicLogs == true)
        #expect(authA.canManageUsers == true)
        #expect(authA.canAccess(.userManagement) == true)

        // Create a default Standard User -> MUST NOT have .erasePanicLogs or .auditHistory
        try authA.createUser(
            username: "std_default",
            displayName: "Default Tech",
            password: "UserPass!311",
            confirmPassword: "UserPass!311",
            role: .standard,
            mustChangePassword: false
        )
        let stdUser = try #require(authA.users.first(where: { $0.username == "std_default" }))
        #expect(stdUser.customPermissions == nil)
        #expect(stdUser.hasPermission(.erasePanicLogs) == false)
        #expect(stdUser.hasPermission(.auditHistory) == false)
        #expect(stdUser.hasPermission(.tdmRestore) == true)
        #expect(stdUser.canAccess(.userManagement) == false)

        // Log in as default Standard User and verify AppAuthController capability properties
        authA.logout()
        _ = try authA.login(username: "std_default", password: "UserPass!311")
        #expect(authA.canErasePanicLogs == false)
        #expect(authA.hasPermission(.erasePanicLogs) == false)
        #expect(authA.canAccess(.auditHistory) == false)
        #expect(authA.canAccess(.userManagement) == false)
        #expect(authA.canAccess(.tdmRestore) == true)

        // Admin grants .erasePanicLogs + .auditHistory to std_default
        authA.logout()
        _ = try authA.login(username: AppAuthController.defaultSeedAdminUsername, password: "AdminStrong!311")
        let grantedSet = AppFunctionPermission.standardDefaults.union([.erasePanicLogs, .auditHistory])
        try authA.updateUserPermissions(userID: stdUser.id, permissions: grantedSet)

        // Reload store from disk to verify deterministic sorted HMAC-SHA256 verification succeeds!
        let reloaded = AppAuthController(storageURL: storeURLA, hmacKeyProvider: { secretA })
        #expect(reloaded.storeTamperWarning == nil)
        _ = try reloaded.login(username: "std_default", password: "UserPass!311")
        #expect(reloaded.canErasePanicLogs == true)
        #expect(reloaded.canAccess(.auditHistory) == true)
        #expect(reloaded.canAccess(.userManagement) == false, "User Management must remain strictly Admin-only")

        // Export & import encrypted .yesusers roster -> preserves customPermissions!
        reloaded.logout()
        _ = try reloaded.login(username: AppAuthController.defaultSeedAdminUsername, password: "AdminStrong!311")
        let rosterData = try reloaded.exportEncryptedRoster(passphrase: "RosterPass!311")

        let authB = AppAuthController(storageURL: dirB.appendingPathComponent("users.json"), hmacKeyProvider: { secretB })
        _ = try authB.login(
            username: AppAuthController.defaultSeedAdminUsername,
            password: AppAuthController.defaultSeedAdminPassword
        )
        try authB.completeForcedPasswordChange(
            newPassword: "AdminBenchB!311",
            confirmPassword: "AdminBenchB!311"
        )
        _ = try authB.importEncryptedRoster(from: rosterData, passphrase: "RosterPass!311", replaceExisting: false)
        authB.logout()
        _ = try authB.login(username: "std_default", password: "UserPass!311")
        #expect(authB.canErasePanicLogs == true)
        #expect(authB.canAccess(.auditHistory) == true)

        // Reset to Standard Defaults (nil) revokes .erasePanicLogs again
        authB.logout()
        _ = try authB.login(username: AppAuthController.defaultSeedAdminUsername, password: "AdminBenchB!311")
        let importedStd = try #require(authB.users.first(where: { $0.username == "std_default" }))
        try authB.updateUserPermissions(userID: importedStd.id, permissions: nil)
        authB.logout()
        _ = try authB.login(username: "std_default", password: "UserPass!311")
        #expect(authB.canErasePanicLogs == false)
        #expect(authB.canAccess(.auditHistory) == false)
    }

    @Test
    @MainActor
    func controllerDefenseInDepthBlocksStandardUserPanicEraserUnlessGranted() async {
        let app = AppController()
        // Wire an explicit Standard User without .erasePanicLogs
        app.appleSilicon.permissionProvider = { perm in
            AppFunctionPermission.standardDefaults.contains(perm)
        }
        #expect(app.appleSilicon.hasPermission(.erasePanicLogs) == false)

        await app.appleSilicon.eraseOOBEPanicLogs(
            host: "192.168.50.10",
            adminUser: "bench",
            drivePath: "/tmp"
        )
        #expect(app.appleSilicon.statusMessage?.contains("Permission required") == true)
        #expect(app.appleSilicon.isErasingOOBEPanics == false)
    }
}

