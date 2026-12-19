//
//  DeviceServiceLiveMonitor.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Darwin
import Foundation
import os

/// Pure, deterministic parser for Apple Configurator's `com.apple.configurator.xpc.DeviceService`
/// unified log stream (`log stream --style compact`) paired with live USB-C `anri*` kernel
/// interface byte counters (`getifaddrs` `if_data.ifi_obytes`).
///
/// Zero-sudo & zero-FDA fallback telemetry layer that tracks every hardware transition
/// (DFU → Recovery → TSS → RestoreOS → Live USB-C ASR stream in GB & MB/s → Cryptex1 →
/// System RecoveryOS → SSV Seal → Reboot → BootedOS 'Hello') even when macOS TCC sandboxes
/// `DeviceService`'s private `host.log` file.
nonisolated struct DeviceServiceUnifiedLogParser: Sendable {
    let targetKind: AMRestoreTargetKind
    let isRevive: Bool
    let expectedPayloadBytes: UInt64

    private(set) var progress: Double = 0.05
    private(set) var stageIndex: Int = 0
    private(set) var currentStepLabel: String = "Preparing DFU restore..."
    private(set) var discoveredInterface: String?
    private(set) var lastBytesTransferred: UInt64 = 0
    private(set) var lastSpeedMBps: Double = 0.0
    private(set) var isInRestoreOS: Bool = false
    private(set) var sawBulkTransferStart: Bool = false
    private(set) var sawBulkTransferComplete: Bool = false

    private var sawDFUDisconnect: Bool = false
    private var sawRecoveryConnect: Bool = false
    private var sawVariantMatch: Bool = false
    private var sawRecoveryDisconnect: Bool = false
    private var sawRestoreOSConnect: Bool = false
    private var sawSOCKSProxy: Bool = false
    private var sawCryptexPhase: Bool = false
    private var sawFinalizeSocket: Bool = false
    private var sawRestoreOSDisconnect: Bool = false
    private var sawBootedOSConnect: Bool = false
    private var postASRDisconnectCount: Int = 0

    private var baselineTXBytes: UInt64?
    private var lastSampleTXBytes: UInt64 = 0
    private var lastSampleTime: TimeInterval?
    private var bulkQuietSince: TimeInterval?
    private var bulkCompletedAt: TimeInterval?
    private var lastEmittedTransferBucket: Int = -1
    private var lastEmittedPostASRBucket: Int = -1

    init(
        targetKind: AMRestoreTargetKind,
        isRevive: Bool = false,
        expectedPayloadBytes: UInt64? = nil
    ) {
        self.targetKind = targetKind
        self.isRevive = isRevive
        if let expectedPayloadBytes, expectedPayloadBytes >= 100_000_000 {
            self.expectedPayloadBytes = expectedPayloadBytes
        } else if targetKind == .intelT2BridgeOS {
            self.expectedPayloadBytes = isRevive ? 350_000_000 : 850_000_000
        } else {
            self.expectedPayloadBytes = isRevive ? 2_500_000_000 : 15_200_000_000
        }
    }

    /// Consumes a single compact line from `/usr/bin/log stream --predicate 'process == "com.apple.configurator.xpc.DeviceService"' --style compact`.
    mutating func consumeLogLine(_ rawLine: String, timestamp: String? = nil) -> AMRestoreProgressUpdate? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        let ts = timestamp ?? Self.extractCompactHHMMSS(from: trimmed) ?? Self.nowHHMMSS()

        // Always inspect for live Apple Network Restore Interface (`%anri19`, etc.)
        if let iface = Self.extractANRIInterface(from: trimmed) {
            let isNew = (discoveredInterface == nil)
            discoveredInterface = iface
            if isNew && !sawSOCKSProxy {
                isInRestoreOS = true
                sawSOCKSProxy = true
                let pct = (targetKind == .intelT2BridgeOS) ? 0.36 : 0.26
                let stg = (targetKind == .intelT2BridgeOS) ? 2 : 1
                let label = (targetKind == .intelT2BridgeOS)
                    ? "USB-C restore link active (\(iface)) — starting BridgeOS stream..."
                    : "USB-C restore link active (\(iface)) — starting macOS image stream..."
                return emitMilestone(progress: pct, stageIndex: stg, step: label, tag: "USB-C", timestamp: ts)
            }
        }

        // 1. DFU Bootloader finished → Mac reboots out of DFU into iBoot Recovery
        if lower.contains("dfu mode device disconnected") && !sawDFUDisconnect {
            sawDFUDisconnect = true
            let pct = (targetKind == .intelT2BridgeOS) ? 0.20 : 0.12
            let stg = (targetKind == .intelT2BridgeOS) ? 1 : 0
            return emitMilestone(
                progress: pct,
                stageIndex: stg,
                step: "DFU bootloader uploaded — rebooting into iBoot Recovery...",
                tag: "DFU",
                timestamp: ts
            )
        }

        // 2. Recovery Mode connected
        if lower.contains("recovery mode device connected") && !sawRecoveryConnect {
            sawRecoveryConnect = true
            let pct = (targetKind == .intelT2BridgeOS) ? 0.24 : 0.15
            let stg = (targetKind == .intelT2BridgeOS) ? 1 : 0
            return emitMilestone(
                progress: pct,
                stageIndex: stg,
                step: "Recovery mode connected — requesting Apple TSS signature...",
                tag: "RECOVERY",
                timestamp: ts
            )
        }

        // 3. Apple TSS Personalization variant resolved
        if (lower.contains("found variant: customer erase install")
            || lower.contains("found variant: macos customer")
            || lower.contains("found variant: customer upgrade"))
            && !sawVariantMatch
        {
            sawVariantMatch = true
            let pct = (targetKind == .intelT2BridgeOS) ? 0.28 : 0.18
            let stg = (targetKind == .intelT2BridgeOS) ? 1 : 0
            return emitMilestone(
                progress: pct,
                stageIndex: stg,
                step: "Apple TSS personalization approved — preparing RestoreOS...",
                tag: "TSS",
                timestamp: ts
            )
        }

        // 4. Recovery Mode disconnected → handing off to RestoreOS
        if lower.contains("recovery mode device disconnected") && !sawRecoveryDisconnect && sawRecoveryConnect {
            sawRecoveryDisconnect = true
            let pct = (targetKind == .intelT2BridgeOS) ? 0.31 : 0.22
            return emitMilestone(
                progress: pct,
                stageIndex: 1,
                step: "Recovery handoff complete — booting RestoreOS...",
                tag: "RECOVERY",
                timestamp: ts
            )
        }

        // 5. RestoreOS connected
        if lower.contains("restoreos mode device connected") && !sawRestoreOSConnect {
            sawRestoreOSConnect = true
            isInRestoreOS = true
            let pct = (targetKind == .intelT2BridgeOS) ? 0.34 : 0.25
            let stg = (targetKind == .intelT2BridgeOS) ? 2 : 1
            return emitMilestone(
                progress: pct,
                stageIndex: stg,
                step: "RestoreOS booted — opening USB-C restore channel...",
                tag: "RESTOREOS",
                timestamp: ts
            )
        }

        // 6. SOCKS proxy established on USB-C restore interface
        if lower.contains("established socks proxy for device") && !sawSOCKSProxy {
            sawSOCKSProxy = true
            isInRestoreOS = true
            let pct = (targetKind == .intelT2BridgeOS) ? 0.36 : 0.26
            let stg = (targetKind == .intelT2BridgeOS) ? 2 : 1
            let ifaceSuffix = discoveredInterface.map { " (\($0))" } ?? ""
            let label = (targetKind == .intelT2BridgeOS)
                ? "USB-C restore link active\(ifaceSuffix) — streaming BridgeOS..."
                : "USB-C restore link active\(ifaceSuffix) — streaming macOS image..."
            return emitMilestone(progress: pct, stageIndex: stg, step: label, tag: "USB-C", timestamp: ts)
        }

        // 7. Post-ASR Cryptex1 / Preboot personalization bursts (only after bulk stream or >= 60%)
        if (lower.contains("socks5server.c") || (lower.contains("url request: server response 200") && isInRestoreOS && sawBulkTransferStart))
            && (sawBulkTransferComplete || progress >= 0.58)
            && !sawCryptexPhase
        {
            sawBulkTransferComplete = true
            sawCryptexPhase = true
            if targetKind == .intelT2BridgeOS {
                return emitMilestone(
                    progress: 0.84,
                    stageIndex: 3,
                    step: "Verifying BridgeOS & T2 firmware signatures...",
                    tag: "BRIDGEOS",
                    timestamp: ts
                )
            }
            return emitMilestone(
                progress: 0.70,
                stageIndex: 2,
                step: "Installing & personalizing Cryptex1 & Preboot...",
                tag: "CRYPTEX",
                timestamp: ts
            )
        }

        // 8. Post-Cryptex RestoreOS volume transitions (System RecoveryOS & SSV Seal)
        if lower.contains("_ammuxedoriokitdevicedisconnected") && isInRestoreOS && (sawBulkTransferComplete || sawCryptexPhase) {
            postASRDisconnectCount += 1
            if targetKind == .appleSiliconMac {
                if postASRDisconnectCount == 1 {
                    return emitMilestone(
                        progress: 0.83,
                        stageIndex: 3,
                        step: "Populating System RecoveryOS volume...",
                        tag: "RECOVERYOS",
                        timestamp: ts
                    )
                } else if postASRDisconnectCount == 2 {
                    return emitMilestone(
                        progress: 0.90,
                        stageIndex: 3,
                        step: "Sealing macOS System Volume (SSV) & APFS snapshot...",
                        tag: "SSV-SEAL",
                        timestamp: ts
                    )
                }
            }
        }

        // 9. RestoreOS shutting down ReverseProxy sockets (unmounting filesystems)
        if (lower.contains("finalizerpsocket") || lower.contains("reverseproxyhost.c")) && isInRestoreOS && !sawFinalizeSocket && progress >= 0.65 {
            sawFinalizeSocket = true
            let pct = (targetKind == .intelT2BridgeOS) ? 0.93 : 0.96
            return emitMilestone(
                progress: pct,
                stageIndex: 3,
                step: targetKind == .intelT2BridgeOS
                    ? "Finalizing BridgeOS & unmounting T2 volumes..."
                    : "Unmounting RestoreOS filesystems & finalizing...",
                tag: "FINALIZE",
                timestamp: ts
            )
        }

        // 10. RestoreOS disconnected → Mac is rebooting into freshly installed macOS
        if lower.contains("restoreos mode device disconnected") && !sawRestoreOSDisconnect {
            sawRestoreOSDisconnect = true
            let pct = (targetKind == .intelT2BridgeOS) ? 0.96 : 0.97
            let stg = (targetKind == .intelT2BridgeOS) ? 3 : (isRevive ? 3 : 4)
            let label = (targetKind == .intelT2BridgeOS)
                ? "BridgeOS flash complete — T2 rebooting..."
                : (isRevive
                    ? "RestoreOS finished — Mac rebooting into macOS..."
                    : "RestoreOS finished — Mac rebooting to 'Hello' screen...")
            return emitMilestone(progress: pct, stageIndex: stg, step: label, tag: "REBOOT", timestamp: ts)
        }

        // 11. BootedOS connected → Target Mac is up at macOS 'Hello' Setup Assistant
        if lower.contains("bootedos mode device connected") && !sawBootedOSConnect {
            sawBootedOSConnect = true
            let stg = (targetKind == .intelT2BridgeOS) ? 3 : (isRevive ? 3 : 4)
            let label = (targetKind == .intelT2BridgeOS)
                ? "Target T2 Mac booted — finalizing session..."
                : (isRevive
                    ? "Target Mac booted into macOS — finalizing revive..."
                    : "Target Mac booted into clean 'Hello' Setup Assistant — finalizing...")
            return emitMilestone(progress: 0.99, stageIndex: stg, step: label, tag: "BOOTED", timestamp: ts)
        }

        return nil
    }

    /// Consumes a live 1-second kernel `ifi_obytes` sample from the USB-C restore interface (`anri*`).
    /// Drives smooth real-time GB transferred, MB/s throughput, and post-ASR sealing progression.
    mutating func consumeInterfaceSample(
        interfaceName: String,
        txBytes: UInt64,
        sampleTime: TimeInterval,
        timestamp: String? = nil
    ) -> AMRestoreProgressUpdate? {
        let ts = timestamp ?? Self.nowHHMMSS()
        if discoveredInterface == nil {
            discoveredInterface = interfaceName
        }

        // Fresh `anri*` interfaces start near 0 bytes; if we attached mid-stream keep 0 baseline if < 50 MB
        if baselineTXBytes == nil {
            baselineTXBytes = (txBytes < 50_000_000) ? 0 : txBytes
            lastSampleTXBytes = txBytes
            lastSampleTime = sampleTime
            return nil
        }

        let base = baselineTXBytes ?? 0
        let transferred: UInt64 = txBytes >= base ? (txBytes - base) : txBytes
        let prevTime = lastSampleTime ?? sampleTime
        let dt = max(0.1, sampleTime - prevTime)
        let deltaBytes: UInt64 = txBytes >= lastSampleTXBytes ? (txBytes - lastSampleTXBytes) : 0
        let speedMBps = (Double(deltaBytes) / dt) / 1_000_000.0

        lastSampleTXBytes = txBytes
        lastSampleTime = sampleTime
        lastBytesTransferred = transferred
        lastSpeedMBps = speedMBps

        // Case A: Actively streaming the macOS / BridgeOS payload over USB-C
        if !sawBulkTransferComplete && transferred >= 5_000_000 && speedMBps >= 0.4 {
            isInRestoreOS = true
            sawBulkTransferStart = true
            bulkQuietSince = nil

            let ratio = min(1.0, Double(transferred) / Double(max(expectedPayloadBytes, 1)))
            let range: ClosedRange<Double> = (targetKind == .intelT2BridgeOS) ? 0.36...0.78 : 0.26...0.65
            let mapped = range.lowerBound + (range.upperBound - range.lowerBound) * ratio
            let clamped = max(progress, min(range.upperBound, mapped))
            progress = clamped

            let stg = (targetKind == .intelT2BridgeOS) ? 2 : 1
            stageIndex = max(stageIndex, stg)

            let sentStr = Self.formatGB(transferred)
            let totalStr = Self.formatGB(expectedPayloadBytes)
            let speedStr = String(format: "%.1f MB/s", speedMBps)
            let label = (targetKind == .intelT2BridgeOS)
                ? "Streaming BridgeOS over USB-C (\(interfaceName)) — \(sentStr) / \(totalStr) • \(speedStr)"
                : "Streaming macOS over USB-C (\(interfaceName)) — \(sentStr) / \(totalStr) • \(speedStr)"
            currentStepLabel = label

            let pctOfTransfer = Int((ratio * 100.0).rounded())
            let bucket = pctOfTransfer / 10
            var consoleLine: String?
            if bucket > lastEmittedTransferBucket && pctOfTransfer >= 5 {
                lastEmittedTransferBucket = bucket
                let overallPct = Int((clamped * 100.0).rounded())
                consoleLine = "[\(ts)] [LIVE • \(overallPct)%] \(label)"
            }
            return AMRestoreProgressUpdate(
                progress: clamped,
                stepLabel: label,
                stageIndex: stageIndex,
                consoleLine: consoleLine
            )
        }

        // Case B: Detect completion of bulk USB-C stream (transferred >= 30% of payload & TX rate quiet >= 8s)
        let minCompletedBytes = max(UInt64(150_000_000), expectedPayloadBytes / 3)
        if sawBulkTransferStart && !sawBulkTransferComplete && transferred >= minCompletedBytes && speedMBps < 0.3 {
            if let quietStart = bulkQuietSince {
                if sampleTime - quietStart >= 8.0 {
                    sawBulkTransferComplete = true
                    bulkCompletedAt = sampleTime
                    let sentStr = Self.formatGB(transferred)
                    if targetKind == .intelT2BridgeOS {
                        return emitMilestone(
                            progress: 0.80,
                            stageIndex: 3,
                            step: "BridgeOS USB-C transfer complete (\(sentStr)) — verifying T2 firmware...",
                            tag: "USB-C",
                            timestamp: ts
                        )
                    }
                    return emitMilestone(
                        progress: 0.66,
                        stageIndex: 2,
                        step: "macOS USB-C transfer complete (\(sentStr)) — installing Cryptex1 & Preboot...",
                        tag: "USB-C",
                        timestamp: ts
                    )
                }
            } else {
                bulkQuietSince = sampleTime
            }
            return nil
        }

        // Case C: Honest bounded progression during post-ASR Cryptex1 → RecoveryOS → SSV Seal (~5–6 min)
        if sawBulkTransferComplete && !sawFinalizeSocket && !sawRestoreOSDisconnect && targetKind == .appleSiliconMac {
            let postStart = bulkCompletedAt ?? sampleTime
            if bulkCompletedAt == nil { bulkCompletedAt = sampleTime }
            let elapsedPost = max(0, sampleTime - postStart)

            let targetProg: Double
            let targetStage: Int
            let label: String
            let bucket: Int

            if elapsedPost < 100 {
                let f = elapsedPost / 100.0
                targetProg = 0.66 + 0.15 * f // 66% -> 81%
                targetStage = 2
                label = "Installing & personalizing Cryptex1 & Preboot..."
                bucket = 1
            } else if elapsedPost < 210 {
                let f = (elapsedPost - 100.0) / 110.0
                targetProg = 0.82 + 0.08 * f // 82% -> 90%
                targetStage = 3
                label = "Populating System RecoveryOS volume..."
                bucket = 2
            } else {
                let f = min(1.0, (elapsedPost - 210.0) / 140.0)
                targetProg = 0.90 + 0.05 * f // 90% -> 95% (strict cap until real unmount/reboot)
                targetStage = 3
                label = "Sealing macOS System Volume (SSV) & verifying snapshot..."
                bucket = 3
            }

            let clamped = max(progress, min(0.95, targetProg))
            let progressedNoticeably = (clamped - progress) >= 0.008 || bucket != lastEmittedPostASRBucket
            guard progressedNoticeably else { return nil }

            progress = clamped
            stageIndex = max(stageIndex, targetStage)
            currentStepLabel = label

            var consoleLine: String?
            if bucket > lastEmittedPostASRBucket {
                lastEmittedPostASRBucket = bucket
                let overallPct = Int((clamped * 100.0).rounded())
                consoleLine = "[\(ts)] [STAGE • \(overallPct)%] \(label)"
            }
            return AMRestoreProgressUpdate(
                progress: clamped,
                stepLabel: label,
                stageIndex: stageIndex,
                consoleLine: consoleLine
            )
        }

        return nil
    }

    private mutating func emitMilestone(
        progress newProgress: Double,
        stageIndex newStage: Int,
        step: String,
        tag: String,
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
            consoleLine: "[\(timestamp)] [\(tag) • \(overallPct)%] \(step)"
        )
    }

    // MARK: - Pure Parsing Helpers

    nonisolated static func extractANRIInterface(from line: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"%?(anri[0-9]+)"#, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: line) else {
            return nil
        }
        return String(line[r]).lowercased()
    }

    nonisolated static func extractCompactHHMMSS(from line: String) -> String? {
        // Matches `2026-12-19 14:18:33.194 ...`
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let timeToken = String(parts[1])
        guard timeToken.count >= 8 else { return nil }
        let hhmmss = String(timeToken.prefix(8))
        let segs = hhmmss.split(separator: ":")
        guard segs.count == 3, segs.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }) else {
            return nil
        }
        return hhmmss
    }

    nonisolated static func formatGB(_ bytes: UInt64) -> String {
        if bytes >= 1_000_000_000 {
            return String(format: "%.1f GB", Double(bytes) / 1_000_000_000.0)
        }
        return String(format: "%.0f MB", Double(bytes) / 1_000_000.0)
    }

    private static func nowHHMMSS() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "HH:mm:ss"
        return df.string(from: Date())
    }
}

