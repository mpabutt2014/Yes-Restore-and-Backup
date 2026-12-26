//
//  AMRestoreLiveTelemetry.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation
import os

nonisolated enum AMRestoreTargetKind: String, Sendable {
    case appleSiliconMac
    case intelT2BridgeOS
}

nonisolated struct AMRestoreProgressUpdate: Equatable, Sendable {
    let progress: Double
    let stepLabel: String
    let stageIndex: Int
    let consoleLine: String?
}

/// Pure, deterministic parser for Apple's live `AMRestore` log stream
/// (`ACURestoreLogs/Restore/<ECID_HEX>/host.log`, `MacUpdater-*.log`, `iBridgeUpdater-*.log`).
/// Converts raw Apple operations (`operation 2/13/14/78/81`) and checkpoints
/// (`Started checkpoint id: 0x...`) into smooth monotonic 0% → 100% progress and crisp console lines.
nonisolated struct AMRestoreLiveLogParser: Sendable {
    private enum Op78Context: Sendable {
        case cryptex1
        case prebootAndPairedRecovery
        case systemRecoveryOS
        case sealSystemVolume
        case bridgeOSFinalize

        var title: String {
            switch self {
            case .cryptex1: return "Installing & Personalizing Cryptex1"
            case .prebootAndPairedRecovery: return "Populating Preboot & Paired Recovery"
            case .systemRecoveryOS: return "Installing System RecoveryOS"
            case .sealSystemVolume: return "Sealing System Volume (SSV)"
            case .bridgeOSFinalize: return "Finalizing BridgeOS Volume"
            }
        }

        var progressRange: ClosedRange<Double> {
            switch self {
            case .cryptex1: return 0.65...0.82
            case .prebootAndPairedRecovery: return 0.84...0.88
            case .systemRecoveryOS: return 0.92...0.96
            case .sealSystemVolume: return 0.96...0.99
            case .bridgeOSFinalize: return 0.84...0.95
            }
        }

        var stageIndex: Int {
            switch self {
            case .cryptex1, .prebootAndPairedRecovery: return 2
            case .systemRecoveryOS, .sealSystemVolume: return 3
            case .bridgeOSFinalize: return 3
            }
        }

        var consoleStepPercent: Int {
            switch self {
            case .cryptex1: return 10
            case .prebootAndPairedRecovery, .systemRecoveryOS, .sealSystemVolume, .bridgeOSFinalize: return 25
            }
        }
    }

    let targetKind: AMRestoreTargetKind
    let isRevive: Bool

    private(set) var progress: Double = 0.05
    private(set) var stageIndex: Int = 0
    private(set) var currentStepLabel: String = "Preparing restore..."

    private var activeOp78Context: Op78Context
    private var lastEmittedOpKey: String = ""
    private var lastEmittedOpPercent: Int = -1
    private var lastMilestoneCheckpoint: String = ""
    private var sawASRTransferStart: Bool = false
    private var sawASRFinished: Bool = false

    init(targetKind: AMRestoreTargetKind, isRevive: Bool = false) {
        self.targetKind = targetKind
        self.isRevive = isRevive
        self.activeOp78Context = (targetKind == .intelT2BridgeOS) ? .bridgeOSFinalize : .cryptex1
    }

    /// Consumes a single raw line from Apple's live `AMRestore` log.
    /// Returns a progress update whenever meaningful progress or a named checkpoint occurs.
    mutating func consume(_ rawLine: String, timestamp: String? = nil) -> AMRestoreProgressUpdate? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Strip leading `[HH:MM:SS.xxxx] ` timestamp if present
        let body = Self.stripLeadingBracketTimestamp(trimmed)
        let lower = body.lowercased()

        // Filter known high-frequency Apple noise lines
        if lower.hasPrefix("amai:")
            || lower.contains("failed to find property tag")
            || lower.contains("_cfdictionarygetboolean: dict is null")
            || lower.contains("inserting ") && lower.contains(" to manifest")
            || lower.contains("no entry in manifest found for")
            || lower.hasPrefix("sock ")
            || lower == "asr progress: sending payload"
        {
            return nil
        }

        let ts = timestamp ?? Self.extractBracketHHMMSSMillis(from: trimmed) ?? Self.nowHHMMSSMillis()

        // 1. Live numeric operation progress (`<DFU Device ...>: operation 2 progress 45`)
        if let op = Self.parseOperationProgress(from: body) {
            return handleOperation(op.number, percent: op.percent, timestamp: ts)
        }

        // 2. Named RestoreOS checkpoints (`Started checkpoint id: 0x68B (seal_system_volume)`)
        if let cp = Self.parseStartedCheckpoint(from: body) {
            return handleCheckpoint(cp, timestamp: ts)
        }

        // 3. Major phase transitions & ASR events
        if lower.contains("finished dfu restore phase: successful") {
            let targetPct = (targetKind == .intelT2BridgeOS) ? 0.20 : 0.18
            let nextStage = (targetKind == .intelT2BridgeOS) ? 1 : 0
            return emitMilestone(
                progress: targetPct,
                stageIndex: nextStage,
                step: "DFU bootloader uploaded — rebooting into RecoveryOS...",
                consoleTag: "DFU",
                timestamp: ts
            )
        }

        if lower.contains("finished recovery restore phase: successful") {
            let targetPct = (targetKind == .intelT2BridgeOS) ? 0.30 : 0.23
            return emitMilestone(
                progress: targetPct,
                stageIndex: 1,
                step: "Recovery stage complete — booting RestoreOS...",
                consoleTag: "RECOVERY",
                timestamp: ts
            )
        }

        if lower.contains("changing state from 'debounce' to 'restoring'")
            || lower.contains("asr progress: initialized communication")
            || lower.contains("asr progress: starting to send payload")
        {
            if !sawASRTransferStart {
                sawASRTransferStart = true
                let targetPct = (targetKind == .intelT2BridgeOS) ? 0.35 : 0.25
                let nextStage = (targetKind == .intelT2BridgeOS) ? 2 : 1
                let label = (targetKind == .intelT2BridgeOS)
                    ? "RestoreOS connected — flashing BridgeOS payload..."
                    : "RestoreOS connected — starting macOS System Image (ASR) stream..."
                return emitMilestone(
                    progress: targetPct,
                    stageIndex: nextStage,
                    step: label,
                    consoleTag: "RESTOREOS",
                    timestamp: ts
                )
            }
            return nil
        }

        if lower.contains("asr progress: finished") {
            if !sawASRFinished {
                sawASRFinished = true
                let targetPct = (targetKind == .intelT2BridgeOS) ? 0.84 : 0.65
                let nextStage = (targetKind == .intelT2BridgeOS) ? 3 : 2
                let label = (targetKind == .intelT2BridgeOS)
                    ? "BridgeOS payload written — verifying firmware..."
                    : "macOS System Image stream finished — preparing Cryptex1..."
                return emitMilestone(
                    progress: targetPct,
                    stageIndex: nextStage,
                    step: label,
                    consoleTag: "ASR",
                    timestamp: ts
                )
            }
            return nil
        }

        if lower.contains("repersonalization is on for cryptex1") {
            activeOp78Context = .cryptex1
            return emitMilestone(
                progress: 0.65,
                stageIndex: 2,
                step: "Installing & personalizing Cryptex1...",
                consoleTag: "CRYPTEX",
                timestamp: ts
            )
        }

        if lower.contains("device returned success")
            || lower.contains("finished restoreos restore phase: successful")
            || lower.contains("restore completed, status: 0")
        {
            let finalStage: Int = {
                if targetKind == .intelT2BridgeOS { return 3 }
                return isRevive ? 3 : 4
            }()
            let label: String = {
                if targetKind == .intelT2BridgeOS {
                    return isRevive
                        ? "BridgeOS revive succeeded — T2 firmware repaired"
                        : "BridgeOS restore succeeded — T2 firmware & SSD wiped cleanly"
                }
                return isRevive
                    ? "DFU Revive succeeded — firmware & RecoveryOS repaired"
                    : "RestoreOS completed — Mac is booting to clean 'Hello' screen"
            }()
            return emitMilestone(
                progress: 0.99,
                stageIndex: finalStage,
                step: label,
                consoleTag: "COMPLETE",
                timestamp: ts
            )
        }

        return nil
    }

    // MARK: - Operation & Checkpoint Mapping

    private mutating func handleOperation(_ opNumber: Int, percent: Int, timestamp: String) -> AMRestoreProgressUpdate? {
        guard percent >= 0, percent <= 100 else { return nil }
        let frac = Double(percent) / 100.0

        switch opNumber {
        case 2:
            // DFU bootloader upload (iBSS / iBEC)
            let range: ClosedRange<Double> = (targetKind == .intelT2BridgeOS) ? 0.10...0.20 : 0.10...0.18
            let mapped = interpolate(range, fraction: frac)
            let label = "Sending DFU Bootloader (iBSS/iBEC) — \(percent)%"
            return emitOperationProgress(
                opKey: "op2",
                opPercent: percent,
                consoleStep: 25,
                progress: mapped,
                stageIndex: 0,
                step: label,
                timestamp: timestamp
            )

        case 13:
            // Primary ASR image transfer (the long 15 GB macOS stream or BridgeOS image)
            sawASRTransferStart = true
            let range: ClosedRange<Double> = (targetKind == .intelT2BridgeOS) ? 0.35...0.72 : 0.25...0.62
            let mapped = interpolate(range, fraction: frac)
            let stage = (targetKind == .intelT2BridgeOS) ? 2 : 1
            let title = (targetKind == .intelT2BridgeOS)
                ? "Flashing BridgeOS System Image — \(percent)%"
                : "Streaming macOS System Image (ASR) — \(percent)%"
            return emitOperationProgress(
                opKey: "op13",
                opPercent: percent,
                consoleStep: 10,
                progress: mapped,
                stageIndex: stage,
                step: title,
                timestamp: timestamp
            )

        case 14:
            // Post-ASR volume verification
            let range: ClosedRange<Double> = (targetKind == .intelT2BridgeOS) ? 0.72...0.84 : 0.62...0.65
            let mapped = interpolate(range, fraction: frac)
            let stage = (targetKind == .intelT2BridgeOS) ? 2 : 1
            let title = (targetKind == .intelT2BridgeOS)
                ? "Verifying BridgeOS Volume — \(percent)%"
                : "Verifying Restored macOS Volume — \(percent)%"
            return emitOperationProgress(
                opKey: "op14",
                opPercent: percent,
                consoleStep: 25,
                progress: mapped,
                stageIndex: stage,
                step: title,
                timestamp: timestamp
            )

        case 78:
            // Context-aware multi-pass volume population / Cryptex1 / RecoveryOS / SSV Seal
            let ctx = activeOp78Context
            let mapped = interpolate(ctx.progressRange, fraction: frac)
            let title = "\(ctx.title) — \(percent)%"
            return emitOperationProgress(
                opKey: "op78_\(ctx.title)",
                opPercent: percent,
                consoleStep: ctx.consoleStepPercent,
                progress: mapped,
                stageIndex: ctx.stageIndex,
                step: title,
                timestamp: timestamp
            )

        case 81:
            // System fixup & configuration
            let range: ClosedRange<Double> = (targetKind == .intelT2BridgeOS) ? 0.88...0.94 : 0.89...0.905
            let mapped = interpolate(range, fraction: frac)
            let stage = (targetKind == .intelT2BridgeOS) ? 3 : 2
            let title = (targetKind == .intelT2BridgeOS)
                ? "Applying BridgeOS System Fixups — \(percent)%"
                : "Applying macOS System Fixups — \(percent)%"
            return emitOperationProgress(
                opKey: "op81",
                opPercent: percent,
                consoleStep: 25,
                progress: mapped,
                stageIndex: stage,
                step: title,
                timestamp: timestamp
            )

        default:
            return nil
        }
    }

    private mutating func handleCheckpoint(_ name: String, timestamp: String) -> AMRestoreProgressUpdate? {
        let lower = name.lowercased()
        guard lower != lastMilestoneCheckpoint else { return nil }

        if targetKind == .intelT2BridgeOS {
            switch lower {
            case "update_nand_firmware":
                lastMilestoneCheckpoint = lower
                return emitMilestone(progress: 0.32, stageIndex: 1, step: "Updating T2 NAND firmware...", consoleTag: "CHECKPOINT", timestamp: timestamp)
            case "load_sep_os":
                lastMilestoneCheckpoint = lower
                return emitMilestone(progress: 0.34, stageIndex: 1, step: "Loading Secure Enclave (SEP) OS...", consoleTag: "CHECKPOINT", timestamp: timestamp)
            case "clean_nand":
                lastMilestoneCheckpoint = lower
                return emitMilestone(progress: 0.38, stageIndex: 2, step: "Wiping T2 NAND & SSD security keys...", consoleTag: "CHECKPOINT", timestamp: timestamp)
            case "boot_mac_efi":
                lastMilestoneCheckpoint = lower
                return emitMilestone(progress: 0.40, stageIndex: 2, step: "Updating Intel Mac EFI firmware...", consoleTag: "CHECKPOINT", timestamp: timestamp)
            case "format_effaceable_storage", "format_ean_storage":
                lastMilestoneCheckpoint = lower
                return emitMilestone(progress: 0.42, stageIndex: 2, step: "Formatting T2 effaceable storage...", consoleTag: "CHECKPOINT", timestamp: timestamp)
            case "create_filesystem_partitions":
                lastMilestoneCheckpoint = lower
                return emitMilestone(progress: 0.45, stageIndex: 2, step: "Creating BridgeOS APFS partitions...", consoleTag: "CHECKPOINT", timestamp: timestamp)
            case "update_partitions_for_apfs":
                lastMilestoneCheckpoint = lower
                return emitMilestone(progress: 0.50, stageIndex: 2, step: "Preparing BridgeOS APFS volumes...", consoleTag: "CHECKPOINT", timestamp: timestamp)
            case "bless_system_volume":
                lastMilestoneCheckpoint = lower
                return emitMilestone(progress: 0.88, stageIndex: 3, step: "Blessing BridgeOS system volume...", consoleTag: "CHECKPOINT", timestamp: timestamp)
            case "unmount_filesystems":
                lastMilestoneCheckpoint = lower
                return emitMilestone(progress: 0.96, stageIndex: 3, step: "Unmounting BridgeOS filesystems & finalizing...", consoleTag: "CHECKPOINT", timestamp: timestamp)
            default:
                return nil
            }
        }

        // Apple Silicon (M-Series) RestoreOS Checkpoints
        switch lower {
        case "generate_boot_policies", "generate_default_local_policy":
            lastMilestoneCheckpoint = lower
            return emitMilestone(progress: 0.825, stageIndex: 2, step: "Generating Apple Silicon Local Boot Policies...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "populate_preboot_volume":
            lastMilestoneCheckpoint = lower
            activeOp78Context = .prebootAndPairedRecovery
            return emitMilestone(progress: 0.835, stageIndex: 2, step: "Populating Preboot volume...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "populate_paired_recovery_volume":
            lastMilestoneCheckpoint = lower
            activeOp78Context = .prebootAndPairedRecovery
            return emitMilestone(progress: 0.84, stageIndex: 2, step: "Populating Paired Recovery volume...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "bless_system_volume":
            lastMilestoneCheckpoint = lower
            return emitMilestone(progress: 0.885, stageIndex: 2, step: "Blessing macOS System volume...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "restored_fixup_system":
            lastMilestoneCheckpoint = lower
            return emitMilestone(progress: 0.89, stageIndex: 2, step: "Applying macOS system fixups...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "install_kernel_cache":
            lastMilestoneCheckpoint = lower
            return emitMilestone(progress: 0.905, stageIndex: 2, step: "Installing signed Apple Silicon Kernel Cache...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "attest_restore":
            lastMilestoneCheckpoint = lower
            return emitMilestone(progress: 0.91, stageIndex: 3, step: "Cryptographically attesting restore...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "recovery_os_restore":
            lastMilestoneCheckpoint = lower
            return emitMilestone(progress: 0.915, stageIndex: 3, step: "Restoring System RecoveryOS...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "macos_populate_system_recovery_os":
            lastMilestoneCheckpoint = lower
            activeOp78Context = .systemRecoveryOS
            return emitMilestone(progress: 0.92, stageIndex: 3, step: "Populating System RecoveryOS volume...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "seal_system_volume":
            lastMilestoneCheckpoint = lower
            activeOp78Context = .sealSystemVolume
            return emitMilestone(progress: 0.96, stageIndex: 3, step: "Sealing macOS System Volume (SSV)...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "create_system_snapshot":
            lastMilestoneCheckpoint = lower
            return emitMilestone(progress: 0.99, stageIndex: 3, step: "Creating signed APFS System Snapshot...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        case "unmount_filesystems":
            lastMilestoneCheckpoint = lower
            return emitMilestone(progress: 0.99, stageIndex: isRevive ? 3 : 4, step: "Unmounting filesystems & completing restore...", consoleTag: "CHECKPOINT", timestamp: timestamp)
        default:
            return nil
        }
    }

    private mutating func emitOperationProgress(
        opKey: String,
        opPercent: Int,
        consoleStep: Int,
        progress newProgress: Double,
        stageIndex newStage: Int,
        step: String,
        timestamp: String
    ) -> AMRestoreProgressUpdate {
        let clamped = max(progress, min(0.99, newProgress))
        progress = clamped
        stageIndex = max(stageIndex, newStage)
        currentStepLabel = step

        let keyChanged = (opKey != lastEmittedOpKey)
        let shouldEmitConsole = keyChanged
            || opPercent == 100
            || (opPercent > 0 && abs(opPercent - lastEmittedOpPercent) >= consoleStep)

        var consoleLine: String?
        if shouldEmitConsole {
            lastEmittedOpKey = opKey
            lastEmittedOpPercent = opPercent
            let overallPct = Int((clamped * 100.0).rounded())
            consoleLine = "[\(timestamp)] [LIVE • \(overallPct)%] \(step)"
        }

        return AMRestoreProgressUpdate(
            progress: clamped,
            stepLabel: step,
            stageIndex: stageIndex,
            consoleLine: consoleLine
        )
    }

    private mutating func emitMilestone(
        progress newProgress: Double,
        stageIndex newStage: Int,
        step: String,
        consoleTag: String,
        timestamp: String
    ) -> AMRestoreProgressUpdate {
        let clamped = max(progress, min(0.99, newProgress))
        progress = clamped
        stageIndex = max(stageIndex, newStage)
        currentStepLabel = step
        let overallPct = Int((clamped * 100.0).rounded())
        return AMRestoreProgressUpdate(
            progress: clamped,
            stepLabel: step,
            stageIndex: stageIndex,
            consoleLine: "[\(timestamp)] [\(consoleTag) • \(overallPct)%] \(step)"
        )
    }

    private func interpolate(_ range: ClosedRange<Double>, fraction: Double) -> Double {
        let f = max(0.0, min(1.0, fraction))
        return range.lowerBound + (range.upperBound - range.lowerBound) * f
    }

    // MARK: - Line Parsing Helpers

    nonisolated static func stripLeadingBracketTimestamp(_ line: String) -> String {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else {
            return line
        }
        let after = line.index(after: close)
        return String(line[after...]).trimmingCharacters(in: .whitespaces)
    }

    nonisolated static func extractBracketHHMMSS(from line: String) -> String? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        let inside = String(line[line.index(after: line.startIndex)..<close])
        guard inside.count >= 8 else { return nil }
        let prefix8 = String(inside.prefix(8))
        let parts = prefix8.split(separator: ":")
        guard parts.count == 3, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }) else {
            return nil
        }
        return prefix8
    }

    /// Extracts leading `[HH:MM:SS.xxxx]` / `[HH:MM:SS.xxx]` preserving native fractional millisecond precision
    /// (e.g. `"[10:53:30.2251] ..."` -> `"10:53:30.2251"`, `"[10:53:30.194] ..."` -> `"10:53:30.194"`,
    /// `"[10:53:30] ..."` -> `"10:53:30.000"`).
    nonisolated static func extractBracketHHMMSSMillis(from line: String) -> String? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        let inside = String(line[line.index(after: line.startIndex)..<close]).trimmingCharacters(in: .whitespaces)
        guard inside.count >= 8 else { return nil }
        let prefix8 = String(inside.prefix(8))
        let parts = prefix8.split(separator: ":")
        guard parts.count == 3, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }) else {
            return nil
        }
        if inside.count > 8 {
            let rest = inside.dropFirst(8)
            if rest.first == "." {
                let fracDigits = rest.dropFirst().prefix(while: { $0.isNumber })
                if !fracDigits.isEmpty {
                    if fracDigits.count < 3 {
                        let padded = String(fracDigits) + String(repeating: "0", count: 3 - fracDigits.count)
                        return "\(prefix8).\(padded)"
                    }
                    // Preserve native 3- or 4-digit Apple `.xxxx` sub-millisecond precision cleanly.
                    return "\(prefix8).\(fracDigits.prefix(4))"
                }
            }
        }
        return "\(prefix8).000"
    }

    nonisolated static func parseOperationProgress(from body: String) -> (number: Int, percent: Int)? {
        guard let opRange = body.range(of: "operation "),
              let progRange = body.range(of: " progress ", range: opRange.upperBound..<body.endIndex) else {
            return nil
        }
        let opNumStr = body[opRange.upperBound..<progRange.lowerBound].trimmingCharacters(in: .whitespaces)
        let pctStr = body[progRange.upperBound...].trimmingCharacters(in: .whitespaces)
            .components(separatedBy: CharacterSet.whitespaces).first ?? ""
        guard let opNum = Int(opNumStr), let pct = Int(pctStr) else {
            return nil
        }
        return (opNum, pct)
    }

    nonisolated static func parseStartedCheckpoint(from body: String) -> String? {
        guard body.contains("Started checkpoint id:"),
              let openParen = body.firstIndex(of: "("),
              let closeParen = body[openParen...].firstIndex(of: ")"),
              openParen < closeParen else {
            return nil
        }
        let name = String(body[body.index(after: openParen)..<closeParen])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Normalizes an ECID string (`"0x000A1B2C3D4E5F"`, `"0xA1B2C3D4E5F"`, or decimal)
    /// into uppercase canonical hex without leading `0x` or leading zeros so it matches
    /// Apple's `ACURestoreLogs/Restore/%llX/host.log` directory name reliably.
    nonisolated static func normalizedECIDHex(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.lowercased().hasPrefix("ecid:") || trimmed.lowercased().hasPrefix("ecid-") {
            trimmed = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let hasHexPrefix = trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X")
        let hasHexLetters = trimmed.contains { ("a"..."f").contains($0) || ("A"..."F").contains($0) }
        let isZeroPadded16 = trimmed.count == 16 && trimmed.hasPrefix("0")
        if hasHexPrefix || hasHexLetters || isZeroPadded16 {
            return ECIDNormalizer.canonicalKey(trimmed)
        }
        if trimmed.allSatisfy(\.isNumber) {
            return ECIDNormalizer.fromDecimal(trimmed)
        }
        return ECIDNormalizer.canonicalKey(trimmed)
    }

    private static func nowHHMMSSMillis() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "HH:mm:ss.SSS"
        return df.string(from: Date())
    }
}

/// Lightweight, zero-sudo background file tailer that attaches to Apple's live per-ECID
/// `AMRestore` log (`ACURestoreLogs/Restore/<ECID_HEX>/host.log`, `MacUpdater-*.log`, or
/// `iBridgeUpdater-*.log`) while `cfgutil` is running, streaming real-time line-by-line
/// checkpoints & 1% progress ticks into Yes Restore & Backup.
nonisolated final class AMRestoreLiveLogTailer: @unchecked Sendable {
    private let ecidHex: String
    private let targetKind: AMRestoreTargetKind
    private let startedAt: Date
    private let onRawLogLine: @Sendable (String) -> Void
    private let onAttachedPath: (@Sendable (String) -> Void)?

    private let stateLock = OSAllocatedUnfairLock(initialState: TailerState())
    private let readLock = NSLock()

    private struct TailerState {
        var stopped: Bool = false
        var attachedPath: String?
        var fileOffset: UInt64 = 0
        var partialBuffer: String = ""
        var workerTask: Task<Void, Never>?
    }

    init(
        ecid: String,
        targetKind: AMRestoreTargetKind,
        startedAt: Date = Date(),
        onAttachedPath: (@Sendable (String) -> Void)? = nil,
        onRawLogLine: @escaping @Sendable (String) -> Void
    ) {
        self.ecidHex = ECIDNormalizer.canonicalKey(ecid)
        self.targetKind = targetKind
        self.startedAt = startedAt
        self.onAttachedPath = onAttachedPath
        self.onRawLogLine = onRawLogLine
    }

    func start() {
        let task = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            while !self.isStopped() && !Task.isCancelled {
                let currentPath = self.stateLock.withLock { $0.attachedPath }
                if let path = currentPath {
                    self.readAvailableChunk(from: path)
                } else if let found = self.discoverLiveLogPath() {
                    self.stateLock.withLock {
                        $0.attachedPath = found
                        $0.fileOffset = 0
                        $0.partialBuffer = ""
                    }
                    self.onAttachedPath?(found)
                    self.readAvailableChunk(from: found)
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        stateLock.withLock { state in
            if state.stopped {
                task.cancel()
            } else {
                state.workerTask = task
            }
        }
    }

    deinit {
        stop()
    }

    func stop() {
        let (attached, task) = stateLock.withLock { state -> (String?, Task<Void, Never>?) in
            let wasStopped = state.stopped
            state.stopped = true
            let t = state.workerTask
            state.workerTask = nil
            return (wasStopped ? nil : state.attachedPath, t)
        }
        task?.cancel()
        if let attached, readLock.try() {
            defer { readLock.unlock() }
            readAvailableChunkLocked(from: attached)
        }
    }

    private func isStopped() -> Bool {
        stateLock.withLock { $0.stopped }
    }

    private func readAvailableChunk(from path: String) {
        readLock.lock()
        defer { readLock.unlock() }
        readAvailableChunkLocked(from: path)
    }

    private func readAvailableChunkLocked(from path: String) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }

        let offset = stateLock.withLock { $0.fileOffset }
        do {
            let endOffset = try handle.seekToEnd()
            if endOffset < offset {
                // File was truncated/rotated; reset to 0
                stateLock.withLock {
                    $0.fileOffset = 0
                    $0.partialBuffer = ""
                }
                try handle.seek(toOffset: 0)
            } else if endOffset == offset {
                return
            } else {
                try handle.seek(toOffset: offset)
            }

            guard let data = try handle.readToEnd(), !data.isEmpty else { return }
            let newOffset = try handle.offset()
            let text = String(decoding: data, as: UTF8.self)

            let completedLines: [String] = stateLock.withLock { state in
                state.fileOffset = newOffset
                let combined = state.partialBuffer + text
                let normalized = combined.replacingOccurrences(of: "\r\n", with: "\n")
                var parts = normalized.components(separatedBy: "\n")
                if normalized.hasSuffix("\n") {
                    state.partialBuffer = ""
                    if parts.last == "" { parts.removeLast() }
                } else {
                    state.partialBuffer = parts.popLast() ?? ""
                }
                return parts
            }

            // Preserve native `[HH:MM:SS.xxxx]` precision verbatim on forwarded raw lines.
            for line in completedLines where !line.isEmpty {
                onRawLogLine(line)
            }
        } catch {
            // File may be rotated or cleaned up right at exit — ignore gracefully
        }
    }

    /// Discovers Apple's active per-ECID `AMRestore` log file with zero elevated permissions:
    /// 1. Open `host.log` descriptors held by `com.apple.configurator.xpc.DeviceService` (`ACURestoreLogs/Restore/<ECID_HEX>/host.log`)
    /// 2. Direct lookup under `$TMPDIR` and user `/var/folders/*/*/T/ACURestoreLogs/Restore/<ECID_HEX>/host.log`
    /// 3. Fallback scan of `~/Library/Logs/Mac Updater Logs/` or `iBridge Updater Logs/` for newly created logs
    private func discoverLiveLogPath() -> String? {
        if let fromLsof = Self.findDeviceServiceOpenLog(ecidHex: ecidHex) {
            return fromLsof
        }
        if let fromTemp = Self.findTempACURestoreLog(ecidHex: ecidHex, startedAt: startedAt) {
            return fromTemp
        }
        if let fromUpdaterLogs = Self.findRecentUpdaterLog(targetKind: targetKind, ecidHex: ecidHex, startedAt: startedAt) {
            return fromUpdaterLogs
        }
        return nil
    }

    nonisolated static func findDeviceServiceOpenLog(ecidHex: String) -> String? {
        let pgrep = runQuickCapture("/usr/bin/pgrep", arguments: ["-f", "com.apple.configurator.xpc.DeviceService"])
        let pids = pgrep
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        guard !pids.isEmpty else { return nil }

        let lsofOut = runQuickCapture("/usr/sbin/lsof", arguments: ["-Fn", "-p", pids.joined(separator: ",")])
        let upperECID = ECIDNormalizer.canonicalKey(ecidHex)
        let upperHex16 = ECIDNormalizer.hex16(ecidHex)
        var fallbackHostLog: String?

        var openLogs: [String] = []
        for rawLine in lsofOut.components(separatedBy: .newlines) {
            guard rawLine.hasPrefix("n") else { continue }
            let path = String(rawLine.dropFirst())
            guard path.contains("ACURestoreLogs") && path.hasSuffix("/host.log") else { continue }
            openLogs.append(path)
            let upperPath = path.uppercased()
            if !upperECID.isEmpty && (upperPath.contains("/\(upperECID)/HOST.LOG") || (!upperHex16.isEmpty && upperPath.contains("/\(upperHex16)/HOST.LOG"))) {
                return path
            }
            if fallbackHostLog == nil {
                fallbackHostLog = path
            }
        }
        // When ECID is known, never attach to a foreign ECID's host.log during parallel restores!
        if !upperECID.isEmpty {
            return nil
        }
        return openLogs.count == 1 ? fallbackHostLog : nil
    }

    nonisolated static func findTempACURestoreLog(ecidHex: String, startedAt: Date) -> String? {
        let fm = FileManager.default
        let cutoff = startedAt.addingTimeInterval(-10)
        let home = fm.homeDirectoryForCurrentUser
        let canonical = ECIDNormalizer.canonicalKey(ecidHex)
        var candidateRoots: [URL] = [
            // Apple Configurator's actual App-Sandboxed XPC container temp paths (readable when FDA is active)
            home.appendingPathComponent("Library/Containers/com.apple.configurator.xpc.DeviceService/Data/tmp", isDirectory: true),
            home.appendingPathComponent("Library/Containers/com.apple.configurator.ui/Data/tmp", isDirectory: true),
            fm.temporaryDirectory
        ]
        // Also check sibling per-user XPC temp folders directly under `/var/folders/<xx>/<yy>/T`
        let tmpParent = fm.temporaryDirectory.standardizedFileURL
        let perUserT: URL? = (tmpParent.lastPathComponent == "T")
            ? tmpParent
            : (tmpParent.deletingLastPathComponent().lastPathComponent == "T" ? tmpParent.deletingLastPathComponent() : nil)
        if let perUserT {
            candidateRoots.append(perUserT.appendingPathComponent("com.apple.configurator.xpc.DeviceService", isDirectory: true))
            candidateRoots.append(perUserT.appendingPathComponent("com.apple.configurator.ui", isDirectory: true))
            candidateRoots.append(perUserT)
        }

        var seen = Set<String>()
        for root in candidateRoots {
            let key = root.path
            guard seen.insert(key).inserted else { continue }
            let restoreRoot = root.appendingPathComponent("ACURestoreLogs/Restore", isDirectory: true)
            if !canonical.isEmpty {
                let exact = restoreRoot
                    .appendingPathComponent(canonical, isDirectory: true)
                    .appendingPathComponent("host.log")
                if fm.fileExists(atPath: exact.path), isFileFresh(exact.path, cutoff: cutoff) {
                    return exact.path
                }
            }
            if let subdirs = try? fm.contentsOfDirectory(at: restoreRoot, includingPropertiesForKeys: nil) {
                for dir in subdirs {
                    let candidate = dir.appendingPathComponent("host.log")
                    if fm.fileExists(atPath: candidate.path), isFileFresh(candidate.path, cutoff: cutoff) {
                        if canonical.isEmpty || ECIDNormalizer.matches(dir.lastPathComponent, canonical) {
                            return candidate.path
                        }
                    }
                }
            }
        }
        return nil
    }

    nonisolated static func findRecentUpdaterLog(
        targetKind: AMRestoreTargetKind,
        ecidHex: String,
        startedAt: Date
    ) -> String? {
        let fm = FileManager.default
        let folderName = (targetKind == .intelT2BridgeOS) ? "iBridge Updater Logs" : "Mac Updater Logs"
        let dirURL = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)

        guard let files = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let cutoff = startedAt.addingTimeInterval(-3)
        let recent = files
            .filter { $0.pathExtension.lowercased() == "log" }
            .compactMap { url -> (URL, Date)? in
                guard let mdate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      mdate >= cutoff else {
                    return nil
                }
                return (url, mdate)
            }
            .sorted { $0.1 > $1.1 }

        let canonical = ECIDNormalizer.canonicalKey(ecidHex)
        let hex16 = ECIDNormalizer.hex16(ecidHex)

        // L-09: Read ONLY the first 8192 bytes via FileHandle.read(upToCount: 8192)
        // instead of loading entire multi-MB log files into memory every 500ms.
        for (url, _) in recent.prefix(4) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            guard let headData = try? handle.read(upToCount: 8192), !headData.isEmpty else { continue }
            let headUpper = String(decoding: headData, as: UTF8.self).uppercased()
            if canonical.isEmpty
                || headUpper.contains(canonical)
                || (!hex16.isEmpty && headUpper.contains(hex16)) {
                return url.path
            }
        }
        return nil
    }

    private nonisolated static func isFileFresh(_ path: String, cutoff: Date) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let mdate = attrs[.modificationDate] as? Date else {
            return true
        }
        return mdate >= cutoff
    }

    private nonisolated static func runQuickCapture(
        _ executable: String,
        arguments: [String],
        timeout: TimeInterval = 3.0
    ) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let outBox = OSAllocatedUnfairLock(initialState: Data())
        let readGroup = DispatchGroup()
        let exitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            exitSem.signal()
        }

        readGroup.enter()
        do {
            try proc.run()
            try? outPipe.fileHandleForWriting.close()
        } catch {
            try? outPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            readGroup.leave()
            return ""
        }

        DispatchQueue.global(qos: .utility).async {
            let data = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            try? outPipe.fileHandleForReading.close()
            outBox.withLock { $0 = data }
            readGroup.leave()
        }

        if exitSem.wait(timeout: .now() + timeout) == .timedOut {
            if proc.isRunning {
                proc.terminate()
                if exitSem.wait(timeout: .now() + 0.5) == .timedOut && proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                    _ = exitSem.wait(timeout: .now() + 0.5)
                }
            }
        }
        _ = readGroup.wait(timeout: .now() + 0.5)
        try? outPipe.fileHandleForReading.close()

        let data = outBox.withLock { $0 }
        return String(decoding: data, as: UTF8.self)
    }
}
