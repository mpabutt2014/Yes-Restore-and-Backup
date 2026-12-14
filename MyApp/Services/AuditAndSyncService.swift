//
//  AuditAndSyncService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation
import UserNotifications

struct AuditAndSyncService: Sendable {

    // MARK: - Audit CSV Loading & Parsing

    nonisolated func loadAuditHistory(fromDrive drivePath: String) async -> [AuditLogEntry] {
        await Task.detached(priority: .userInitiated) {
            let csvURL = URL(fileURLWithPath: drivePath)
                .appendingPathComponent("logs/restore_history.csv")
            guard let text = try? String(contentsOf: csvURL, encoding: .utf8) else {
                return []
            }
            return Self.parseAuditCSV(text)
        }.value
    }

    nonisolated static func parseAuditCSV(_ text: String) -> [AuditLogEntry] {
        let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count > 1 else { return [] }

        var entries: [AuditLogEntry] = []
        for line in lines.dropFirst() {
            let cols = parseCSVRow(line)
            guard cols.count >= 14 else { continue }
            entries.append(
                AuditLogEntry(
                    id: UUID(),
                    timestamp: cols[0],
                    mode: cols[1],
                    serial: cols[2],
                    modelID: cols[3],
                    modelName: cols[4],
                    cpu: cols[5],
                    ramGB: cols[6],
                    ssd: cols[7],
                    smart: cols[8],
                    batteryCycles: cols[9],
                    image: cols[10],
                    osLabel: cols[11],
                    durationSeconds: Int(cols[12]) ?? 0,
                    status: cols[13],
                    notes: cols.count > 14 ? cols[14] : ""
                )
            )
        }
        return entries.reversed()
    }

