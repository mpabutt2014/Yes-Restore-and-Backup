//
//  PermissionManagerService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Foundation
import UserNotifications

struct PermissionManagerService: Sendable {

    nonisolated func evaluateAllPermissions(activeDrivePath: String) async -> [ManagedPermissionItem] {
        let notifStatus = await fetchNotificationAuthorizationStatus()

        return await Task.detached(priority: .userInitiated) {
            var items: [ManagedPermissionItem] = []

            // 1. Full Disk Access (FDA)
            let fdaGranted = Self.checkFullDiskAccess()
            items.append(
                ManagedPermissionItem(
                    id: .fullDiskAccess,
                    title: "Full Disk Access",
                    subtitle: "Required for reading APFS snapshots, Preboot/Cryptexes, and streaming external-drive DMGs/audit logs during privileged root restores without Operation Not Permitted errors.",
                    detail: fdaGranted
                        ? "Granted — direct protected disk inspection is active."
                        : "Not granted. Add 'Yes Restore & Backup.app' in System Settings → Privacy & Security → Full Disk Access.",
                    state: fdaGranted ? .granted : .actionRequired,
                    systemSettingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
                    canRequestDirectly: false,
                    canAutoFix: false
                )
            )

            // 2. Removable & External Volumes Access
            let volumesReadable = FileManager.default.isReadableFile(atPath: "/Volumes")
            let driveExists = FileManager.default.fileExists(atPath: activeDrivePath)
            let driveReadable = driveExists && FileManager.default.isReadableFile(atPath: activeDrivePath)
            let removableState: PermissionGrantState
            let removableDetail: String
            if driveReadable {
                removableState = .granted
                removableDetail = "Granted — able to read /Volumes and active drive '\(activeDrivePath)'."
            } else if volumesReadable && !driveExists {
                removableState = .granted
                removableDetail = "Allowed for /Volumes (connect '\(activeDrivePath)' to inspect it)."
            } else {
                removableState = .actionRequired
                removableDetail = "Access to external/removable volumes is restricted in Privacy & Security → Files and Folders."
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

            // 3. macOS Notifications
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
                    subtitle: "Sends native alerts when 15–20 minute restores, backups, or SHA-256 verifications complete.",
                    detail: notifDetail,
                    state: notifItemState,
                    systemSettingsURL: "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
                    canRequestDirectly: notifStatus == .notDetermined,
                    canAutoFix: false
                )
            )

            // 4. Administrator Elevation (osascript)
            let osascriptAvailable = FileManager.default.isExecutableFile(atPath: "/usr/bin/osascript")
            items.append(
                ManagedPermissionItem(
                    id: .adminAutomation,
                    title: "Administrator Privileges & Automation",
                    subtitle: "Used on demand to run root diskutil erase, asr restore, and createinstallmedia securely.",
                    detail: osascriptAvailable
                        ? "Ready — macOS will prompt for your admin password when running destructive disk actions."
                        : "/usr/bin/osascript is unavailable on this system.",
                    state: osascriptAvailable ? .granted : .unavailable,
                    systemSettingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation",
                    canRequestDirectly: true,
                    canAutoFix: false
                )
            )

            // 5. Bundled CLI Executable Permissions (+x)
            let cliStatus = Self.checkCLIExecutableBits(activeDrivePath: activeDrivePath)
            items.append(
                ManagedPermissionItem(
                    id: .cliExecutables,
                    title: "Bundled CLI Executable Bits (+x)",
                    subtitle: "Ensures bundled macdeploy.sh, sysprep.sh, and deployed /Volumes/.../macdeploy can execute directly.",
                    detail: cliStatus.detail,
                    state: cliStatus.allExecutable ? .granted : .actionRequired,
                    systemSettingsURL: nil,
                    canRequestDirectly: false,
                    canAutoFix: !cliStatus.allExecutable
                )
            )

            // 6. Active Imaging Drive Read/Write Access
            let (writableState, writableDetail) = Self.checkImagingDriveWritable(activeDrivePath: activeDrivePath)
            items.append(
                ManagedPermissionItem(
                    id: .imagingDriveWritable,
                    title: "Imaging Drive Write Access",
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

    nonisolated func requestNotifications() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    /// Runs a harmless `id -u` check through macOS admin authentication so technicians can verify
    /// elevation works cleanly without modifying any disks.
    nonisolated func testAdministratorElevation() async -> (success: Bool, message: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", "do shell script \"/usr/bin/id -u\" with administrator privileges"]
                process.standardInput = FileHandle.nullDevice
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForWriting.close()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    try? outPipe.fileHandleForReading.close()
                    try? errPipe.fileHandleForReading.close()
                    process.waitUntilExit()

                    if process.terminationStatus == 0 {
                        let uid = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        continuation.resume(returning: (uid == "0", uid == "0" ? "Administrator elevation verified (effective UID 0)." : "Unexpected UID: \(uid)"))
                    } else {
                        let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Cancelled or denied."
                        continuation.resume(returning: (false, errMsg))
                    }
                } catch {
                    continuation.resume(returning: (false, error.localizedDescription))
                }
            }
        }
    }

    /// Sets `0o755` executable permissions on bundled `macdeploy.sh`, `sysprep.sh`, and any deployed root launcher.
    nonisolated func repairCLIExecutablePermissions(activeDrivePath: String) async -> String {
        await Task.detached(priority: .userInitiated) {
            var fixed: [String] = []
            var failures: [String] = []

            let targets: [URL?] = [
                Bundle.main.url(forResource: "macdeploy", withExtension: "sh"),
                Bundle.main.url(forResource: "sysprep", withExtension: "sh"),
                URL(fileURLWithPath: activeDrivePath).appendingPathComponent("macdeploy")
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
                return "Repaired executable permissions (+x) on: \(fixed.joined(separator: ", "))."
            }
            return "Fixed: \(fixed.joined(separator: ", ")). Failed: \(failures.joined(separator: "; "))."
        }.value
    }

    nonisolated static func computeReadinessSummary(items: [ManagedPermissionItem]) -> (granted: Int, total: Int) {
        let granted = items.filter { $0.state == .granted }.count
        return (granted, items.count)
    }

    // MARK: - Private Probes

    private nonisolated func fetchNotificationAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    private nonisolated static func checkFullDiskAccess() -> Bool {
        let probePaths = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            NSHomeDirectory() + "/Library/Safari/CloudTabs.db"
        ]
        for path in probePaths {
            if FileManager.default.fileExists(atPath: path),
               FileManager.default.isReadableFile(atPath: path) {
                return true
            }
        }
        return false
    }

    private nonisolated static func checkCLIExecutableBits(activeDrivePath: String) -> (allExecutable: Bool, detail: String) {
        let fm = FileManager.default
        var missingExec: [String] = []

        for (name, ext) in [("macdeploy", "sh"), ("sysprep", "sh")] {
            if let url = Bundle.main.url(forResource: name, withExtension: ext) {
                if !fm.isExecutableFile(atPath: url.path) {
                    missingExec.append(url.lastPathComponent)
                }
            } else {
                missingExec.append("\(name).\(ext) (missing)")
            }
        }

        let deployedLauncher = URL(fileURLWithPath: activeDrivePath).appendingPathComponent("macdeploy")
        if fm.fileExists(atPath: deployedLauncher.path) && !fm.isExecutableFile(atPath: deployedLauncher.path) {
            missingExec.append("deployed macdeploy launcher")
        }

        if missingExec.isEmpty {
            return (true, "All bundled & deployed CLI scripts have +x executable permissions.")
        }
        return (false, "Needs +x permission on: \(missingExec.joined(separator: ", ")). Click Repair to fix automatically.")
    }

    private nonisolated static func checkImagingDriveWritable(activeDrivePath: String) -> (PermissionGrantState, String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: activeDrivePath) else {
            return (.unavailable, "Drive '\(activeDrivePath)' is not currently mounted.")
        }
        if fm.isWritableFile(atPath: activeDrivePath) {
            return (.granted, "Drive '\(activeDrivePath)' is mounted read-write and ready for backups & logs.")
        }
        return (.actionRequired, "Drive '\(activeDrivePath)' is read-only (check format/permissions or unlock volume).")
    }
}