/// Pure Darwin `getifaddrs` reader for macOS Apple Network Restore Interface (`anri*`) TX bytes.
/// Runs in-process with zero subprocesses, zero sudo, and zero TCC prompts.
nonisolated enum KernelInterfaceByteReader {
    static func snapshotANRIInterfaces() -> [String: UInt64] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return [:]
        }
        defer { freeifaddrs(first) }

        var result: [String: UInt64] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let namePtr = current.pointee.ifa_name,
                  let addrPtr = current.pointee.ifa_addr,
                  addrPtr.pointee.sa_family == UInt8(AF_LINK),
                  let dataPtr = current.pointee.ifa_data else {
                continue
            }
            let name = String(cString: namePtr)
            guard name.lowercased().hasPrefix("anri") else { continue }
            let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
            let obytes = UInt64(ifData.ifi_obytes)
            result[name] = max(result[name] ?? 0, obytes)
        }
        return result
    }
}

/// Zero-sudo background monitor combining `/usr/bin/log stream` on `com.apple.configurator.xpc.DeviceService`
/// with 1-second kernel `anri*` USB-C byte-counter sampling.
nonisolated final class DeviceServiceLiveMonitor: @unchecked Sendable {
    private let targetECIDNormalized: String?
    private let onLogLine: @Sendable (String) -> Void
    private let onInterfaceSample: @Sendable (String, UInt64, TimeInterval) -> Void
    private let startedAt: Date
    private let initialANRIs: Set<String>

    private let stateLock = OSAllocatedUnfairLock(initialState: MonitorState())

    private struct MonitorState {
        var stopped: Bool = false
        var process: Process?
        var pollingTask: Task<Void, Never>?
        var partialBuffer: String = ""
        var trackedInterface: String?
    }

    init(
        targetECID: String? = nil,
        startedAt: Date = Date(),
        onLogLine: @escaping @Sendable (String) -> Void,
        onInterfaceSample: @escaping @Sendable (String, UInt64, TimeInterval) -> Void
    ) {
        if let ecid = targetECID {
            let norm = ecid.trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
                .replacingOccurrences(of: "0X", with: "")
                .drop(while: { $0 == "0" })
            self.targetECIDNormalized = norm.isEmpty ? nil : String(norm)
        } else {
            self.targetECIDNormalized = nil
        }
        self.startedAt = startedAt
        self.initialANRIs = Set(KernelInterfaceByteReader.snapshotANRIInterfaces().keys)
        self.onLogLine = onLogLine
        self.onInterfaceSample = onInterfaceSample
    }

    private func lineBelongsToAnotherECID(_ line: String) -> Bool {
        guard let target = targetECIDNormalized else { return false }
        // Check explicit ECID mentions (e.g., ECID:0x... or 0x<10-16 hex>)
        let pattern = #"(?i)(?:ecid[:=\s]+(?:0x)?|0x)([0-9a-f]{10,16})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let nsRange = NSRange(line.startIndex..., in: line)
        let matches = regex.matches(in: line, range: nsRange)
        guard !matches.isEmpty else { return false }
        var sawMatchingECID = false
        var sawForeignECID = false
        for m in matches {
            guard m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: line) else { continue }
            let found = String(line[r]).uppercased().drop(while: { $0 == "0" })
            if String(found) == target {
                sawMatchingECID = true
            } else {
                sawForeignECID = true
            }
        }
        return sawForeignECID && !sawMatchingECID
    }

    func setPreferredInterface(_ iface: String) {
        stateLock.withLock { $0.trackedInterface = iface }
    }

    func start() {
        startLogStreamProcess()
        startInterfacePollingLoop()
    }

    func stop() {
        let (proc, task): (Process?, Task<Void, Never>?) = stateLock.withLock { st in
            st.stopped = true
            let p = st.process
            let t = st.pollingTask
            st.process = nil
            st.pollingTask = nil
            return (p, t)
        }
        task?.cancel()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    private func startLogStreamProcess() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        proc.arguments = [
            "stream",
            "--predicate",
            "process == \"com.apple.configurator.xpc.DeviceService\"",
            "--style",
            "compact"
        ]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            let text = String(decoding: data, as: UTF8.self)
            let completedLines: [String] = self.stateLock.withLock { st in
                guard !st.stopped else { return [] }
                let combined = st.partialBuffer + text
                let normalized = combined.replacingOccurrences(of: "\r\n", with: "\n")
                var parts = normalized.components(separatedBy: "\n")
                if normalized.hasSuffix("\n") {
                    st.partialBuffer = ""
                    if parts.last == "" { parts.removeLast() }
                } else {
                    st.partialBuffer = parts.popLast() ?? ""
                }
                return parts
            }
            for line in completedLines where !line.isEmpty {
                if self.lineBelongsToAnotherECID(line) { continue }
                if let iface = DeviceServiceUnifiedLogParser.extractANRIInterface(from: line) {
                    self.setPreferredInterface(iface)
                }
                self.onLogLine(line)
            }
        }

        do {
            try proc.run()
            stateLock.withLock { st in
                if st.stopped {
                    proc.terminate()
                } else {
                    st.process = proc
                }
            }
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
        }
    }

    private func startInterfacePollingLoop() {
        let task = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let stopped = self.stateLock.withLock { $0.stopped }
                if stopped { break }

                let snap = KernelInterfaceByteReader.snapshotANRIInterfaces()
                let preferred = self.stateLock.withLock { $0.trackedInterface }

                let chosenName: String? = {
                    if let preferred, snap[preferred] != nil {
                        return preferred
                    }
                    // Prefer a uniquely new `anri*` interface that appeared after this restore started
                    let freshSet = snap.keys.filter { !self.initialANRIs.contains($0) }
                    if freshSet.count == 1, let fresh = freshSet.first {
                        self.setPreferredInterface(fresh)
                        return fresh
                    }
                    // Fallback ONLY when exactly ONE active `anri*` interface exists on the host (never mix parallel Macs!)
                    if snap.count == 1 {
                        return snap.keys.first
                    }
                    return nil
                }()

                if let iface = chosenName, let txBytes = snap[iface] {
                    let elapsed = Date().timeIntervalSince(self.startedAt)
                    self.onInterfaceSample(iface, txBytes, elapsed)
                }

                try? await Task.sleep(for: .seconds(1))
            }
        }
        stateLock.withLock { $0.pollingTask = task }
    }
}