    nonisolated static func parseCSVRow(_ row: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        let chars = Array(row)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                if inQuotes && i + 1 < chars.count && chars[i + 1] == "\"" {
                    current.append("\"")
                    i += 1
                } else {
                    inQuotes.toggle()
                }
            } else if c == "," && !inQuotes {
                result.append(current)
                current = ""
            } else {
                current.append(c)
            }
            i += 1
        }
        result.append(current)
        return result
    }

    // MARK: - Self-Diagnostics & Preflight Checks

    nonisolated func runPreflightChecks(activeDrivePath: String) async -> [PreflightCheckItem] {
        await Task.detached(priority: .utility) {
            var checks: [PreflightCheckItem] = []

            // 1. Required built-in macOS tools
            let requiredTools = [
                "/usr/sbin/asr",
                "/usr/sbin/diskutil",
                "/usr/bin/hdiutil",
                "/usr/bin/tmutil",
                "/usr/sbin/softwareupdate",
                "/usr/bin/shasum"
            ]
            let missingTools = requiredTools.filter { !FileManager.default.isExecutableFile(atPath: $0) }
            if missingTools.isEmpty {
                checks.append(PreflightCheckItem(
                    title: "macOS Built-In Disk & Imaging Tools",
                    detail: "All 6 native tools (asr, diskutil, hdiutil, tmutil, softwareupdate, shasum) verified.",
                    severity: .ok
                ))
            } else {
                checks.append(PreflightCheckItem(
                    title: "Missing System Tools",
                    detail: missingTools.joined(separator: ", "),
                    severity: .error
                ))
            }

            // 2. Bundled CLI Engine & Catalog Resources
            let bundledNames = [
                ("macdeploy", "sh"),
                ("sysprep", "sh"),
                ("intel_models", "json"),
                ("intel_models", "tsv")
            ]
            let missingResources = bundledNames.compactMap { name, ext -> String? in
                Bundle.main.url(forResource: name, withExtension: ext) == nil ? "\(name).\(ext)" : nil
            }
            if missingResources.isEmpty {
                checks.append(PreflightCheckItem(
                    title: "Bundled Standalone CLI & Intel Catalog",
                    detail: "Self-contained macdeploy.sh, sysprep.sh, and Intel model database bundled inside .app.",
                    severity: .ok
                ))
            } else {
                checks.append(PreflightCheckItem(
                    title: "Missing Bundled Resources",
                    detail: missingResources.joined(separator: ", "),
                    severity: .error
                ))
            }

            // 3. Sequoia 15.2 ASR regression guard
            let osVer = ProcessInfo.processInfo.operatingSystemVersion
            if osVer.majorVersion == 15 && osVer.minorVersion == 2 {
                checks.append(PreflightCheckItem(
                    title: "macOS 15.2 ASR Regression Warning",
                    detail: "macOS 15.2 has a known Apple asr Resource Busy bug (fixed in 15.3+). Update Host macOS if backup fails.",
                    severity: .warning
                ))
            } else {
                checks.append(PreflightCheckItem(
                    title: "Host macOS Version",
                    detail: "macOS \(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion) — Compatible.",
                    severity: .ok
                ))
            }

            // 4. Full Disk Access probe (reading /Library/Application Support/com.apple.TCC/TCC.db)
            let tccReadable = FileManager.default.isReadableFile(
                atPath: "/Library/Application Support/com.apple.TCC/TCC.db"
            )
            checks.append(PreflightCheckItem(
                title: "Full Disk Access (FDA)",
                detail: tccReadable
                    ? "Granted — direct volume inspection enabled."
                    : "Not detected. Grant Full Disk Access in System Settings for smoother captures.",
                severity: tccReadable ? .ok : .warning
            ))

            // 5. Imaging drive status & free space
            let driveURL = URL(fileURLWithPath: activeDrivePath)
            let driveExists = FileManager.default.fileExists(atPath: driveURL.path)
            if driveExists {
                let vals = try? driveURL.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
                let avail = Int64(vals?.volumeAvailableCapacity ?? 0)
                let total = Int64(vals?.volumeTotalCapacity ?? 0)
                let availText = ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)
                let totalText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                let lowSpace = avail < (40 * 1_073_741_824)
                checks.append(PreflightCheckItem(
                    title: "Imaging Drive (\(driveURL.lastPathComponent))",
                    detail: "\(availText) free of \(totalText)\(lowSpace ? " — low space for new backups" : "")",
                    severity: lowSpace ? .warning : .ok
                ))
            } else {
                checks.append(PreflightCheckItem(
                    title: "Imaging Drive Not Mounted",
                    detail: "Path '\(activeDrivePath)' is not currently mounted.",
                    severity: .warning
                ))
            }

            return checks
        }.value
    }

    // MARK: - One-Click Deploy Standalone App + Recovery CLI to External SSD

    nonisolated func deployToDrive(targetDrivePath: String) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let driveURL = URL(fileURLWithPath: targetDrivePath, isDirectory: true)
            guard fm.fileExists(atPath: driveURL.path) else {
                throw NSError(domain: "YesRestoreBackup", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Target drive is not mounted: \(targetDrivePath)"
                ])
            }

            // Ensure imgs/ and logs/ directories exist without touching existing files
            try fm.createDirectory(at: driveURL.appendingPathComponent("imgs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: driveURL.appendingPathComponent("logs"), withIntermediateDirectories: true)

            let sourceBundle = Bundle.main.bundleURL
            let destAppURL = driveURL.appendingPathComponent("Yes Restore & Backup.app", isDirectory: true)

            // Copy standalone .app bundle unless we are already running from that exact destination
            if sourceBundle.standardizedFileURL != destAppURL.standardizedFileURL {
                if fm.fileExists(atPath: destAppURL.path) {
                    try fm.removeItem(at: destAppURL)
                }
                try fm.copyItem(at: sourceBundle, to: destAppURL)
            }

            // Guarantee executable bits on bundled CLI scripts
            let resourcesURL = destAppURL.appendingPathComponent("Contents/Resources", isDirectory: true)
            for scriptName in ["macdeploy.sh", "sysprep.sh"] {
                let scriptURL = resourcesURL.appendingPathComponent(scriptName)
                if fm.fileExists(atPath: scriptURL.path) {
                    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
                }
            }

            // Write short root launcher `/Volumes/<drive>/macdeploy` for fast Recovery Terminal invocation
            let launcherURL = driveURL.appendingPathComponent("macdeploy")
            let launcherContent = """
            #!/bin/zsh
            # Yes Restore & Backup — Recovery & macOS CLI Launcher
            # Developed by Muhammad Muzammal Ashraf
            SCRIPT_DIR="${0:A:h}"
            exec /bin/zsh "$SCRIPT_DIR/Yes Restore & Backup.app/Contents/Resources/macdeploy.sh" "$@"
            """
            try launcherContent.write(to: launcherURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherURL.path)

            return "Deployed standalone 'Yes Restore & Backup.app' and Recovery CLI launcher to \(driveURL.path). In macOS Recovery Terminal, run: \(launcherURL.path)"
        }.value
    }

    // MARK: - Native Completion Notifications

    nonisolated func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    nonisolated func postNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
