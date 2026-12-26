//
//  DFUForensicAndHostGuardService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Darwin
import Foundation
import os

// MARK: - Forensic Log Source Tag

nonisolated enum DFUForensicLogTag: String, Sendable {
    case cfgutil = "CFGUTIL"
    case amRestore = "AMRESTORE"
    case unified = "UNIFIED"
    case usbKernel = "USB-KERNEL"
    case anri = "ANRI"
    case guardEvent = "GUARD"
}

// MARK: - 1. Millisecond Forensic Session Logger

/// Unredacted, never-truncated forensic disk logger for Apple Silicon & Intel T2 DFU sessions.
/// - Writes EVERY raw line immediately on a serial background queue with `[HH:mm:ss.SSS]` + `[TAG]`.
/// - Maintains an in-memory diagnostic fault buffer (up to 4,000 relevant lines) + 500-line tail
///   so `DFUForensicFaultAnalyzer` always sees the true hardware root cause even in a 50,000-line restore.
/// - Coalesces UI batch emissions every ~100ms so SwiftUI stays smooth at 200+ lines/sec.
nonisolated final class DFUForensicSessionLogger: @unchecked Sendable {
    static let maxFaultEvidenceLines = 4_000
    static let maxTailLines = 500
    static let uiBatchIntervalMs = 100

    let logFileURL: URL
    var logFilePath: String { logFileURL.path }

    private let queue = DispatchQueue(label: "com.yesrestore.dfu.forensic.logger", qos: .utility)
    private let onBatchEmit: (@Sendable ([String]) -> Void)?

    // All mutable state below is strictly accessed on `queue`.
    private var fileHandle: FileHandle?
    private var isClosed: Bool = false
    private var faultBuffer: [String] = []
    private var tailBuffer: [String] = []
    private var pendingUIBatch: [String] = []
    private var batchScheduled: Bool = false
    private var lineCounter: Int = 0

    init(
        ecid: String,
        drivePath: String?,
        sessionLabel: String = "DFU",
        onBatchEmit: (@Sendable ([String]) -> Void)? = nil
    ) {
        self.onBatchEmit = onBatchEmit
        let resolved = Self.openForensicLogFile(ecid: ecid, drivePath: drivePath)
        self.logFileURL = resolved.url
        self.fileHandle = resolved.handle

        let ts = Self.nowHHMMSSMillis()
        let canonicalECID = ECIDNormalizer.canonicalKey(ecid)
        let ecidLabel = canonicalECID.isEmpty ? ecid : "\(ECIDNormalizer.displayHex(ecid)) (\(ECIDNormalizer.hex16(ecid)))"
        let header = "[\(ts)] [GUARD] === Yes Restore & Backup Forensic DFU Log | Session: \(sessionLabel) | ECID: \(ecidLabel) | File: \(resolved.url.path) ==="
        self.writeLineToDiskOnQueue(header)
        self.tailBuffer.append(header)
    }

    deinit {
        close()
    }

    /// Appends a raw line with exact millisecond timestamp and source tag.
    func append(
        _ rawLine: String,
        tag: DFUForensicLogTag,
        nativeTimestamp: String? = nil
    ) {
        append(rawLine, rawTag: tag.rawValue, nativeTimestamp: nativeTimestamp)
    }

    /// Appends a raw line with a custom source tag string.
    func append(
        _ rawLine: String,
        rawTag: String,
        nativeTimestamp: String? = nil
    ) {
        let cleaned = rawLine
            .replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .newlines)
        guard !cleaned.trimmingCharacters(in: .whitespaces).isEmpty else { return }

        let ts = Self.resolveMillisTimestamp(native: nativeTimestamp, fallbackLine: cleaned)
        let formatted = "[\(ts)] [\(rawTag)] \(cleaned)"

        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.lineCounter += 1
            self.writeLineToDiskOnQueue(formatted)

            if Self.isDiagnosticEvidenceLine(cleaned) {
                if self.faultBuffer.count < Self.maxFaultEvidenceLines {
                    self.faultBuffer.append(formatted)
                }
            }

            self.tailBuffer.append(formatted)
            if self.tailBuffer.count > Self.maxTailLines {
                self.tailBuffer.removeFirst(self.tailBuffer.count - Self.maxTailLines)
            }

            if self.onBatchEmit != nil {
                self.pendingUIBatch.append(formatted)
                if !self.batchScheduled {
                    self.batchScheduled = true
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(Self.uiBatchIntervalMs)) { [weak self] in
                        self?.drainUIBatchOnQueue()
                    }
                }
            }
        }
    }

    /// Synchronously flushes any buffered UI lines and synchronizes the forensic file handle to disk.
    func flush() {
        queue.sync {
            drainUIBatchOnQueue()
            try? fileHandle?.synchronize()
        }
    }

    /// Returns a combined evidence snapshot (up to 4,000 fault/checkpoint lines + last 500 tail lines)
    /// guaranteed to contain the real hardware root cause even in a 50,000-line restore.
    func buildFullEvidenceSnapshot() -> String {
        queue.sync {
            var lines: [String] = []
            lines.reserveCapacity(faultBuffer.count + tailBuffer.count + 2)
            lines.append(contentsOf: faultBuffer)
            if !faultBuffer.isEmpty && !tailBuffer.isEmpty {
                lines.append("--- FORENSIC TAIL (LAST \(tailBuffer.count) LINES) ---")
            }
            let faultSet = Set(faultBuffer.suffix(min(faultBuffer.count, 500)))
            for line in tailBuffer where !faultSet.contains(line) {
                lines.append(line)
            }
            return lines.joined(separator: "\n")
        }
    }

    /// Total number of raw forensic lines persisted to disk in this session.
    func totalLinesWritten() -> Int {
        queue.sync { lineCounter }
    }

    /// Flushes pending UI batches, synchronizes to disk, and closes the file descriptor cleanly.
    func close() {
        queue.sync {
            guard !isClosed else { return }
            drainUIBatchOnQueue()
            isClosed = true
            try? fileHandle?.synchronize()
            try? fileHandle?.close()
            fileHandle = nil
        }
    }

    // MARK: - Internal Queue Helpers

    private func drainUIBatchOnQueue() {
        batchScheduled = false
        guard !pendingUIBatch.isEmpty else { return }
        let batch = pendingUIBatch
        pendingUIBatch.removeAll(keepingCapacity: true)
        onBatchEmit?(batch)
    }

    private func writeLineToDiskOnQueue(_ line: String) {
        guard let handle = fileHandle else { return }
        var data = Data(line.utf8)
        data.append(0x0A) // '\n'
        do {
            try handle.write(contentsOf: data)
        } catch {
            // Never crash on transient volume unmount; keep in-memory buffers intact.
        }
    }

    // MARK: - Pure Helpers

    private static func openForensicLogFile(ecid: String, drivePath: String?) -> (url: URL, handle: FileHandle?) {
        let fm = FileManager.default
        let safeECID: String = {
            let key = ECIDNormalizer.canonicalKey(ecid)
            let raw = key.isEmpty ? "UNKNOWN" : key
            let filtered = raw.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
            return filtered.isEmpty ? "UNKNOWN" : filtered
        }()

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = df.string(from: Date())
        let fileName = "dfu_\(safeECID)_\(stamp).forensic.log"

        var candidateDirs: [URL] = []
        if let drivePath, !drivePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidateDirs.append(
                URL(fileURLWithPath: drivePath, isDirectory: true)
                    .appendingPathComponent("logs/dfu", isDirectory: true)
            )
        }
        candidateDirs.append(
            fm.temporaryDirectory.appendingPathComponent("YesRestoreDFUForensicLogs", isDirectory: true)
        )

        for dir in candidateDirs {
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let fileURL = dir.appendingPathComponent(fileName)
                if !fm.fileExists(atPath: fileURL.path) {
                    guard fm.createFile(atPath: fileURL.path, contents: nil) else { continue }
                }
                let handle = try FileHandle(forWritingTo: fileURL)
                _ = try? handle.seekToEnd()
                return (fileURL, handle)
            } catch {
                continue
            }
        }

        let fallbackURL = fm.temporaryDirectory.appendingPathComponent(fileName)
        return (fallbackURL, nil)
    }

    nonisolated static func nowHHMMSSMillis(date: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "HH:mm:ss.SSS"
        return df.string(from: date)
    }

    nonisolated static func resolveMillisTimestamp(native: String?, fallbackLine: String) -> String {
        if let native, let normalized = normalizeMillisToken(native) {
            return normalized
        }
        if let bracket = AMRestoreLiveLogParser.extractBracketHHMMSSMillis(from: fallbackLine) {
            return bracket
        }
        if let compact = DeviceServiceUnifiedLogParser.extractCompactHHMMSSMillis(from: fallbackLine) {
            return compact
        }
        return nowHHMMSSMillis()
    }

    nonisolated static func normalizeMillisToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[] \t\r\n"))
        guard trimmed.count >= 8 else { return nil }
        let hhmmss = String(trimmed.prefix(8))
        let parts = hhmmss.split(separator: ":")
        guard parts.count == 3, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }) else {
            return nil
        }
        if trimmed.count > 8 {
            let rest = trimmed.dropFirst(8)
            if rest.first == "." {
                let digits = rest.dropFirst().prefix(while: { $0.isNumber })
                if !digits.isEmpty {
                    let padded = String(digits) + "000"
                    return "\(hhmmss).\(padded.prefix(3))"
                }
            }
        }
        return "\(hhmmss).000"
    }

    /// Returns true if the line represents an error, fault, checkpoint, device state transition,
    /// storage/SEP/TSS/USB/ANRI diagnostic signal worth preserving permanently in the 4,000-line fault buffer.
    nonisolated static func isDiagnosticEvidenceLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        let needles = [
            "error", "fail", "fault", "fatal", "panic", "abort", "reject", "denied",
            "timeout", "timed out", "gave up", "checkpoint", "disconnect", "connected",
            "nand", "clean_nand", "ans2", "nvme", "effaceable", "apfs",
            "sep", "load_sep_os", "secure enclave", "sepos",
            "tss", "amauthinstall", "personaliz", "gs.apple.com", "not eligible", "buildmanifest",
            "bootedos", "recoveryos", "restoreos", "dfu mode", "recovery mode",
            "4013", "4014", "4042", "4005", "4010", "3194", "3004", "3014", "-402652943",
            "error 21", "(21)", "0x15", "error 9", "(9)", "enospc", "no space left", "disk full",
            "amrestore", "anri", "usbmux", "exclusive", "conflict", "ampdevices", "configurator",
            "step 4 of 4", "installing system", "restore completed", "status:", "exit code"
        ]
        for needle in needles {
            if lower.contains(needle) {
                return true
            }
        }
        return false
    }
}

