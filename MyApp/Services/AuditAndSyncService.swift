//
//  AuditAndSyncService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Darwin
import Foundation
import os
import UserNotifications

nonisolated struct AuditAndSyncService: Sendable {
    static let csvAppendLock = OSAllocatedUnfairLock()
    private static var supportsUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    // MARK: - Audit CSV Loading, Filtering, Formatting & Summary Stats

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

    nonisolated static func computeSummaryStats(entries: [AuditLogEntry], now: Date = Date()) -> AuditSummaryStats {
        let total = entries.count
        guard total > 0 else {
            return AuditSummaryStats(
                totalCount: 0,
                todayCount: 0,
                successCount: 0,
                passRatePercent: 0,
                averageDurationSeconds: 0
            )
        }
        let calendar = Calendar.current
        let todayCount = entries.filter { entry in
            guard let date = entry.parsedDate else { return false }
            return calendar.isDate(date, inSameDayAs: now)
        }.count
        let successCount = entries.filter(\.isSuccess).count
        let passRate = (Double(successCount) / Double(total)) * 100.0
        let totalDuration = entries.reduce(0) { $0 + max(0, $1.durationSeconds) }
        return AuditSummaryStats(
            totalCount: total,
            todayCount: todayCount,
            successCount: successCount,
            passRatePercent: passRate,
            averageDurationSeconds: totalDuration / total
        )
    }

    nonisolated static func distinctOperators(entries: [AuditLogEntry]) -> [String] {
        var seen: Set<String> = []
        for entry in entries {
            if let op = entry.parsedOperator, !op.isEmpty {
                seen.insert(op)
            }
        }
        return seen.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    nonisolated static func computeOperatorStats(
        entries: [AuditLogEntry],
        now: Date = Date()
    ) -> [AuditOperatorStats] {
        let calendar = Calendar.current
        var grouped: [String: [AuditLogEntry]] = [:]
        for entry in entries {
            guard let op = entry.parsedOperator, !op.isEmpty else { continue }
            grouped[op, default: []].append(entry)
        }
        return grouped.map { op, opEntries in
            let total = opEntries.count
            let todayCount = opEntries.filter { e in
                guard let d = e.parsedDate else { return false }
                return calendar.isDate(d, inSameDayAs: now)
            }.count
            let successCount = opEntries.filter(\.isSuccess).count
            let passRate = total > 0 ? (Double(successCount) / Double(total)) * 100.0 : 0
            return AuditOperatorStats(
                operatorName: op,
                totalCount: total,
                todayCount: todayCount,
                successCount: successCount,
                passRatePercent: passRate
            )
        }
        .sorted { lhs, rhs in
            if lhs.totalCount != rhs.totalCount {
                return lhs.totalCount > rhs.totalCount
            }
            return lhs.operatorName.localizedCaseInsensitiveCompare(rhs.operatorName) == .orderedAscending
        }
    }

    nonisolated static func filterEntries(
        _ entries: [AuditLogEntry],
        searchText: String,
        statusFilter: AuditStatusFilter,
        modeFilter: AuditModeFilter = .all,
        dateFilter: AuditDateFilter,
        operatorFilter: String = "",
        now: Date = Date()
    ) -> [AuditLogEntry] {
        let calendar = Calendar.current
        let normalizedOperatorFilter = operatorFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            switch statusFilter {
            case .all: break
            case .passed: if !entry.isSuccess { return false }
            case .failed: if entry.isSuccess { return false }
            }

            if !normalizedOperatorFilter.isEmpty {
                guard let op = entry.parsedOperator,
                      op.caseInsensitiveCompare(normalizedOperatorFilter) == .orderedSame else {
                    return false
                }
            }

            switch modeFilter {
            case .all: break
            case .tdm:
                if !entry.mode.localizedCaseInsensitiveContains("tdm") { return false }
            case .recovery:
                if !entry.mode.localizedCaseInsensitiveContains("recovery") { return false }
            case .backup:
                if !entry.mode.localizedCaseInsensitiveContains("backup") { return false }
            case .intelT2DFU:
                let m = entry.mode.lowercased()
                if !(m.contains("t2") || m.contains("bridgeos") || m.contains("intel_t2")) { return false }
            case .appleSiliconDFU:
                let m = entry.mode.lowercased()
                if !(m.contains("m_series") || m.contains("apple_silicon") || m.contains("dfu_restore") || m.contains("dfu_revive") || m.contains("oobe")) || m.contains("t2") { return false }
            }

            if dateFilter != .allTime {
                guard let date = entry.parsedDate else { return false }
                switch dateFilter {
                case .allTime: break
                case .today:
                    if !calendar.isDate(date, inSameDayAs: now) { return false }
                case .last7Days:
                    let cutoff = calendar.date(byAdding: .day, value: -7, to: now) ?? now
                    if date < cutoff { return false }
                case .last30Days:
                    let cutoff = calendar.date(byAdding: .day, value: -30, to: now) ?? now
                    if date < cutoff { return false }
                }
            }

            if !searchText.isEmpty {
                let q = searchText
                let matched = entry.serial.localizedCaseInsensitiveContains(q)
                    || entry.modelID.localizedCaseInsensitiveContains(q)
                    || entry.modelName.localizedCaseInsensitiveContains(q)
                    || entry.image.localizedCaseInsensitiveContains(q)
                    || entry.mode.localizedCaseInsensitiveContains(q)
                    || entry.notes.localizedCaseInsensitiveContains(q)
                if !matched { return false }
            }

            return true
        }
    }

    nonisolated static let auditCSVHeader = "Timestamp,Mode,Serial,ModelID,ModelName,CPU,RAM_GB,SSD,SMART,BatteryCycles,Image,OSLabel,DurationSeconds,Status,Notes"

    nonisolated static func formatAuditCSV(entries: [AuditLogEntry]) -> String {
        var lines = [auditCSVHeader]
        for e in entries {
            let cols = [
                e.timestamp, e.mode, e.serial, e.modelID, e.modelName,
                e.cpu, e.ramGB, e.ssd, e.smart, e.batteryCycles,
                e.image, e.osLabel, String(e.durationSeconds), e.status, e.notes
            ].map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
            lines.append(cols.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Stamps `Operator=<username>` into column 15 (`notes`) of an RFC-4180 CSV audit row.
    nonisolated static func stampOperator(_ operatorUsername: String?, intoCSVRow csvRow: String) -> String {
        let cleaned = (operatorUsername ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return csvRow }
        var cols = parseCSVRow(csvRow)
        guard cols.count >= 14 else { return csvRow }
        if cols.count == 14 {
            cols.append("Operator=\(cleaned)")
        } else {
            let existing = cols[14]
            if !existing.contains("Operator=") {
                cols[14] = existing.isEmpty ? "Operator=\(cleaned)" : "\(existing) | Operator=\(cleaned)"
            }
        }
        return cols.map { field in
            let escaped = field.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }.joined(separator: ",")
    }

    /// Appends a single pre-formatted CSV row to `<drivePath>/logs/restore_history.csv`
    /// from the unprivileged Swift host app when a privileged `osascript` child lacked
    /// macOS TCC write permission to the external imaging volume.
    nonisolated func appendRawAuditCSVRow(
        _ csvRow: String,
        toDrive drivePath: String,
        operatorUsername: String? = nil
    ) async -> Bool {
        let trimmed = Self.stampOperator(operatorUsername, intoCSVRow: csvRow)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return await Task.detached(priority: .utility) {
            Self.csvAppendLock.withLock {
                let fm = FileManager.default
                let logsDir = URL(fileURLWithPath: drivePath).appendingPathComponent("logs", isDirectory: true)
                let csvURL = logsDir.appendingPathComponent("restore_history.csv")
                do {
                    try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
                    if !fm.fileExists(atPath: csvURL.path) {
                        let initial = Self.auditCSVHeader + "\n" + trimmed + "\n"
                        try initial.write(to: csvURL, atomically: true, encoding: .utf8)
                    } else {
                        let handle = try FileHandle(forUpdating: csvURL)
                        defer { try? handle.close() }
                        let endOffset = try handle.seekToEnd()
                        var prefix = ""
                        if endOffset > 0 {
                            try handle.seek(toOffset: endOffset - 1)
                            let lastByte = try handle.read(upToCount: 1)
                            if lastByte?.first != 0x0A {
                                prefix = "\n"
                            }
                            try handle.seekToEnd()
                        }
                        if let data = (prefix + trimmed + "\n").data(using: .utf8) {
                            try handle.write(contentsOf: data)
                        }
                    }
                    return true
                } catch {
                    return false
                }
            }
        }.value
    }

    /// Parses RFC-4180 CSV text including quoted fields containing embedded newlines or commas.
    nonisolated static func parseAuditCSV(_ text: String) -> [AuditLogEntry] {
        let records = parseCSVRecords(text)
        guard records.count > 1 else { return [] }

        var entries: [AuditLogEntry] = []
        for cols in records.dropFirst() {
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

    nonisolated static func parseCSVRecords(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(text)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(c)
                }
            } else {
                if c == "\"" {
                    inQuotes = true
                } else if c == "," {
                    row.append(field)
                    field = ""
                } else if c == "\r" {
                    if i + 1 < chars.count && chars[i + 1] == "\n" {
                        i += 1
                    }
                    row.append(field)
                    if !(row.count == 1 && row[0].trimmingCharacters(in: .whitespaces).isEmpty) {
                        records.append(row)
                    }
                    row = []
                    field = ""
                } else if c == "\n" {
                    row.append(field)
                    if !(row.count == 1 && row[0].trimmingCharacters(in: .whitespaces).isEmpty) {
                        records.append(row)
                    }
                    row = []
                    field = ""
                } else {
                    field.append(c)
                }
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            if !(row.count == 1 && row[0].trimmingCharacters(in: .whitespaces).isEmpty) {
                records.append(row)
            }
        }
        return records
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

    // MARK: - Persistent Per-Job Log Archiving

    nonisolated func saveJobLog(
        title: String,
        lines: [String],
        toDrive drivePath: String
    ) async -> URL? {
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let logsBase: URL
            if fm.isWritableFile(atPath: drivePath) {
                logsBase = URL(fileURLWithPath: drivePath).appendingPathComponent("logs/jobs", isDirectory: true)
            } else {
                logsBase = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                    .appendingPathComponent("YesRestoreBackup/logs/jobs", isDirectory: true)
                    ?? fm.temporaryDirectory.appendingPathComponent("YesRestoreBackup-Logs", isDirectory: true)
            }

            do {
                try fm.createDirectory(at: logsBase, withIntermediateDirectories: true)
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = "yyyyMMdd_HHmmss"
                let stamp = df.string(from: Date())
                let slug = title
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }
                    .joined(separator: "_")
                    .prefix(40)
                let uniqueSuffix = String(UUID().uuidString.prefix(6)).lowercased()
                let fileURL = logsBase.appendingPathComponent("\(stamp)_\(slug.isEmpty ? "job" : String(slug))_\(uniqueSuffix).log")
                let body = lines.joined(separator: "\n") + "\n"
                try body.write(to: fileURL, atomically: true, encoding: .utf8)
                return fileURL
            } catch {
                return nil
            }
        }.value
    }

    nonisolated func listSavedJobLogs(inDrive drivePath: String) async -> [SavedJobLogFile] {
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var searchDirs: [URL] = [
                URL(fileURLWithPath: drivePath).appendingPathComponent("logs/jobs", isDirectory: true)
            ]
            if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                searchDirs.append(appSupport.appendingPathComponent("YesRestoreBackup/logs/jobs", isDirectory: true))
            }

            var items: [SavedJobLogFile] = []
            for dir in searchDirs where fm.fileExists(atPath: dir.path) {
                if let urls = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for url in urls where url.pathExtension.lowercased() == "log" {
                        let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                        items.append(
                            SavedJobLogFile(
                                id: url.path,
                                fileURL: url,
                                fileName: url.lastPathComponent,
                                modifiedDate: vals?.contentModificationDate ?? Date.distantPast,
                                sizeBytes: Int64(vals?.fileSize ?? 0)
                            )
                        )
                    }
                }
            }
            return items.sorted { $0.modifiedDate > $1.modifiedDate }
        }.value
    }

    nonisolated func readJobLog(at url: URL) async -> String {
        await Task.detached(priority: .utility) {
            (try? String(contentsOf: url, encoding: .utf8)) ?? "Unable to read log file at \(url.path)."
        }.value
    }

    // MARK: - Self-Diagnostics & Preflight Checks

    nonisolated func runPreflightChecks(activeDrivePath: String) async -> [PreflightCheckItem] {
        await Task.detached(priority: .utility) {
            var checks: [PreflightCheckItem] = []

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

            let bundledNames = [
                ("macdeploy", "sh"),
                ("recovery_restore", "sh"),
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
                    detail: "Self-contained macdeploy.sh, Bash 3.2 recovery_restore.sh, sysprep.sh, and Intel model database bundled inside .app.",
                    severity: .ok
                ))
            } else {
                checks.append(PreflightCheckItem(
                    title: "Missing Bundled Resources",
                    detail: missingResources.joined(separator: ", "),
                    severity: .error
                ))
            }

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

            let tccFD = Darwin.open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
            let tccReadable: Bool
            if tccFD >= 0 {
                Darwin.close(tccFD)
                tccReadable = true
            } else {
                tccReadable = false
            }
            checks.append(PreflightCheckItem(
                title: "Full Disk Access (FDA)",
                detail: tccReadable
                    ? "Granted — direct volume inspection enabled."
                    : "Not detected. Grant Full Disk Access in System Settings for smoother captures.",
                severity: tccReadable ? .ok : .warning
            ))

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

            try fm.createDirectory(at: driveURL.appendingPathComponent("imgs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: driveURL.appendingPathComponent("ipsw"), withIntermediateDirectories: true)
            try fm.createDirectory(at: driveURL.appendingPathComponent("installers"), withIntermediateDirectories: true)
            try fm.createDirectory(at: driveURL.appendingPathComponent("logs/jobs"), withIntermediateDirectories: true)

            let sourceBundle = Bundle.main.bundleURL
            let destAppURL = driveURL.appendingPathComponent("Yes Restore & Backup.app", isDirectory: true)

            if sourceBundle.standardizedFileURL != destAppURL.standardizedFileURL {
                let stagedAppURL = driveURL.appendingPathComponent(".Yes Restore & Backup.app.staging-\(UUID().uuidString)", isDirectory: true)
                defer {
                    if fm.fileExists(atPath: stagedAppURL.path) {
                        try? fm.removeItem(at: stagedAppURL)
                    }
                }
                try fm.copyItem(at: sourceBundle, to: stagedAppURL)
                if fm.fileExists(atPath: destAppURL.path) {
                    _ = try fm.replaceItemAt(destAppURL, withItemAt: stagedAppURL)
                } else {
                    try fm.moveItem(at: stagedAppURL, to: destAppURL)
                }
            }

            // Preserve the copied .app bundle's macOS codesign seal; only set +x on resources
            // if the copied bundle is unsigned.
            let signCheck = Process()
            signCheck.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            signCheck.arguments = ["-d", destAppURL.path]
            signCheck.standardOutput = FileHandle.nullDevice
            signCheck.standardError = FileHandle.nullDevice
            let isSigned: Bool = {
                do {
                    try signCheck.run()
                    signCheck.waitUntilExit()
                    return signCheck.terminationStatus == 0
                } catch {
                    return false
                }
            }()
            if !isSigned {
                let resourcesURL = destAppURL.appendingPathComponent("Contents/Resources", isDirectory: true)
                for scriptName in ["macdeploy.sh", "recovery_restore.sh", "sysprep.sh", "yes-vdm-helper", "yes-apfs-efi-embed"] {
                    let scriptURL = resourcesURL.appendingPathComponent(scriptName)
                    if fm.fileExists(atPath: scriptURL.path) {
                        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
                    }
                }
            }

            let launcherURL = driveURL.appendingPathComponent("macdeploy")
            let launcherContent = """
            #!/bin/bash
            # Yes Restore & Backup — Recovery & macOS CLI Launcher
            # Developed by Muhammad Muzammal Ashraf
            SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
            RES_DIR="$SCRIPT_DIR/Yes Restore & Backup.app/Contents/Resources"
            if [ -x /bin/zsh ] && [ -f "$RES_DIR/macdeploy.sh" ]; then
                exec /bin/zsh -f "$RES_DIR/macdeploy.sh" "$@"
            elif [ -f "$RES_DIR/recovery_restore.sh" ]; then
                exec /bin/bash "$RES_DIR/recovery_restore.sh" "$@"
            else
                echo "ERROR: Engine scripts not found in $RES_DIR" >&2
                exit 1
            fi
            """
            try launcherContent.write(to: launcherURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherURL.path)

            return "Deployed standalone 'Yes Restore & Backup.app' and Recovery CLI launcher to \(driveURL.path). In macOS Recovery Terminal, run: \(launcherURL.path)"
        }.value
    }

    // MARK: - Native Completion Notifications

    nonisolated func requestNotificationPermission() {
        guard Self.supportsUserNotifications else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    nonisolated func postNotification(title: String, body: String) {
        guard Self.supportsUserNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
