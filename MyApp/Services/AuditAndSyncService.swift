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

@_silgen_name("flock")
nonisolated private func _posixFlock(_ fd: Int32, _ operation: Int32) -> Int32

nonisolated struct AuditAndSyncService: Sendable {
    private static let auditIOQueueKey = DispatchSpecificKey<UInt8>()
    private static let auditIOQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "com.yesrestorebackup.audit.csv.io", qos: .utility)
        queue.setSpecific(key: auditIOQueueKey, value: 1)
        return queue
    }()

    private static var supportsUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    /// Serializes in-process audit I/O on a dedicated `DispatchQueue` (never spinning an unfair lock
    /// across USB disk I/O) and coordinates cross-process access via POSIX `flock` on a
    /// `.restore_history.lock` sidecar file. Re-entrant on `auditIOQueue` so multi-file merges can
    /// acquire multiple locks in canonical path order without deadlocking.
    nonisolated static func withAuditFileLock<T>(
        csvURL: URL,
        exclusive: Bool = true,
        _ body: () throws -> T
    ) rethrows -> T {
        if DispatchQueue.getSpecific(key: auditIOQueueKey) == 1 {
            return try performLockedAuditIO(csvURL: csvURL, exclusive: exclusive, body)
        }
        return try auditIOQueue.sync {
            try performLockedAuditIO(csvURL: csvURL, exclusive: exclusive, body)
        }
    }

    private nonisolated static func performLockedAuditIO<T>(
        csvURL: URL,
        exclusive: Bool,
        _ body: () throws -> T
    ) rethrows -> T {
        let dirURL = csvURL.deletingLastPathComponent()
        let lockURL = dirURL.appendingPathComponent(".restore_history.lock")
        if exclusive {
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }
        var lockFD = Darwin.open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        if lockFD < 0 && !exclusive {
            // Read-only external volumes may deny O_CREAT|O_RDWR; try read-only open if lock exists.
            lockFD = Darwin.open(lockURL.path, O_RDONLY)
        }
        if lockFD >= 0 {
            let op = exclusive ? LOCK_EX : LOCK_SH
            while _posixFlock(lockFD, op) != 0 && errno == EINTR {}
        }
        defer {
            if lockFD >= 0 {
                _ = _posixFlock(lockFD, LOCK_UN)
                Darwin.close(lockFD)
            }
        }
        return try body()
    }

    /// ExFAT-safe atomic item replacement: attempts `FileManager.replaceItemAt` and falls back to
    /// `removeItem` + `moveItem` on filesystems (such as ExFAT/FAT32) that reject atomic replacement.
    nonisolated static func replaceOrMoveItem(
        at destURL: URL,
        with sourceURL: URL,
        using fm: FileManager = .default
    ) throws {
        if fm.fileExists(atPath: destURL.path) {
            do {
                _ = try fm.replaceItemAt(destURL, withItemAt: sourceURL)
            } catch {
                try fm.removeItem(at: destURL)
                try fm.moveItem(at: sourceURL, to: destURL)
            }
        } else {
            try fm.moveItem(at: sourceURL, to: destURL)
        }
    }

    private nonisolated static func writeAllPOSIX(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var totalWritten = 0
            while totalWritten < data.count {
                let n = Darwin.write(fd, base.advanced(by: totalWritten), data.count - totalWritten)
                if n > 0 {
                    totalWritten += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    // MARK: - Audit CSV Loading, Filtering, Formatting & Summary Stats

    nonisolated func loadAuditHistory(fromDrive drivePath: String) async -> [AuditLogEntry] {
        await Task.detached(priority: .userInitiated) {
            let csvURL = URL(fileURLWithPath: drivePath)
                .appendingPathComponent("logs/restore_history.csv")
            return Self.withAuditFileLock(csvURL: csvURL, exclusive: false) {
                guard let text = try? String(contentsOf: csvURL, encoding: .utf8) else {
                    return []
                }
                return Self.parseAuditCSV(text)
            }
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
            let fm = FileManager.default
            let logsDir = URL(fileURLWithPath: drivePath).appendingPathComponent("logs", isDirectory: true)
            let csvURL = logsDir.appendingPathComponent("restore_history.csv")
            return Self.withAuditFileLock(csvURL: csvURL, exclusive: true) {
                do {
                    try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
                    var fileSize: Int64 = 0
                    var needsLeadingNewline = false
                    if fm.fileExists(atPath: csvURL.path) {
                        let attrs = try fm.attributesOfItem(atPath: csvURL.path)
                        fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                        if fileSize > 0 {
                            let readFD = Darwin.open(csvURL.path, O_RDONLY)
                            if readFD >= 0 {
                                defer { Darwin.close(readFD) }
                                var lastByte: UInt8 = 0
                                if Darwin.pread(readFD, &lastByte, 1, off_t(fileSize - 1)) == 1 && lastByte != 0x0A {
                                    needsLeadingNewline = true
                                }
                            }
                        }
                    }

                    let payloadString: String
                    if fileSize == 0 {
                        payloadString = Self.auditCSVHeader + "\n" + trimmed + "\n"
                    } else {
                        payloadString = (needsLeadingNewline ? "\n" : "") + trimmed + "\n"
                    }
                    guard let data = payloadString.data(using: .utf8) else { return false }

                    let fd = Darwin.open(csvURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
                    guard fd >= 0 else { return false }
                    defer { Darwin.close(fd) }

                    guard Self.writeAllPOSIX(fd: fd, data: data) else { return false }
                    _ = Darwin.fsync(fd)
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

    // MARK: - F4 Resilient Webhook Outbox (<drive>/logs/webhook_outbox.jsonl)

    private nonisolated static let maxWebhookOutboxItems = 500

    nonisolated static func loadWebhookOutbox(drivePath: String) -> [WebhookOutboxItem] {
        let outboxURL = URL(fileURLWithPath: drivePath)
            .appendingPathComponent("logs/webhook_outbox.jsonl")
        return withAuditFileLock(csvURL: outboxURL, exclusive: false) {
            loadWebhookOutboxUnlocked(at: outboxURL)
        }
    }

    nonisolated static func saveWebhookOutbox(_ items: [WebhookOutboxItem], drivePath: String) {
        let outboxURL = URL(fileURLWithPath: drivePath)
            .appendingPathComponent("logs/webhook_outbox.jsonl")
        withAuditFileLock(csvURL: outboxURL, exclusive: true) {
            saveWebhookOutboxUnlocked(items, at: outboxURL)
        }
    }

    nonisolated static func enqueueWebhookOutboxItem(_ item: WebhookOutboxItem, drivePath: String) {
        let outboxURL = URL(fileURLWithPath: drivePath)
            .appendingPathComponent("logs/webhook_outbox.jsonl")
        withAuditFileLock(csvURL: outboxURL, exclusive: true) {
            var existing = loadWebhookOutboxUnlocked(at: outboxURL)
            if let idx = existing.firstIndex(where: { $0.id == item.id }) {
                existing[idx] = item
            } else {
                existing.append(item)
            }
            if existing.count > maxWebhookOutboxItems {
                existing = Array(existing.suffix(maxWebhookOutboxItems))
            }
            saveWebhookOutboxUnlocked(existing, at: outboxURL)
        }
    }

    private nonisolated static func loadWebhookOutboxUnlocked(at url: URL) -> [WebhookOutboxItem] {
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var items: [WebhookOutboxItem] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
            if let item = try? decoder.decode(WebhookOutboxItem.self, from: data) {
                items.append(item)
            }
        }
        return items
    }

    private nonisolated static func saveWebhookOutboxUnlocked(_ items: [WebhookOutboxItem], at url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if items.isEmpty {
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
            return
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            var lines: [String] = []
            lines.reserveCapacity(items.count)
            for item in items {
                if let data = try? encoder.encode(item),
                   let line = String(data: data, encoding: .utf8) {
                    lines.append(line)
                }
            }
            let payload = lines.joined(separator: "\n") + "\n"
            let tmpURL = dir.appendingPathComponent(".webhook_outbox.\(UUID().uuidString).tmp")
            defer {
                if fm.fileExists(atPath: tmpURL.path) {
                    try? fm.removeItem(at: tmpURL)
                }
            }
            try payload.write(to: tmpURL, atomically: true, encoding: .utf8)
            try replaceOrMoveItem(at: url, with: tmpURL, using: fm)
        } catch {
            // Silently ignore if external drive is read-only or temporarily unmounted
        }
    }

    // MARK: - F2 ECID↔Serial Pairing & Two-Stage Refurb Tickets (<drive>/logs/ecid_serial_map.json)

    private nonisolated static func normalizePairingECID(_ raw: String) -> String {
        var stripped = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = stripped.lowercased()
        if lower.hasPrefix("ecid-") || lower.hasPrefix("ecid:") {
            stripped = String(stripped.dropFirst(5))
        }
        return IntelT2DFUService.normalizeECID(stripped)
    }

    nonisolated static func loadECIDSerialMappings(drivePath: String) -> [String: ECIDSerialMapping] {
        let mapURL = URL(fileURLWithPath: drivePath)
            .appendingPathComponent("logs/ecid_serial_map.json")
        return withAuditFileLock(csvURL: mapURL, exclusive: false) {
            loadECIDSerialMappingsUnlocked(at: mapURL)
        }
    }

    nonisolated static func saveECIDSerialMapping(
        _ mapping: ECIDSerialMapping,
        drivePath: String
    ) -> [String: ECIDSerialMapping] {
        let mapURL = URL(fileURLWithPath: drivePath)
            .appendingPathComponent("logs/ecid_serial_map.json")
        return withAuditFileLock(csvURL: mapURL, exclusive: true) {
            var current = loadECIDSerialMappingsUnlocked(at: mapURL)
            let normECID = normalizePairingECID(mapping.ecid)
            let normSerial = SerialBarcodeNormalizer.normalize(mapping.serial)
            guard !normECID.isEmpty, !normSerial.isEmpty else {
                return current
            }
            let existing = current[normECID]
            let resolvedModelID = mapping.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (existing?.modelID ?? "")
                : mapping.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedModelName = mapping.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (existing?.modelName ?? "")
                : mapping.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedMapping = ECIDSerialMapping(
                ecid: normECID,
                serial: normSerial,
                modelID: resolvedModelID,
                modelName: resolvedModelName,
                updatedAt: mapping.updatedAt
            )
            current[normECID] = normalizedMapping
            saveECIDSerialMappingsUnlocked(current, at: mapURL)
            return current
        }
    }

    private nonisolated static func loadECIDSerialMappingsUnlocked(at url: URL) -> [String: ECIDSerialMapping] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return [:]
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([String: ECIDSerialMapping].self, from: data) else {
            return [:]
        }
        var normalized: [String: ECIDSerialMapping] = [:]
        for (key, value) in decoded {
            let normECID = normalizePairingECID(value.ecid.isEmpty ? key : value.ecid)
            let normSerial = SerialBarcodeNormalizer.normalize(value.serial)
            guard !normECID.isEmpty, !normSerial.isEmpty else { continue }
            normalized[normECID] = ECIDSerialMapping(
                ecid: normECID,
                serial: normSerial,
                modelID: value.modelID,
                modelName: value.modelName,
                updatedAt: value.updatedAt
            )
        }
        return normalized
    }

    private nonisolated static func saveECIDSerialMappingsUnlocked(
        _ mappings: [String: ECIDSerialMapping],
        at url: URL
    ) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(mappings)
            let tmpURL = dir.appendingPathComponent(".ecid_serial_map.\(UUID().uuidString).tmp")
            defer {
                if fm.fileExists(atPath: tmpURL.path) {
                    try? fm.removeItem(at: tmpURL)
                }
            }
            try data.write(to: tmpURL, options: .atomic)
            try replaceOrMoveItem(at: url, with: tmpURL, using: fm)
        } catch {
            // Silently ignore if external drive is read-only or temporarily unmounted
        }
    }

    /// Pairs Intel T2 DFU (Stage 1: BridgeOS) entries with Intel TDM (Stage 2: macOS) entries
    /// matching by normalized Serial Number or ECID (including persisted `ECIDSerialMapping` records).
    nonisolated static func buildTwoStageRefurbTickets(
        from entries: [AuditLogEntry],
        mappings: [String: ECIDSerialMapping]
    ) -> [TwoStageRefurbTicket] {
        var byECID: [String: ECIDSerialMapping] = [:]
        var bySerial: [String: ECIDSerialMapping] = [:]
        for (rawKey, mapping) in mappings {
            let normECID = normalizePairingECID(mapping.ecid.isEmpty ? rawKey : mapping.ecid)
            let normSerial = SerialBarcodeNormalizer.normalize(mapping.serial)
            guard !normECID.isEmpty else { continue }
            let canonical = ECIDSerialMapping(
                ecid: normECID,
                serial: normSerial,
                modelID: mapping.modelID,
                modelName: mapping.modelName,
                updatedAt: mapping.updatedAt
            )
            byECID[normECID] = canonical
            if !normSerial.isEmpty {
                if let existing = bySerial[normSerial] {
                    if canonical.updatedAt >= existing.updatedAt {
                        bySerial[normSerial] = canonical
                    }
                } else {
                    bySerial[normSerial] = canonical
                }
            }
        }

        var knownStage2Serials = Set<String>(bySerial.keys)
        for entry in entries {
            let modeLower = entry.mode.lowercased()
            let isT2 = modeLower.contains("t2") || modeLower.contains("bridgeos") || modeLower.contains("intel_t2")
            let isTDM = modeLower.contains("tdm") && !isT2
            if isTDM {
                let norm = SerialBarcodeNormalizer.normalize(entry.serial)
                if !norm.isEmpty && norm != "UNKNOWN" && norm != "NA" && norm != "NONE" {
                    knownStage2Serials.insert(norm)
                }
            }
        }

        func extractECIDFromNotes(_ notes: String) -> String? {
            for segment in notes.components(separatedBy: "|") {
                let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.lowercased().hasPrefix("ecid=") {
                    let val = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let norm = normalizePairingECID(val)
                    if !norm.isEmpty { return norm }
                }
            }
            return nil
        }

        func resolveIdentity(for entry: AuditLogEntry, isT2Mode: Bool) -> (serial: String, ecid: String, mapping: ECIDSerialMapping?) {
            let rawSerial = entry.serial.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerRaw = rawSerial.lowercased()
            let notesECID = extractECIDFromNotes(entry.notes)

            var resolvedECID = notesECID ?? ""
            var resolvedSerial = ""

            let isExplicitECIDToken = lowerRaw.hasPrefix("ecid-")
                || lowerRaw.hasPrefix("ecid:")
                || lowerRaw.hasPrefix("0x")
            let normalizedAsECID = normalizePairingECID(rawSerial)
            let normalizedAsSerial = SerialBarcodeNormalizer.normalize(rawSerial)
            let isPlaceholder = normalizedAsSerial.isEmpty
                || normalizedAsSerial == "UNKNOWN"
                || normalizedAsSerial == "NA"
                || normalizedAsSerial == "NONE"

            if isExplicitECIDToken || (!normalizedAsECID.isEmpty && byECID[normalizedAsECID] != nil) {
                if resolvedECID.isEmpty {
                    resolvedECID = normalizedAsECID
                }
            } else if !isPlaceholder {
                let isPureHex = !rawSerial.isEmpty && rawSerial.allSatisfy({ $0.isASCII && $0.isHexDigit })
                let matchesKnownStage2Serial = knownStage2Serials.contains(normalizedAsSerial)
                let looksLikeT2ECID = isT2Mode && isPureHex && (
                    rawSerial.count >= 13
                        || (rawSerial.count >= 8 && rawSerial.hasPrefix("00"))
                        || ((10...16).contains(rawSerial.count) && !matchesKnownStage2Serial)
                        || (rawSerial.count >= 8 && !SerialBarcodeNormalizer.isPlausibleAppleSerial(rawSerial))
                )
                if looksLikeT2ECID {
                    if resolvedECID.isEmpty {
                        resolvedECID = normalizedAsECID
                    }
                } else {
                    resolvedSerial = normalizedAsSerial
                }
            }

            var matchedMapping: ECIDSerialMapping? = nil
            if !resolvedECID.isEmpty, let m = byECID[resolvedECID] {
                matchedMapping = m
                if resolvedSerial.isEmpty && !m.serial.isEmpty {
                    resolvedSerial = m.serial
                }
            } else if !resolvedSerial.isEmpty, let m = bySerial[resolvedSerial] {
                matchedMapping = m
                if resolvedECID.isEmpty && !m.ecid.isEmpty {
                    resolvedECID = m.ecid
                }
            }

            return (resolvedSerial, resolvedECID, matchedMapping)
        }

        struct TicketAccumulator {
            var serial: String
            var ecid: String
            var modelName: String
            var t2Entry: AuditLogEntry?
            var tdmEntry: AuditLogEntry?
            var latestActivity: Date
        }

        var buckets: [String: TicketAccumulator] = [:]

        // Seed buckets with all explicit ECID↔Serial mappings first
        for mapping in byECID.values {
            let key = !mapping.serial.isEmpty ? "SN:\(mapping.serial)" : "ECID:\(mapping.ecid)"
            let label = !mapping.modelName.isEmpty ? mapping.modelName : mapping.modelID
            buckets[key] = TicketAccumulator(
                serial: mapping.serial,
                ecid: mapping.ecid,
                modelName: label,
                t2Entry: nil,
                tdmEntry: nil,
                latestActivity: mapping.updatedAt
            )
        }

        func isNewer(_ candidate: AuditLogEntry, than existing: AuditLogEntry?) -> Bool {
            guard let existing else { return true }
            let cDate = candidate.parsedDate ?? .distantPast
            let eDate = existing.parsedDate ?? .distantPast
            if cDate != eDate {
                return cDate > eDate
            }
            return candidate.isSuccess && !existing.isSuccess
        }

        // First pass: register all Intel T2 DFU entries
        var tdmEntries: [AuditLogEntry] = []
        for entry in entries {
            let modeLower = entry.mode.lowercased()
            let isT2 = modeLower.contains("t2") || modeLower.contains("bridgeos") || modeLower.contains("intel_t2")
            let isTDM = modeLower.contains("tdm") && !isT2
            if isT2 {
                let id = resolveIdentity(for: entry, isT2Mode: true)
                guard !id.serial.isEmpty || !id.ecid.isEmpty else { continue }
                let key = !id.serial.isEmpty ? "SN:\(id.serial)" : "ECID:\(id.ecid)"
                let entryDate = entry.parsedDate ?? .distantPast
                let candidateModel = !entry.modelName.isEmpty
                    ? entry.modelName
                    : (!entry.modelID.isEmpty ? entry.modelID : (id.mapping?.modelName ?? ""))

                if var existing = buckets[key] {
                    if existing.serial.isEmpty { existing.serial = id.serial }
                    if existing.ecid.isEmpty { existing.ecid = id.ecid }
                    if existing.modelName.isEmpty && !candidateModel.isEmpty { existing.modelName = candidateModel }
                    if isNewer(entry, than: existing.t2Entry) {
                        existing.t2Entry = entry
                    }
                    if entryDate > existing.latestActivity {
                        existing.latestActivity = entryDate
                    }
                    buckets[key] = existing
                } else {
                    buckets[key] = TicketAccumulator(
                        serial: id.serial,
                        ecid: id.ecid,
                        modelName: candidateModel,
                        t2Entry: entry,
                        tdmEntry: nil,
                        latestActivity: entryDate
                    )
                }
            } else if isTDM {
                tdmEntries.append(entry)
            }
        }

        // Second pass: pair Intel TDM entries into matching T2 / mapped buckets
        for entry in tdmEntries {
            let id = resolveIdentity(for: entry, isT2Mode: false)
            guard !id.serial.isEmpty || !id.ecid.isEmpty else { continue }
            let primaryKey = !id.serial.isEmpty ? "SN:\(id.serial)" : "ECID:\(id.ecid)"
            let fallbackKey = !id.ecid.isEmpty ? "ECID:\(id.ecid)" : primaryKey

            let matchedKey: String?
            if buckets[primaryKey] != nil {
                matchedKey = primaryKey
            } else if buckets[fallbackKey] != nil {
                matchedKey = fallbackKey
            } else {
                matchedKey = nil
            }
            guard let key = matchedKey, var existing = buckets[key] else { continue }

            let entryDate = entry.parsedDate ?? .distantPast
            if existing.serial.isEmpty && !id.serial.isEmpty { existing.serial = id.serial }
            if existing.ecid.isEmpty && !id.ecid.isEmpty { existing.ecid = id.ecid }
            if existing.modelName.isEmpty {
                existing.modelName = !entry.modelName.isEmpty ? entry.modelName : entry.modelID
            }
            if isNewer(entry, than: existing.tdmEntry) {
                existing.tdmEntry = entry
            }
            if entryDate > existing.latestActivity {
                existing.latestActivity = entryDate
            }
            buckets[key] = existing
        }

        return buckets.values
            .sorted { lhs, rhs in
                if lhs.latestActivity != rhs.latestActivity {
                    return lhs.latestActivity > rhs.latestActivity
                }
                let lKey = lhs.serial.isEmpty ? lhs.ecid : lhs.serial
                let rKey = rhs.serial.isEmpty ? rhs.ecid : rhs.serial
                return lKey < rKey
            }
            .map { acc in
                TwoStageRefurbTicket(
                    serial: acc.serial,
                    ecid: acc.ecid,
                    modelName: acc.modelName.isEmpty ? "Intel T2 Mac" : acc.modelName,
                    t2Entry: acc.t2Entry,
                    tdmEntry: acc.tdmEntry
                )
            }
    }

    // MARK: - F3 Physical Bench Port Labels & USB Location ID Detection

    private nonisolated static let benchPortLabelsDefaultsKey = "YesRestoreBackup.BenchPortLabels"

    nonisolated static func loadBenchPortLabels() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: benchPortLabelsDefaultsKey) as? [String: String] ?? [:]
    }

    nonisolated static func saveBenchPortLabels(_ labels: [String: String]) {
        UserDefaults.standard.set(labels, forKey: benchPortLabelsDefaultsKey)
    }

    /// Lightweight `system_profiler SPUSBDataType -json` inspection returning a lookup table
    /// mapping connected BSD disk names (`disk4`), USB serial strings, and DFU ECIDs to their
    /// physical USB port `location_id` (e.g., `"0x01100000"`). Safe to call off the main thread.
    nonisolated static func detectConnectedPortLocationIDs() -> [String: String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPUSBDataType", "-json"]
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        let data: Data
        do {
            try process.run()
            try? pipe.fileHandleForWriting.close()
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            try? pipe.fileHandleForReading.close()
            process.waitUntilExit()
        } catch {
            return [:]
        }

        guard process.terminationStatus == 0,
              !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPUSBDataType"] as? [[String: Any]] else {
            return [:]
        }

        var result: [String: String] = [:]

        func walk(_ items: [[String: Any]]) {
            for node in items {
                if let rawLoc = node["location_id"] as? String {
                    let locToken = rawLoc
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .components(separatedBy: CharacterSet.whitespaces)
                        .first ?? ""
                    if !locToken.isEmpty {
                        if let rawSerial = node["serial_num"] as? String {
                            let trimmedSerial = rawSerial.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmedSerial.isEmpty {
                                result[trimmedSerial] = locToken
                                let normalizedSerial = SerialBarcodeNormalizer.normalize(trimmedSerial)
                                if !normalizedSerial.isEmpty {
                                    result[normalizedSerial] = locToken
                                }
                                // Apple DFU/Recovery USB serials include `ECID:<hex>`
                                if let range = trimmedSerial.range(of: "ECID:", options: .caseInsensitive) {
                                    let tail = trimmedSerial[range.upperBound...]
                                    let ecidRaw = String(tail.prefix(while: { $0.isHexDigit || $0 == "x" || $0 == "X" }))
                                    if !ecidRaw.isEmpty {
                                        result[ecidRaw] = locToken
                                        let normECID = IntelT2DFUService.normalizeECID(ecidRaw)
                                        if !normECID.isEmpty {
                                            result[normECID] = locToken
                                        }
                                    }
                                }
                            }
                        }
                        if let mediaList = node["Media"] as? [[String: Any]] {
                            for media in mediaList {
                                if let bsd = media["bsd_name"] as? String, !bsd.isEmpty {
                                    result[bsd] = locToken
                                }
                            }
                        }
                    }
                }
                if let children = node["_items"] as? [[String: Any]] {
                    walk(children)
                }
            }
        }

        walk(controllers)
        return result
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
                try Self.replaceOrMoveItem(at: destAppURL, with: stagedAppURL, using: fm)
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


// MARK: - Enterprise Completion Webhook Service (v3.0.0)

nonisolated enum CompletionWebhookService {
    struct DeliveryResult: Equatable, Sendable {
        let success: Bool
        let statusCode: Int?
        let message: String
    }

    static func buildPayload(
        from entry: AuditLogEntry,
        hostMac: String,
        hardwareQC: HardwareQCSnapshot?
    ) -> CompletionWebhookPayload {
        let modeLower = entry.mode.lowercased()
        let eventName: String
        if modeLower.contains("backup") {
            eventName = "backup.completed"
        } else if modeLower.contains("dfu") || modeLower.contains("t2") || modeLower.contains("m_series") {
            eventName = "dfu.completed"
        } else {
            eventName = "restore.completed"
        }

        let inferred = ModelCatalogService.inferOS(fromFileName: entry.osLabel.isEmpty ? entry.image : entry.osLabel)
        let osName = entry.osLabel.isEmpty ? inferred.name : entry.osLabel
        let osVersion = inferred.major > 0 ? "\(inferred.major)" : entry.osLabel

        return CompletionWebhookPayload(
            event: eventName,
            timestamp: entry.timestamp,
            appVersion: AppMetadata.version,
            hostMac: hostMac,
            operatorUsername: entry.parsedOperator ?? "",
            action: entry.mode,
            status: entry.status,
            modelID: entry.modelID,
            modelName: entry.modelName,
            serial: entry.serial,
            osName: osName,
            osVersion: osVersion,
            targetDisk: entry.ssd,
            imageFile: entry.image,
            durationSec: entry.durationSeconds,
            details: entry.notesWithoutOperator,
            hardwareQC: hardwareQC
        )
    }

    static func send(
        payload: CompletionWebhookPayload,
        config: CompletionWebhookConfig
    ) async -> DeliveryResult {
        guard config.hasValidHTTPSURL,
              let url = URL(string: config.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && (url.host == "localhost" || url.host == "127.0.0.1")) else {
            return DeliveryResult(
                success: false,
                statusCode: nil,
                message: "Invalid webhook URL — only https:// (or localhost for testing) is permitted."
            )
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let bodyData: Data
        do {
            bodyData = try encoder.encode(payload)
        } catch {
            return DeliveryResult(
                success: false,
                statusCode: nil,
                message: "Failed to encode webhook JSON: \(error.localizedDescription)"
            )
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Yes-Restore-and-Backup/\(AppMetadata.version)", forHTTPHeaderField: "User-Agent")

        let token = config.authBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 10
        sessionConfig.timeoutIntervalForResource = 10
        let session = URLSession(configuration: sessionConfig)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return DeliveryResult(success: false, statusCode: nil, message: "Webhook received non-HTTP response.")
            }
            if (200...299).contains(http.statusCode) {
                return DeliveryResult(
                    success: true,
                    statusCode: http.statusCode,
                    message: "Webhook delivered (HTTP \(http.statusCode))."
                )
            }
            return DeliveryResult(
                success: false,
                statusCode: http.statusCode,
                message: "Webhook endpoint returned HTTP \(http.statusCode)."
            )
        } catch {
            return DeliveryResult(
                success: false,
                statusCode: nil,
                message: "Webhook delivery failed: \(error.localizedDescription)"
            )
        }
    }

    static func send(
        entry: AuditLogEntry,
        config: CompletionWebhookConfig,
        hostMac: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
        hardwareQC: HardwareQCSnapshot? = nil
    ) async -> DeliveryResult {
        guard config.isEnabled && config.hasValidHTTPSURL else {
            return DeliveryResult(success: false, statusCode: nil, message: "Completion webhook is disabled or not configured.")
        }
        let effectiveQC = config.includeHardwareQC ? hardwareQC : nil
        let payload = buildPayload(from: entry, hostMac: hostMac, hardwareQC: effectiveQC)
        return await send(payload: payload, config: config)
    }
}
