//
//  PermissionManagerService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Darwin
import Foundation
import os
import UserNotifications

nonisolated struct PermissionManagerService: Sendable {

    nonisolated func evaluateAllPermissions(activeDrivePath: String) async -> [ManagedPermissionItem] {
        let notifStatus = await fetchNotificationAuthorizationStatus()

        return await Task.detached(priority: .userInitiated) {
            var items: [ManagedPermissionItem] = []

            // 1. Full Disk Access (FDA) + Permanent Bench Signer Status
            let fdaGranted = Self.checkFullDiskAccess()
            let signingStatus = BenchCodeSigningService.evaluateStatus()
            let fdaDetail: String
            if fdaGranted && signingStatus.isFDAUpdateProof {
                let authLabel = signingStatus.authorityName ?? BenchCodeSigningService.certificateCommonName
                fdaDetail = "Granted & Update-Proof — signed with '\(authLabel)' so Full Disk Access stays active automatically across future in-app updates."
            } else if fdaGranted {
                fdaDetail = "Granted (Temporary Ad-Hoc Signature) — macOS will reset Full Disk Access on the next update. Click 'Lock Across Updates' once to install our free Local Bench Signer."
            } else if signingStatus.isFDAUpdateProof {
                fdaDetail = "Not granted yet. App is signed with persistent Local Bench Signer — add 'Yes Restore & Backup.app' in Full Disk Access once and future updates will keep FDA automatically."
            } else {
                fdaDetail = "Not granted. Click 'Auto-Fix & Lock FDA' to install a free Local Bench Signer, clear old stale entries automatically, and make Full Disk Access permanent across updates."
            }
            items.append(
                ManagedPermissionItem(
                    id: .fullDiskAccess,
                    title: "Full Disk Access (Permanent Across Updates)",
                    subtitle: "Required once so macOS lets elevated asr, diskutil, and raw block-clone tools access /dev/disk* and external-drive DMGs without permission errors.",
                    detail: fdaDetail,
                    state: fdaGranted ? .granted : .actionRequired,
                    systemSettingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
                    canRequestDirectly: false,
                    canAutoFix: signingStatus.isRunningFromAppBundle && (!fdaGranted || !signingStatus.isFDAUpdateProof)
                )
            )

            // 2. One-Time Zero-Prompt Administrator Access
            let zeroPromptStatus = ZeroPromptAuthService.evaluateStatus()
            let sudoAvailable = FileManager.default.isExecutableFile(atPath: "/usr/bin/sudo")
            let adminState: PermissionGrantState
            let adminDetail: String
            switch zeroPromptStatus {
            case .active:
                adminState = .granted
                adminDetail = "One-Time Zero-Prompt Access ACTIVE (v3 runner) — backups, TDM restores, EFI repairs, and DFU tools run with ZERO password prompts while preserving Full Disk Access."
            case .notInstalled:
                adminState = sudoAvailable ? .notDetermined : .unavailable
                adminDetail = sudoAvailable
                    ? "Not enabled yet. Click 'Enable One-Time Access' once to eliminate all future password popups during backup and restore."
                    : "/usr/bin/sudo is unavailable on this system."
            case .misconfigured(let reason):
                adminState = .actionRequired
                adminDetail = ZeroPromptAuthService.isRunnerUpgradeAvailable()
                    ? reason
                    : "\(reason) Click 'Enable One-Time Access' to repair cleanly."
            }
            items.append(
                ManagedPermissionItem(
                    id: .adminAutomation,
                    title: "One-Time Zero-Prompt Root Access",
                    subtitle: "Installs a root-owned whitelisted helper (/Library/PrivilegedHelperTools) + visudo-validated rule so backup & restore never ask for a password again.",
                    detail: adminDetail,
                    state: adminState,
                    systemSettingsURL: nil,
                    canRequestDirectly: sudoAvailable,
                    canAutoFix: sudoAvailable && !zeroPromptStatus.isActive
                )
            )

            // 3. Removable & External Volumes Access
            let driveExists = FileManager.default.fileExists(atPath: activeDrivePath)
            let driveListable = driveExists && ((try? FileManager.default.contentsOfDirectory(atPath: activeDrivePath)) != nil)
            let removableState: PermissionGrantState
            let removableDetail: String
            if driveListable {
                removableState = .granted
                removableDetail = "Granted — able to read /Volumes and inspect active library '\(activeDrivePath)'."
            } else if !driveExists {
                removableState = .unavailable
                removableDetail = "Path '\(activeDrivePath)' is not mounted. Connect your imaging drive to verify removable volume access."
            } else {
                removableState = .actionRequired
                removableDetail = "Access to '\(activeDrivePath)' is restricted in Privacy & Security → Files and Folders."
            }
            items.append(
                ManagedPermissionItem(
                    id: .removableVolumes,
                    title: "Removable & External Volumes",
                    subtitle: "Allows scanning /Volumes, reading .dmg libraries, and deploying the Recovery CLI to external SSDs.",
                    detail: removableDetail,
                    state: removableState,
                    systemSettingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders",
                    canRequestDirectly: false,
                    canAutoFix: false
                )
            )

            // 4. macOS Notifications
            let notifItemState: PermissionGrantState
            let notifDetail: String
            switch notifStatus {
            case .authorized, .provisional:
                notifItemState = .granted
                notifDetail = "Granted — alerts will notify you when long restores, backups, or downloads finish."
            case .notDetermined:
                notifItemState = .notDetermined
                notifDetail = "Not requested yet. Click 'Request' to enable completion notifications."
            case .denied:
                notifItemState = .actionRequired
                notifDetail = "Denied. Enable notifications for 'Yes Restore & Backup' in System Settings."
            @unknown default:
                notifItemState = .notDetermined
                notifDetail = "Unknown notification status."
            }
            items.append(
                ManagedPermissionItem(
                    id: .notifications,
                    title: "macOS Completion Notifications",
                    subtitle: "Sends native alerts when restores, backups, or SHA-256 verifications complete.",
                    detail: notifDetail,
                    state: notifItemState,
                    systemSettingsURL: "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
                    canRequestDirectly: notifStatus == .notDetermined,
                    canAutoFix: false
                )
            )

            // 5. Bundled CLI Executable Permissions (+x)
            let cliStatus = Self.checkCLIExecutableBits(activeDrivePath: activeDrivePath)
            items.append(
                ManagedPermissionItem(
                    id: .cliExecutables,
                    title: "Bundled CLI Executable Bits (+x)",
                    subtitle: "Ensures bundled macdeploy.sh, recovery_restore.sh, sysprep.sh, and deployed /Volumes/.../macdeploy can execute directly.",
                    detail: cliStatus.detail,
                    state: cliStatus.allExecutable ? .granted : .actionRequired,
                    systemSettingsURL: nil,
                    canRequestDirectly: false,
                    canAutoFix: cliStatus.canAutoFix
                )
            )

            // 6. Active Imaging Drive Read/Write Access
            let (writableState, writableDetail) = Self.checkImagingDriveWritable(activeDrivePath: activeDrivePath)
            items.append(
                ManagedPermissionItem(
                    id: .imagingDriveWritable,
                    title: "Imaging Library Write Access",
                    subtitle: "Required to save new .dmg backups, sidecar .json manifests, audit logs, and Recovery CLI updates.",
                    detail: writableDetail,
                    state: writableState,
                    systemSettingsURL: nil,
                    canRequestDirectly: false,
                    canAutoFix: false
                )
            )

            return items
        }.value
    }

    private nonisolated static var supportsUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    nonisolated func requestNotifications() async -> Bool {
        guard Self.supportsUserNotifications else { return false }
        return await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    /// Prompts once for the Mac's administrator password, creates/reuses the free Local Bench Signer
    /// certificate in `/Library/Keychains/System.keychain`, re-signs `Yes Restore & Backup.app` with
    /// a CDHash-free Designated Requirement, and clears stale/broken FDA entries automatically.
    nonisolated func configurePermanentFullDiskAccess() async -> BenchFDASetupResult {
        guard let password = await AdminElevationPrompt.requestValidatedAdminPassword(
            reason: "Install a free Local Bench Signer certificate, sign Yes Restore & Backup permanently across future updates, and clear stale Full Disk Access entries.",
            offerEnableZeroPrompt: false
        ) else {
            return BenchFDASetupResult(
                success: false,
                message: "Permanent Full Disk Access setup cancelled by user.",
                upgradedFromAdHoc: false,
                directTCCGrantApplied: false,
                certificateSHA1: nil,
                requiresRelaunch: false
            )
        }
        return await BenchCodeSigningService.setupPermanentFDA(adminPassword: password)
    }

    /// Prompts once for the administrator password and installs the root-owned Zero-Prompt runner
    /// and `visudo -cf`-validated sudoers rule so future backup/restore operations never prompt again.
    nonisolated func enableZeroPromptAccess() async -> (success: Bool, message: String) {
        if ZeroPromptAuthService.isActive() {
            return (true, "One-Time Zero-Prompt Access is already active — zero password prompts enabled.")
        }
        guard let password = await AdminElevationPrompt.requestValidatedAdminPassword(
            reason: "Enable One-Time Zero-Prompt Access for Yes Restore & Backup. You will not be asked for your password again during backups, restores, or DFU tools.",
            offerEnableZeroPrompt: false
        ) else {
            return (false, "One-Time Access setup cancelled by user.")
        }
        return await ZeroPromptAuthService.install(adminPassword: password)
    }

    /// Always reinstalls the latest `V3` root-owned Zero-Prompt runner (never early-returns on `isActive()`).
    nonisolated func upgradeZeroPromptAccess() async -> (success: Bool, message: String) {
        guard let password = await AdminElevationPrompt.requestValidatedAdminPassword(
            reason: "Upgrade the Yes Restore & Backup One-Time Zero-Prompt root runner to the latest v3.1 release.",
            offerEnableZeroPrompt: false
        ) else {
            return (false, "Zero-Prompt runner upgrade cancelled by user.")
        }
        return await ZeroPromptAuthService.install(adminPassword: password)
    }

    /// Cleanly removes One-Time Zero-Prompt Access (no prompt needed if currently active).
    nonisolated func revokeZeroPromptAccess() async -> (success: Bool, message: String) {
        if ZeroPromptAuthService.isActive() {
            return await ZeroPromptAuthService.revoke(adminPassword: nil)
        }
        guard FileManager.default.fileExists(atPath: ZeroPromptAuthService.runnerPath)
            || FileManager.default.fileExists(atPath: ZeroPromptAuthService.sudoersPath) else {
            return (true, "One-Time Zero-Prompt Access is not currently installed.")
        }
        guard let password = await AdminElevationPrompt.requestValidatedAdminPassword(
            reason: "Remove Yes Restore & Backup One-Time Access configuration.",
            offerEnableZeroPrompt: false
        ) else {
            return (false, "Revoke cancelled by user.")
        }
        return await ZeroPromptAuthService.revoke(adminPassword: password)
    }

    /// Verifies root elevation. Uses Zero-Prompt non-interactive check if enabled (zero popups),
    /// otherwise runs a one-off `id -u` check through direct TCC-preserving `sudo`.
    nonisolated func testAdministratorElevation() async -> (success: Bool, message: String) {
        if ZeroPromptAuthService.isActive() {
            let fdaNote = Self.checkFullDiskAccess()
                ? "Full Disk Access active & inherited."
                : "Note: Full Disk Access is not yet enabled for this app build."
            return (true, "One-Time Zero-Prompt Access verified (UID 0, zero password prompts). \(fdaNote)")
        }

        guard let password = await AdminElevationPrompt.requestValidatedAdminPassword(
            reason: "Verify administrator elevation (direct TCC-preserving sudo) for Yes Restore & Backup.",
            offerEnableZeroPrompt: true
        ) else {
            return (false, "Administrator elevation test cancelled by user.")
        }

        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            process.arguments = ["-k", "-S", "-p", "", "--", "/usr/bin/id", "-u"]
            let inPipe = Pipe()
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardInput = inPipe
            process.standardOutput = outPipe
            process.standardError = errPipe

            do {
                try process.run()
                if let pwData = (password + "\n").data(using: .utf8) {
                    try? inPipe.fileHandleForWriting.write(contentsOf: pwData)
                }
                try? inPipe.fileHandleForWriting.close()
                try? outPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForWriting.close()

                let errTask = Task.detached(priority: .utility) { () -> Data in
                    let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    try? errPipe.fileHandleForReading.close()
                    return data
                }
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                try? outPipe.fileHandleForReading.close()
                let errData = await errTask.value
                process.waitUntilExit()

                if process.terminationStatus == 0 {
                    let uid = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let fdaNote = Self.checkFullDiskAccess()
                        ? "Full Disk Access active & inherited."
                        : "Note: Full Disk Access is not yet enabled for this app build."
                    let zpNote = ZeroPromptAuthService.isActive() ? " One-Time Zero-Prompt Access is now active." : ""
                    return (
                        uid == "0",
                        uid == "0"
                            ? "Direct sudo elevation verified (UID 0). \(fdaNote)\(zpNote)"
                            : "Unexpected UID: \(uid)"
                    )
                } else {
                    let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Denied."
                    return (false, errMsg)
                }
            } catch {
                return (false, error.localizedDescription)
            }
        }.value
    }

    /// Sets `0o755` executable permissions on deployed external/workspace drive CLI scripts and root launcher.
    nonisolated func repairCLIExecutablePermissions(activeDrivePath: String) async -> String {
        await Task.detached(priority: .userInitiated) {
            var fixed: [String] = []
            var failures: [String] = []

            let driveURL = URL(fileURLWithPath: activeDrivePath)
            // Never chmod files inside Bundle.main (preserves macOS codesign seal!).
            // Only repair executable permissions on external imaging drive CLI launchers/scripts.
            let targets: [URL?] = [
                driveURL.appendingPathComponent("macdeploy"),
                driveURL.appendingPathComponent("macdeploy.sh"),
                driveURL.appendingPathComponent("recovery_restore.sh"),
                driveURL.appendingPathComponent("sysprep.sh")
            ]

            for case let url? in targets where FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                    fixed.append(url.lastPathComponent)
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }

            if failures.isEmpty {
                if fixed.isEmpty {
                    return "No deployed CLI scripts were found to repair."
                }
                return "Repaired executable permissions (+x) on: \(fixed.joined(separator: ", "))."
            }
            return "Fixed: \(fixed.isEmpty ? "none" : fixed.joined(separator: ", ")). Failed: \(failures.joined(separator: "; "))."
        }.value
    }

    nonisolated static func computeReadinessSummary(items: [ManagedPermissionItem]) -> (granted: Int, total: Int) {
        let granted = items.filter { $0.state == .granted }.count
        return (granted, items.count)
    }

    /// Authoritative kernel-level Full Disk Access probe using `open(2)` on TCC-protected files.
    /// Avoids false positives from `access(2)` / `isReadableFile`.
    nonisolated static func checkFullDiskAccess() -> Bool {
        let probePaths = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            NSHomeDirectory() + "/Library/Safari/CloudTabs.db",
            NSHomeDirectory() + "/Library/Safari/Bookmarks.plist"
        ]
        for path in probePaths {
            let fd = Darwin.open(path, O_RDONLY)
            if fd >= 0 {
                Darwin.close(fd)
                return true
            }
        }
        return false
    }

    // MARK: - Private Probes

    private nonisolated func fetchNotificationAuthorizationStatus() async -> UNAuthorizationStatus {
        guard Self.supportsUserNotifications else { return .notDetermined }
        return await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    nonisolated static func checkCLIExecutableBits(
        activeDrivePath: String
    ) -> (allExecutable: Bool, canAutoFix: Bool, detail: String) {
        let fm = FileManager.default
        var bundleIssues: [String] = []
        var deployedIssues: [String] = []

        for (name, ext) in [("macdeploy", "sh"), ("recovery_restore", "sh"), ("sysprep", "sh")] {
            if let url = Bundle.main.url(forResource: name, withExtension: ext) {
                if !fm.isExecutableFile(atPath: url.path) {
                    bundleIssues.append(url.lastPathComponent)
                }
            } else {
                bundleIssues.append("\(name).\(ext) (missing)")
            }
        }

        let driveURL = URL(fileURLWithPath: activeDrivePath)
        for deployedName in ["macdeploy", "macdeploy.sh", "recovery_restore.sh", "sysprep.sh"] {
            let deployedURL = driveURL.appendingPathComponent(deployedName)
            if fm.fileExists(atPath: deployedURL.path) && !fm.isExecutableFile(atPath: deployedURL.path) {
                deployedIssues.append("deployed \(deployedName)")
            }
        }

        if bundleIssues.isEmpty && deployedIssues.isEmpty {
            return (true, false, "All bundled & deployed CLI scripts have +x executable permissions.")
        }

        if !bundleIssues.isEmpty {
            let deployedNote = deployedIssues.isEmpty
                ? ""
                : " Deployed drive scripts also need +x: \(deployedIssues.joined(separator: ", "))."
            return (
                false,
                false,
                "App bundle CLI script issue (\(bundleIssues.joined(separator: ", "))). Auto-repair cannot modify signed app bundle resources without breaking code signing — please reinstall Yes Restore & Backup.app.\(deployedNote)"
            )
        }

        return (
            false,
            true,
            "Needs +x permission on: \(deployedIssues.joined(separator: ", ")). Click Repair to fix automatically."
        )
    }

    private nonisolated static func checkImagingDriveWritable(activeDrivePath: String) -> (PermissionGrantState, String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: activeDrivePath) else {
            return (.unavailable, "Path '\(activeDrivePath)' is not currently mounted.")
        }
        if fm.isWritableFile(atPath: activeDrivePath) {
            return (.granted, "Library '\(activeDrivePath)' is mounted read-write and ready for backups & logs.")
        }
        return (.actionRequired, "Path '\(activeDrivePath)' is read-only (check format/permissions or unlock volume).")
    }
}