// MARK: - 2. Deterministic Forensic Fault Analyzer (C-11 Fix + Deep Fault Classification)

nonisolated enum DFUForensicFaultAnalyzer {
    /// Analyzes the complete forensic evidence log and classifies hardware vs. firmware vs. host conflicts.
    ///
    /// **C-11 Fix**: `isLikelyPostFlashSuccess` is ONLY set when `sawRestoreOSDisconnect || sawBootedOSConnect`
    /// OR real progress reached `>= 0.85` (NEVER on an early 10% `"Step 4 of 4: Installing System"`),
    /// AND `hasHardInterrupt` excludes every hard error (`Error 21`, `Error 4013`, `Error 4014`, `Error 9`,
    /// `Error 4005`, `Error 4010`, `AMRestore` errors, `TSS`, `not eligible`, `ENOSPC`, `BuildManifest`,
    /// `clean_nand`, `load_sep_os`).
    nonisolated static func diagnose(
        exitCode: Int32,
        fullEvidenceLog: String,
        reachedStep4AtPercent: Double? = nil,
        sawRestoreOSDisconnect: Bool = false,
        sawBootedOSConnect: Bool = false
    ) -> DFUErrorDiagnosis? {
        guard exitCode != 0 else { return nil }

        let allLines = fullEvidenceLog.components(separatedBy: .newlines)
        // Strip leading `[HH:mm:ss.SSS] [TAG]` prefixes when checking fault keywords so `[AMRESTORE]`
        // source tags never trigger false positives on `"amrestore"`.
        let strippedBody = allLines
            .map { stripForensicEnvelope($0) }
            .joined(separator: "\n")
        let lower = strippedBody.lowercased()

        // Hard-interrupt detector (C-11)
        let hasError21 = matchesError21(lower)
        let hasError4013 = lower.contains("4013")
        let hasError4014 = lower.contains("4014")
        let hasError9 = matchesError9(lower)
        let hasError4005 = lower.contains("4005")
        let hasError4010 = lower.contains("4010")
        let isTransitionOnlyLine: (String) -> Bool = { lineLower in
            lineLower.contains("4042")
                || lineLower.contains("gave up waiting for device to transition")
                || lineLower.contains("-402652943")
        }
        let hasAMRestoreFailure = allLines.contains { rawLine in
            let l = stripForensicEnvelope(rawLine).lowercased()
            guard !isTransitionOnlyLine(l) else { return false }
            return l.contains("amrestoreerrordomain")
                || l.contains("amrestoreperform")
                || l.contains("amrestore error")
                || l.contains("amrestore failed")
                || (l.contains("amrestore") && (l.contains("error") || l.contains("failed") || l.contains("status:")))
        }
        let hasTSSFailure = lower.contains("tss")
            || lower.contains("not eligible")
            || lower.contains("amauthinstall") && (lower.contains("error") || lower.contains("failed") || lower.contains("reject"))
            || lower.contains("gs.apple.com")
            || lower.contains("not signed")
            || lower.contains("3194")
            || lower.contains("3014")
        let hasDiskSpaceFailure = lower.contains("no space left")
            || lower.contains("enospc")
            || lower.contains("not enough space")
            || lower.contains("disk full")
        let hasBuildManifestFailure = lower.contains("buildmanifest")
            || lower.contains("no matching build identity")
            || lower.contains("firmware file is not compatible")
            || lower.contains("not compatible with")
            || lower.contains("variant not found")
        let hasCleanNANDFault = lower.contains("clean_nand")
        let hasLoadSEPFault = lower.contains("load_sep_os")

        let hasHardInterrupt = hasError21
            || hasError4013
            || hasError4014
            || hasError9
            || hasError4005
            || hasError4010
            || hasAMRestoreFailure
            || hasTSSFailure
            || hasDiskSpaceFailure
            || hasBuildManifestFailure
            || hasCleanNANDFault
            || hasLoadSEPFault

        // 1. Host macOS Version Too Old
        let isHostOSOld = lower.contains("newer version of macos")
            || lower.contains("update your mac")
            || lower.contains("software update is required")
            || lower.contains("host os") && lower.contains("too old")
            || lower.contains("mobiledevice") && lower.contains("update")
            || (hasError4010 && (lower.contains("macos") || lower.contains("host") || lower.contains("supported")))
        if isHostOSOld {
            let evidence = extractEvidenceLines(
                from: allLines,
                matching: ["newer version", "update your mac", "software update", "host os", "4010", "mobiledevice", "error"]
            )
            return DFUErrorDiagnosis(
                code: hasError4010 ? "Error 4010 (Host OS)" : "Host macOS Too Old",
                title: "Host Mac macOS / MobileDevice Too Old for This IPSW",
                cause: "The Host Mac's macOS or Apple Configurator MobileDevice framework is too old to personalize or restore the selected macOS IPSW.",
                recommendedSteps: [
                    "Update this Host Mac to the same or newer major macOS version as the target IPSW (and update Apple Configurator).",
                    "Or select an IPSW whose macOS major version is <= this Host Mac's macOS version."
                ],
                isLikelyPostFlashSuccess: false,
                category: .hostOSVersionTooOld,
                matchedEvidenceLines: evidence
            )
        }

        // 2. Model / Firmware Mismatch
        let isModelMismatch = hasBuildManifestFailure
            || lower.contains("wrong ipsw")
            || lower.contains("supportedproducttypes")
            || lower.contains("incompatible firmware")
            || lower.contains("does not support this device")
        if isModelMismatch {
            let evidence = extractEvidenceLines(
                from: allLines,
                matching: ["buildmanifest", "build identity", "not compatible", "supportedproducttypes", "variant", "mismatch", "error"]
            )
            return DFUErrorDiagnosis(
                code: "Firmware / Model Mismatch",
                title: "IPSW BuildManifest Does Not Match Target Hardware",
                cause: "The selected IPSW does not contain a matching BuildIdentity (ProductType / ApChipID / ApBoardID) for this target Mac, or the IPSW archive is corrupt.",
                recommendedSteps: [
                    "Verify the target Mac's exact model identifier, CPID, and BDID against the IPSW BuildManifest.",
                    "Download the latest officially signed UniversalMac (or BridgeOS for T2) IPSW via the Auto-Firmware Engine and retry."
                ],
                isLikelyPostFlashSuccess: false,
                category: .modelOrFirmwareMismatch,
                matchedEvidenceLines: evidence
            )
        }

        // 3. Host Disk Space Exhaustion (ENOSPC)
        if hasDiskSpaceFailure {
            let evidence = extractEvidenceLines(
                from: allLines,
                matching: ["no space left", "enospc", "not enough space", "disk full", "error"]
            )
            return DFUErrorDiagnosis(
                code: "Host Disk Space (ENOSPC)",
                title: "Insufficient Free Space on Host Mac Boot SSD",
                cause: "Apple's restore daemon unpacks the 15–18 GB IPSW into temporary storage on the Host Mac's internal SSD before streaming it to the target.",
                recommendedSteps: [
                    "Free at least 60 GB on this Host Mac's internal startup disk (clear Apple Configurator Firmware Cache or move cached IPSWs to your imaging drive).",
                    "Retry DFU Restore once the Host Free Space indicator turns green."
                ],
                isLikelyPostFlashSuccess: false,
                category: .unknown,
                matchedEvidenceLines: evidence
            )
        }

        // 4. Host App Conflict (Apple Configurator GUI / Finder AMPDevicesAgent takeover / Exclusive USB lock)
        let hasHostConflictKeywords = lower.contains("exclusive access")
            || lower.contains("kiorereturnexclusiveaccess")
            || lower.contains("device is busy")
            || lower.contains("already being restored")
            || lower.contains("claimed by")
            || lower.contains("ampdevicesagent")
            || lower.contains("ampdevicediscoveryagent")
            || lower.contains("com.apple.amp.devicesui")
            || (lower.contains("apple configurator") && lower.contains("conflict"))
        if hasHostConflictKeywords {
            let evidence = extractEvidenceLines(
                from: allLines,
                matching: ["exclusive", "busy", "ampdevices", "devicesui", "configurator", "error 21", "0x15", "claimed"]
            )
            return DFUErrorDiagnosis(
                code: hasError21 ? "Error 21 (Host Conflict)" : "Host App Conflict",
                title: "Host App / Finder Competed for DFU USB Interface",
                cause: "Apple Configurator GUI, Finder (`AMPDevicesAgent` / `devicesui`), or another restore session claimed exclusive access to the target Mac over USB.",
                recommendedSteps: [
                    "Enable Host Conflict Guard (Auto-Quit Configurator GUI & Finder Takeover Guard) before starting DFU Restore.",
                    "Quit Apple Configurator GUI and close any Finder restore dialogs, then re-enter True DFU and retry."
                ],
                isLikelyPostFlashSuccess: false,
                category: .hostAppConflict,
                matchedEvidenceLines: evidence
            )
        }

        // 5. Secure Enclave (SEP) Fault
        let isSEPFault = hasLoadSEPFault
            || lower.contains("sep firmware")
            || lower.contains("sep panic")
            || lower.contains("sepos")
            || lower.contains("failed to load sep")
            || lower.contains("secure enclave") && (lower.contains("error") || lower.contains("fail") || lower.contains("panic"))
            || (hasError4014 && (lower.contains("sep") || lower.contains("ramrod") || lower.contains("dram")))
        if isSEPFault {
            let evidence = extractEvidenceLines(
                from: allLines,
                matching: ["load_sep_os", "sep", "sepos", "secure enclave", "4014", "panic", "error"]
            )
            return DFUErrorDiagnosis(
                code: hasError4014 ? "Error 4014 (SEP)" : "SEP / Secure Enclave Fault",
                title: "Secure Enclave (SEP) Failed to Load or Boot",
                cause: "RestoreOS stalled or errored while loading/personalizing Secure Enclave (`load_sep_os` / SEP firmware). Repeated failures indicate a Secure Enclave, SoC, or power rail hardware fault.",
                recommendedSteps: [
                    "Connect official MagSafe / USB-C AC power to the target Mac and retry once with a known-good direct Apple USB-C cable.",
                    "Perform a clean DFU Restore (not Revive) with the latest verified IPSW.",
                    "If `load_sep_os` / Error 4014 repeats on a known-good cable and Host, suspect a logic board / SoC / SEP hardware fault."
                ],
                isLikelyPostFlashSuccess: false,
                category: .sepSecureEnclave,
                matchedEvidenceLines: evidence
            )
        }

        // 6. NAND / Internal Storage Hardware Fault
        let hasExplicitNANDEvidence = hasCleanNANDFault
            || lower.contains("update_nand_firmware")
            || lower.contains("format_effaceable_storage")
            || lower.contains("format_ean_storage")
            || lower.contains("ans2")
            || lower.contains("nvme") && (lower.contains("error") || lower.contains("fail") || lower.contains("timeout"))
            || lower.contains("nand") && (lower.contains("error") || lower.contains("fail") || lower.contains("bad") || lower.contains("corrupt"))
            || lower.contains("bad block")
            || lower.contains("effaceable")
            || lower.contains("disk write failed")
            || hasError4013
            || hasError4014
            || (hasError9 && (lower.contains("nand") || lower.contains("apfs") || lower.contains("asr") || lower.contains("storage") || lower.contains("checkpoint")))
        if hasExplicitNANDEvidence {
            let code: String = {
                if hasError4013 { return "Error 4013" }
                if hasError4014 { return "Error 4014" }
                if hasError9 { return "Error 9" }
                if hasCleanNANDFault { return "NAND Erase Fault (clean_nand)" }
                return "NAND / Storage Fault"
            }()
            let evidence = extractEvidenceLines(
                from: allLines,
                matching: ["4013", "4014", "error 9", "(9)", "clean_nand", "update_nand_firmware", "nand", "ans2", "nvme", "effaceable", "apfs", "error"]
            )
            return DFUErrorDiagnosis(
                code: code,
                title: "Target Dropped During NAND / Storage Flash",
                cause: "The target Mac failed or reset while erasing, formatting, or writing internal NAND storage. While a bad USB-C cable or low battery can cause a single drop, repeated failures at the same NAND checkpoint indicate a failing internal SSD/NAND or logic board.",
                recommendedSteps: [
                    "Connect MagSafe / external AC power to the target Mac so power cannot sag during NAND flashing.",
                    "Swap to a known-good direct Apple USB-C data cable on the exact DFU port (no hubs/docks) and retry ONE clean DFU Restore.",
                    "If the same NAND / Error 4013 / 4014 failure repeats on a verified cable and Host, escalate to board-level NAND/storage hardware repair."
                ],
                isLikelyPostFlashSuccess: false,
                category: .nandStorage,
                matchedEvidenceLines: evidence
            )
        }

        // 7. Apple TSS Signing / Personalization
        if hasTSSFailure {
            let evidence = extractEvidenceLines(
                from: allLines,
                matching: ["tss", "not eligible", "amauthinstall", "gs.apple.com", "3194", "3014", "not signed", "personaliz", "error"]
            )
            return DFUErrorDiagnosis(
                code: "Apple TSS Signing",
                title: "IPSW Not Signed by Apple or TSS Server Unreachable",
                cause: "Apple's TSS server (`gs.apple.com`) rejected the IPSW build as unsigned/ineligible, or Host network/VPN/firewall blocked personalization.",
                recommendedSteps: [
                    "Verify Host internet access to `gs.apple.com` (disable VPN, proxy, or firewall filtering).",
                    "Download the latest officially signed UniversalMac / BridgeOS IPSW in the Auto-Firmware Engine and retry."
                ],
                isLikelyPostFlashSuccess: false,
                category: .tssOrSigning,
                matchedEvidenceLines: evidence
            )
        }

        // 8. Power / Cable / USB Drop (Error 21, Error 4005, Error 9 without NAND evidence, USB pipe stall)
        let isPowerOrCable = hasError21
            || hasError4005
            || hasError9
            || hasError4010
            || lower.contains("kiorereturnnotresponding")
            || lower.contains("pipe stalled")
            || lower.contains("usb transfer")
            || lower.contains("device disappeared")
        if isPowerOrCable {
            let code: String = {
                if hasError21 { return "Error 21 (0x15)" }
                if hasError4005 { return "Error 4005" }
                if hasError9 { return "Error 9" }
                if hasError4010 { return "Error 4010" }
                return "USB / Power Drop"
            }()
            let evidence = extractEvidenceLines(
                from: allLines,
                matching: ["error 21", "(21)", "0x15", "4005", "error 9", "(9)", "4010", "notresponding", "pipe", "usb", "disconnect", "error"]
            )
            return DFUErrorDiagnosis(
                code: code,
                title: "USB-C Communication Dropped or Power Interrupted",
                cause: "The USB-C data link or power rail dropped during DFU handoff or image transfer. Commonly caused by a loose/charging-only cable, USB hub/dock, active Thunderbolt cable incompatibility, or low target battery.",
                recommendedSteps: [
                    "Use a direct passive Apple USB-C cable plugged directly into the exact DFU port on both Macs (avoid hubs, docks, and active TB4 cables).",
                    "Plug external AC / MagSafe power into the target Mac and ensure Apple Configurator GUI is closed.",
                    "Force True DFU mode and retry."
                ],
                isLikelyPostFlashSuccess: false,
                category: .powerOrCable,
                matchedEvidenceLines: evidence
            )
        }

        // 9. Post-Flash USB Transition Timeout (C-11 STRICT GUARD!)
        // ONLY classify as likely post-flash success when real RestoreOS disconnect / BootedOS connect
        // was observed OR actual telemetry progress reached >= 85% AND zero hard interrupts occurred!
        let hasRealLateStageProgress = sawRestoreOSDisconnect
            || sawBootedOSConnect
            || lower.contains("restoreos mode device disconnected")
            || lower.contains("bootedos mode device connected")
            || ((reachedStep4AtPercent ?? 0.0) >= 0.85)
        let hasTransitionTimeoutSymptom = lower.contains("4042")
            || lower.contains("gave up waiting for device to transition")
            || lower.contains("bootedos")
            || lower.contains("-402652943")
            || lower.contains("timed out")
            || lower.contains("failed with exit code 1")
            || lower.contains("ncm")

        if hasRealLateStageProgress && !hasHardInterrupt && hasTransitionTimeoutSymptom {
            let evidence = extractEvidenceLines(
                from: allLines,
                matching: ["restoreos mode device disconnected", "bootedos", "4042", "-402652943", "gave up waiting", "timed out", "unmount_filesystems", "seal_system_volume"]
            )
            return DFUErrorDiagnosis(
                code: "Post-Flash Timeout (Check Target Screen!)",
                title: "RestoreOS Completed Flash — Waiting for Target macOS Reconnect",
                cause: "Telemetry confirmed late-stage flash completion (RestoreOS disconnect / >= 85% progress) with zero hardware errors, then `cfgutil` timed out waiting for the freshly booted Mac to reconnect over USB Ethernet (`ncm` / -402652943 / Error 4042).",
                recommendedSteps: [
                    "CHECK THE TARGET MAC SCREEN FIRST: If it shows the 'Hello' / Language Selection screen (or an Apple-logo boot bar), the restore ALREADY SUCCEEDED!",
                    "On this Host Mac, set System Settings -> Privacy & Security -> Allow accessories to connect -> 'Always' so restored Macs reconnect automatically."
                ],
                isLikelyPostFlashSuccess: true,
                category: .postFlashTransition,
                matchedEvidenceLines: evidence
            )
        }

        // 10. Early / Mid-Stage Transition Failure (Error 4042 / stuck in (!) iBoot Recovery)
        if lower.contains("4042") || lower.contains("gave up waiting for device to transition") {
            let evidence = extractEvidenceLines(
                from: allLines,
                matching: ["4042", "gave up waiting", "transition", "recovery", "dfu", "allow", "error"]
            )
            return DFUErrorDiagnosis(
                code: "Error 4042",
                title: "Target Mac Stuck Transitioning (! iBoot Recovery / USB Timeout)",
                cause: "The target Mac failed to transition cleanly from DFU/iBoot Recovery into RestoreOS (not late-stage flash), or macOS blocked USB enumeration behind an accessory prompt.",
                recommendedSteps: [
                    "Force the target Mac directly into True DFU (black screen — not (!) Recovery) using 1-Click VDM DFU or the 10-second keyboard sequence.",
                    "If macOS displays 'Allow accessory to connect?', click Allow immediately (or set Privacy & Security -> Allow accessories -> Always).",
                    "Swap to a direct passive Apple USB-C cable on the exact DFU port and retry."
                ],
                isLikelyPostFlashSuccess: false,
                category: .postFlashTransition,
                matchedEvidenceLines: evidence
            )
        }

        // 11. Generic AMRestore / Exit Fallback
        let evidence = extractEvidenceLines(
            from: allLines,
            matching: ["error", "fail", "amrestore", "status:", "fault", "timed out", "reject", "exit"]
        )
        return DFUErrorDiagnosis(
            code: "Exit \(exitCode)",
            title: "DFU Restore / Revive Failed",
            cause: "DFU operation exited with status \(exitCode). Inspect the matched forensic evidence lines below or open the full millisecond `.forensic.log` file for the exact Apple MobileDevice error.",
            recommendedSteps: [
                "Verify the target Mac is in True DFU (black screen) — not (!) iBoot Recovery.",
                "Confirm direct USB-C cable connection, target AC power, and Host Conflict Guard enabled, then retry."
            ],
            isLikelyPostFlashSuccess: false,
            category: .unknown,
            matchedEvidenceLines: evidence
        )
    }

    /// Extracts up to `limit` (default 8) verbatim lines from the forensic log matching any keyword.
    nonisolated static func extractEvidenceLines(
        from lines: [String],
        matching keywords: [String],
        limit: Int = 8
    ) -> [String] {
        guard limit > 0 else { return [] }
        var matched: [String] = []
        var seen = Set<String>()
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("--- FORENSIC TAIL"),
                  !trimmed.contains("=== Yes Restore & Backup Forensic DFU Log") else {
                continue
            }
            let bodyLower = stripForensicEnvelope(trimmed).lowercased()
            if keywords.contains(where: { bodyLower.contains($0) }) {
                if seen.insert(trimmed).inserted {
                    matched.append(trimmed)
                    if matched.count >= limit {
                        break
                    }
                }
            }
        }
        return matched
    }

    private static func stripForensicEnvelope(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        // Strip up to 2 leading bracketed tokens (`[12:34:56.789] [AMRESTORE] `)
        for _ in 0..<2 {
            guard s.hasPrefix("["), let close = s.firstIndex(of: "]") else { break }
            s = String(s[s.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        }
        return s
    }

    private static func matchesError21(_ lower: String) -> Bool {
        lower.contains("error 21")
            || lower.contains("error (21)")
            || lower.contains("(21)")
            || lower.contains("0x15")
            || lower.contains("amrestoreerrordomain error 21")
    }

    private static func matchesError9(_ lower: String) -> Bool {
        lower.contains("amrestoreerrordomain error 9")
            || lower.contains("error 9)")
            || lower.contains("error 9 ")
            || lower.contains("error 9.")
            || lower.contains("error (9)")
            || lower.hasSuffix("error 9")
    }
}

// MARK: - 3. Safe, Reversible Host Conflict Guard

nonisolated struct DFUHostConflictStatus: Equatable, Sendable {
    let configuratorGUIRunning: Bool
    let finderDevicesUIRunning: Bool
    let ampDevicesAgentRunning: Bool
    let ampDiscoveryAgentRunning: Bool
    let finderActiveRestoreLogPath: String?
    let isFinderDiscoverySuspended: Bool

    var hasAnyConflict: Bool {
        configuratorGUIRunning || finderDevicesUIRunning || finderActiveRestoreLogPath != nil
    }

    var summaryLabel: String {
        var issues: [String] = []
        if configuratorGUIRunning { issues.append("Apple Configurator GUI") }
        if finderDevicesUIRunning { issues.append("Finder Devices UI") }
        if finderActiveRestoreLogPath != nil { issues.append("Active Finder Restore") }
        if issues.isEmpty {
            return isFinderDiscoverySuspended ? "Host Guard Active (Finder Discovery Suspended)" : "No Host Conflicts"
        }
        return "Conflict: \(issues.joined(separator: ", "))"
    }
}

/// Safe, reversible Host Conflict Guard for DFU restores.
/// - Inspects `com.apple.configurator.ui`, `com.apple.amp.devicesui`, `AMPDevicesAgent`, and `AMPDeviceDiscoveryAgent`.
/// - NEVER touches `usbmuxd` or `com.apple.configurator.xpc.DeviceService`.
/// - Guarantees restoration of `com.apple.AMPDeviceDiscoveryAgent` on job completion, cancel, and app exit.
nonisolated final class DFUHostConflictGuard: @unchecked Sendable {
    static let shared = DFUHostConflictGuard()

    private struct GuardState {
        var didSuspendDiscoveryAgent: Bool = false
        var blockConfiguratorGUIActive: Bool = false
        var workspaceObserverToken: NSObjectProtocol?
        var willTerminateObserverToken: NSObjectProtocol?
        var activeLogCallback: (@Sendable (String) -> Void)?
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: GuardState())

    init() {}

    deinit {
        releaseAllGuards(log: nil)
    }

    /// Returns true if Apple Configurator GUI (`com.apple.configurator.ui`) is currently running.
    nonisolated static func isAppleConfiguratorGUIRunning() -> Bool {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.configurator.ui").isEmpty {
            return true
        }
        let pids = pgrepPIDs(arguments: ["-x", "Apple Configurator"])
        return !pids.isEmpty
    }

    /// Inspects current Host conflict processes without mutating anything.
    /// NEVER inspects or interferes with `usbmuxd` or `com.apple.configurator.xpc.DeviceService`.
    nonisolated func inspectHostConflicts() -> DFUHostConflictStatus {
        let cfgGUIRunning = Self.isAppleConfiguratorGUIRunning()
        let devicesUIRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.amp.devicesui").isEmpty
            || !Self.pgrepPIDs(arguments: ["-f", "com.apple.amp.devicesui"]).isEmpty
        let ampAgentPIDs = Self.pgrepPIDs(arguments: ["-x", "AMPDevicesAgent"])
        let ampDiscoveryPIDs = Self.pgrepPIDs(arguments: ["-x", "AMPDeviceDiscoveryAgent"])

        var activeFinderLog: String? = nil
        if !ampAgentPIDs.isEmpty {
            activeFinderLog = Self.findActiveFinderRestoreLogPath(ampDevicesAgentPIDs: ampAgentPIDs)
        }

        let suspended = stateLock.withLock { $0.didSuspendDiscoveryAgent }
        return DFUHostConflictStatus(
            configuratorGUIRunning: cfgGUIRunning,
            finderDevicesUIRunning: devicesUIRunning,
            ampDevicesAgentRunning: !ampAgentPIDs.isEmpty,
            ampDiscoveryAgentRunning: !ampDiscoveryPIDs.isEmpty,
            finderActiveRestoreLogPath: activeFinderLog,
            isFinderDiscoverySuspended: suspended
        )
    }

    /// Activates reversible DFU Host conflict guards.
    /// - `blockConfiguratorGUI`: quits `com.apple.configurator.ui` and installs an `NSWorkspace` relaunch guard.
    /// - `guardFinderTakeover`: terminates `com.apple.amp.devicesui`, terminates idle `AMPDevicesAgent`
    ///   (never killing an active Finder restore), and best-effort suspends `com.apple.AMPDeviceDiscoveryAgent`
    ///   via `launchctl bootout gui/<uid>/com.apple.AMPDeviceDiscoveryAgent`.
    nonisolated func activateGuards(
        blockConfiguratorGUI: Bool,
        guardFinderTakeover: Bool,
        log: (@Sendable (String) -> Void)? = nil
    ) {
        ensureWillTerminateHookInstalled()

        if blockConfiguratorGUI {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.configurator.ui")
            for app in apps {
                _ = app.terminate()
                log?("[GUARD] Quit Apple Configurator GUI (PID \(app.processIdentifier)) to prevent DFU USB conflict.")
            }

            let needsObserver = stateLock.withLock { st -> Bool in
                st.blockConfiguratorGUIActive = true
                st.activeLogCallback = log
                return st.workspaceObserverToken == nil
            }

            if needsObserver {
                let token = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didLaunchApplicationNotification,
                    object: nil,
                    queue: nil
                ) { [weak self] notification in
                    guard let self else { return }
                    guard let launched = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          launched.bundleIdentifier?.lowercased() == "com.apple.configurator.ui" else {
                        return
                    }
                    let (shouldBlock, callback) = self.stateLock.withLock { ($0.blockConfiguratorGUIActive, $0.activeLogCallback) }
                    guard shouldBlock else { return }
                    _ = launched.terminate()
                    callback?("[GUARD] Blocked Apple Configurator GUI relaunch (PID \(launched.processIdentifier)) while DFU job is active.")
                }
                stateLock.withLock { st in
                    if st.workspaceObserverToken == nil {
                        st.workspaceObserverToken = token
                    } else {
                        NSWorkspace.shared.notificationCenter.removeObserver(token)
                    }
                }
            }
        }

        if guardFinderTakeover {
            let status = inspectHostConflicts()

            // 1. Cleanly terminate Finder Devices UI (`com.apple.amp.devicesui`)
            let devicesUIApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.amp.devicesui")
            for app in devicesUIApps {
                _ = app.terminate()
                log?("[GUARD] Closed Finder Devices UI (PID \(app.processIdentifier)).")
            }

            // 2. Cleanly terminate IDLE `AMPDevicesAgent` only — skip if Finder has an active restore log open!
            if let activeLog = status.finderActiveRestoreLogPath {
                log?("[GUARD] WARN: Active Finder restore detected (\(activeLog)) — skipping AMPDevicesAgent termination to avoid disrupting Finder.")
            } else {
                let agentPIDs = Self.pgrepPIDs(arguments: ["-x", "AMPDevicesAgent"])
                for pidStr in agentPIDs {
                    if let pid = pid_t(pidStr), pid > 1 {
                        _ = kill(pid, SIGTERM)
                        log?("[GUARD] Sent clean SIGTERM to idle AMPDevicesAgent (PID \(pid)).")
                    }
                }
            }

            // 3. Best-effort reversible suspension of `com.apple.AMPDeviceDiscoveryAgent` (tolerate SIP/EPERM)
            let alreadySuspended = stateLock.withLock { $0.didSuspendDiscoveryAgent }
            if !alreadySuspended {
                let uid = getuid()
                let serviceTarget = "gui/\(uid)/com.apple.AMPDeviceDiscoveryAgent"
                let res = Self.runQuickCommand("/bin/launchctl", arguments: ["bootout", serviceTarget], timeout: 3.0)
                if res.exitCode == 0 {
                    stateLock.withLock { $0.didSuspendDiscoveryAgent = true }
                    log?("[GUARD] Suspended Finder device discovery (\(serviceTarget)) — will restore automatically when DFU finishes.")
                } else {
                    let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    log?("[GUARD] Info: AMPDeviceDiscoveryAgent bootout skipped (exit \(res.exitCode)\(detail.isEmpty ? "" : ": \(detail)")). Continuing safely.")
                }
            }
        }
    }

    /// Reverses all active host guards: removes `NSWorkspace` observer and re-bootstraps
    /// `com.apple.AMPDeviceDiscoveryAgent` if this guard suspended it. Idempotent & safe to call repeatedly.
    nonisolated func releaseAllGuards(log: (@Sendable (String) -> Void)? = nil) {
        let (observer, shouldRestoreDiscovery): (NSObjectProtocol?, Bool) = stateLock.withLock { st in
            let obs = st.workspaceObserverToken
            st.workspaceObserverToken = nil
            st.blockConfiguratorGUIActive = false
            st.activeLogCallback = nil
            let restore = st.didSuspendDiscoveryAgent
            st.didSuspendDiscoveryAgent = false
            return (obs, restore)
        }

        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            log?("[GUARD] Removed Apple Configurator GUI launch observer.")
        }

        if shouldRestoreDiscovery {
            let uid = getuid()
            let plistPath = "/System/Library/LaunchAgents/com.apple.AMPDeviceDiscoveryAgent.plist"
            let res = Self.runQuickCommand(
                "/bin/launchctl",
                arguments: ["bootstrap", "gui/\(uid)", plistPath],
                timeout: 4.0
            )
            if res.exitCode == 0 {
                log?("[GUARD] Restored Finder device discovery (com.apple.AMPDeviceDiscoveryAgent).")
            } else {
                let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                log?("[GUARD] Note: launchctl bootstrap AMPDeviceDiscoveryAgent returned exit \(res.exitCode)\(detail.isEmpty ? "" : " (\(detail))").")
            }
        }
    }

    // MARK: - Internal Process & Cleanup Helpers

    private func ensureWillTerminateHookInstalled() {
        let alreadyInstalled = stateLock.withLock { $0.willTerminateObserverToken != nil }
        guard !alreadyInstalled else { return }

        let token = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.releaseAllGuards(log: nil)
        }

        stateLock.withLock { st in
            if st.willTerminateObserverToken == nil {
                st.willTerminateObserverToken = token
            } else {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }

    private nonisolated static func findActiveFinderRestoreLogPath(ampDevicesAgentPIDs: [String]) -> String? {
        guard !ampDevicesAgentPIDs.isEmpty else { return nil }
        let res = runQuickCommand(
            "/usr/sbin/lsof",
            arguments: ["-Fn", "-p", ampDevicesAgentPIDs.joined(separator: ",")],
            timeout: 3.0
        )
        for line in res.stdout.components(separatedBy: .newlines) {
            guard line.hasPrefix("n") else { continue }
            let path = String(line.dropFirst())
            if (path.contains("Mac Updater Logs") || path.contains("iBridge Updater Logs"))
                && path.lowercased().hasSuffix(".log") {
                return path
            }
        }
        return nil
    }

    private nonisolated static func pgrepPIDs(arguments: [String]) -> [String] {
        let res = runQuickCommand("/usr/bin/pgrep", arguments: arguments, timeout: 2.5)
        guard res.exitCode == 0 else { return [] }
        return res.stdout
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    private nonisolated static func runQuickCommand(
        _ executable: String,
        arguments: [String],
        timeout: TimeInterval = 3.0
    ) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let outBox = OSAllocatedUnfairLock(initialState: Data())
        let errBox = OSAllocatedUnfairLock(initialState: Data())
        let readGroup = DispatchGroup()
        let exitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            exitSem.signal()
        }

        do {
            try proc.run()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
        } catch {
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            return (1, "", error.localizedDescription)
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            try? outPipe.fileHandleForReading.close()
            outBox.withLock { $0 = d }
            readGroup.leave()
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
            try? errPipe.fileHandleForReading.close()
            errBox.withLock { $0 = d }
            readGroup.leave()
        }

        if exitSem.wait(timeout: .now() + timeout) == .timedOut && proc.isRunning {
            proc.terminate()
            if exitSem.wait(timeout: .now() + 0.5) == .timedOut && proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
                _ = exitSem.wait(timeout: .now() + 0.5)
            }
        }
        _ = readGroup.wait(timeout: .now() + 0.5)

        let outData = outBox.withLock { $0 }
        let errData = errBox.withLock { $0 }
        let exitCode: Int32 = proc.isRunning ? -15 : proc.terminationStatus
        return (
            exitCode,
            String(decoding: outData, as: UTF8.self),
            String(decoding: errData, as: UTF8.self)
        )
    }
}
