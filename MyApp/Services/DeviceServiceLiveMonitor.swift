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
/// unified log stream (`log stream --info --debug --style compact`) paired with live USB-C `anri*` kernel
/// interface byte counters (`sysctl(NET_RT_IFLIST2)` / `getifaddrs` `if_data.ifi_obytes`).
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
    private(set) var sawRestoreOSDisconnect: Bool = false
    private(set) var sawBootedOSConnect: Bool = false

    private var sawDFUDisconnect: Bool = false
    private var sawRecoveryConnect: Bool = false
    private var sawVariantMatch: Bool = false
    private var sawRecoveryDisconnect: Bool = false
    private var sawRestoreOSConnect: Bool = false
    private var sawSOCKSProxy: Bool = false
    private var sawCryptexPhase: Bool = false
    private var sawFinalizeSocket: Bool = false
    private var postASRDisconnectCount: Int = 0

    private var baselineTXBytes: UInt64?
    private var cumulativeTXBytes: UInt64 = 0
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
        // M-15: Revive only flashes bootloader/RecoveryOS/firmware (~2.5 GB M-Series / ~350 MB T2);
        // NEVER override Revive with the full 15–18 GB macOS IPSW archive size!
        if isRevive {
            self.expectedPayloadBytes = (targetKind == .intelT2BridgeOS) ? 350_000_000 : 2_500_000_000
        } else if let expectedPayloadBytes, expectedPayloadBytes >= 100_000_000 {
            self.expectedPayloadBytes = expectedPayloadBytes
        } else if targetKind == .intelT2BridgeOS {
            self.expectedPayloadBytes = 850_000_000
        } else {
            self.expectedPayloadBytes = 15_200_000_000
        }
    }

    /// Consumes a single compact line from `/usr/bin/log stream --info --debug --style compact`.
    mutating func consumeLogLine(_ rawLine: String, timestamp: String? = nil) -> AMRestoreProgressUpdate? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        let ts = timestamp ?? Self.extractCompactHHMMSSMillis(from: trimmed) ?? Self.nowHHMMSSMillis()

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

        // 7. Post-ASR Cryptex1 / Preboot personalization bursts (only after bulk stream or >= 58%)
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
        let ts = timestamp ?? Self.nowHHMMSSMillis()
        if discoveredInterface == nil {
            discoveredInterface = interfaceName
        }

        // Fresh `anri*` interfaces start near 0 bytes; if we attached mid-stream keep 0 baseline if < 50 MB
        if baselineTXBytes == nil {
            baselineTXBytes = (txBytes < 50_000_000) ? 0 : txBytes
            cumulativeTXBytes = (txBytes < 50_000_000) ? txBytes : 0
            lastSampleTXBytes = txBytes
            lastSampleTime = sampleTime
            return nil
        }

        let prevTime = lastSampleTime ?? sampleTime
        let dt = max(0.1, sampleTime - prevTime)
        let deltaBytes: UInt64
        if txBytes >= lastSampleTXBytes {
            deltaBytes = txBytes - lastSampleTXBytes
        } else if lastSampleTXBytes <= UInt64(UInt32.max) && txBytes <= UInt64(UInt32.max) {
            // Handle 32-bit interface byte counter wraparound cleanly past 4 GiB
            deltaBytes = KernelInterfaceByteReader.accumulateCounterDelta(
                previous: lastSampleTXBytes,
                current: txBytes,
                is32BitCounter: true
            )
        } else {
            deltaBytes = 0
        }
        cumulativeTXBytes &+= deltaBytes
        let transferred: UInt64 = cumulativeTXBytes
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

    private static let anriInterfaceRegex = try? NSRegularExpression(
        pattern: #"%?(anri[0-9]+)"#,
        options: [.caseInsensitive]
    )

    nonisolated static func accumulateCounterDelta(
        previous: UInt64,
        current: UInt64,
        is32BitCounter: Bool
    ) -> UInt64 {
        KernelInterfaceByteReader.accumulateCounterDelta(
            previous: previous,
            current: current,
            is32BitCounter: is32BitCounter
        )
    }

    nonisolated static func extractANRIInterface(from line: String) -> String? {
        guard let regex = Self.anriInterfaceRegex else {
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

    /// Extracts full millisecond timestamp `HH:mm:ss.SSS` from compact unified log lines
    /// (`2026-12-19 14:18:33.194 ...` or `12:00:00.000 ...`).
    nonisolated static func extractCompactHHMMSSMillis(from line: String) -> String? {
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        let candidates: [Substring] = parts.count >= 2 ? [parts[1], parts[0]] : parts
        for rawToken in candidates {
            let token = String(rawToken)
            guard token.count >= 8 else { continue }
            let hhmmss = String(token.prefix(8))
            let segs = hhmmss.split(separator: ":")
            guard segs.count == 3, segs.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }) else {
                continue
            }
            if token.count > 8 {
                let rest = token.dropFirst(8)
                if rest.first == "." {
                    let frac = rest.dropFirst().prefix(while: { $0.isNumber })
                    if !frac.isEmpty {
                        let padded = String(frac) + "000"
                        return "\(hhmmss).\(padded.prefix(3))"
                    }
                }
            }
            return "\(hhmmss).000"
        }
        return nil
    }

    nonisolated static func formatGB(_ bytes: UInt64) -> String {
        if bytes >= 1_000_000_000 {
            return String(format: "%.1f GB", Double(bytes) / 1_000_000_000.0)
        }
        return String(format: "%.0f MB", Double(bytes) / 1_000_000.0)
    }

    private static func nowHHMMSSMillis() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "HH:mm:ss.SSS"
        return df.string(from: Date())
    }
}

/// Pure Darwin 64-bit `sysctl(NET_RT_IFLIST2)` reader (with 32-bit wraparound-safe `getifaddrs` fallback)
/// for macOS Apple Network Restore Interface (`anri*`) TX bytes.
/// Runs in-process with zero subprocesses, zero sudo, and zero TCC prompts, accurately tracking >4 GiB IPSW transfers.
nonisolated enum KernelInterfaceByteReader {
    private struct Fallback32State {
        var lastRaw32: UInt64
        var accumulated64: UInt64
    }

    private static let fallbackAccumulatorLock = OSAllocatedUnfairLock(initialState: [String: Fallback32State]())

    /// Pure monotonic counter delta calculator supporting both 64-bit (`if_data64`) and 32-bit (`if_data`) counters.
    static func accumulateCounterDelta(
        previous: UInt64,
        current: UInt64,
        is32BitCounter: Bool
    ) -> UInt64 {
        if is32BitCounter {
            return (current &- previous) & 0xFFFF_FFFF
        }
        return current >= previous ? (current - previous) : 0
    }

    static func snapshotANRIInterfaces() -> [String: UInt64] {
        if let sysctlResult = snapshotANRIInterfacesViaSysctl64() {
            return sysctlResult
        }
        return snapshotANRIInterfacesViaGetifaddrs()
    }

    /// Queries macOS 64-bit interface statistics via `sysctl([CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0])`
    /// (`if_msghdr2.ifm_data.ifi_obytes` is `UInt64`, eliminating 4 GiB wraparound on 15+ GB IPSW restores).
    private static func snapshotANRIInterfacesViaSysctl64() -> [String: UInt64]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length: size_t = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else {
            return nil
        }

        // Allocate with small headroom in case interfaces appear between size query and read
        var bufferLength = length + 4096
        var buffer = [UInt8](repeating: 0, count: bufferLength)
        var actualLength = bufferLength
        if sysctl(&mib, UInt32(mib.count), &buffer, &actualLength, nil, 0) != 0 {
            // Retry once if buffer was still too small
            guard errno == ENOMEM,
                  sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0,
                  length > 0 else {
                return nil
            }
            bufferLength = length + 8192
            buffer = [UInt8](repeating: 0, count: bufferLength)
            actualLength = bufferLength
            guard sysctl(&mib, UInt32(mib.count), &buffer, &actualLength, nil, 0) == 0 else {
                return nil
            }
        }

        var result: [String: UInt64] = [:]
        let hdrSize = MemoryLayout<if_msghdr>.size
        let hdr2Size = MemoryLayout<if_msghdr2>.size
        let sdlSize = MemoryLayout<sockaddr_dl>.size
        let sdlDataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) ?? 8

        buffer.withUnsafeBytes { rawBuf in
            var offset = 0
            while offset + hdrSize <= actualLength {
                let hdr = rawBuf.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let msgLen = Int(hdr.ifm_msglen)
                guard msgLen > 0, offset + msgLen <= actualLength else { break }

                if Int32(hdr.ifm_type) == RTM_IFINFO2, msgLen >= hdr2Size {
                    let hdr2 = rawBuf.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var ifaceName: String?

                    let sdlOffset = offset + hdr2Size
                    if sdlOffset + sdlSize <= offset + msgLen {
                        let sdl = rawBuf.loadUnaligned(fromByteOffset: sdlOffset, as: sockaddr_dl.self)
                        if sdl.sdl_family == UInt8(AF_LINK), sdl.sdl_nlen > 0 {
                            let nameStart = sdlOffset + sdlDataOffset
                            let nameEnd = min(nameStart + Int(sdl.sdl_nlen), offset + msgLen)
                            if nameStart < nameEnd {
                                let slice = rawBuf[nameStart..<nameEnd]
                                ifaceName = String(decoding: slice, as: UTF8.self)
                            }
                        }
                    }

                    if ifaceName == nil, hdr2.ifm_index > 0 {
                        var nameBuf = [CChar](repeating: 0, count: Int(IFNAMSIZ))
                        if if_indextoname(UInt32(hdr2.ifm_index), &nameBuf) != nil {
                            ifaceName = String(cString: nameBuf)
                        }
                    }

                    if let name = ifaceName, name.lowercased().hasPrefix("anri") {
                        let obytes = hdr2.ifm_data.ifi_obytes
                        result[name] = max(result[name] ?? 0, obytes)
                    }
                }

                offset += msgLen
            }
        }

        return result
    }

    private static func snapshotANRIInterfacesViaGetifaddrs() -> [String: UInt64] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return [:]
        }
        defer { freeifaddrs(first) }

        var rawSamples: [String: UInt64] = [:]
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
            let obytes32 = UInt64(ifData.ifi_obytes)
            rawSamples[name] = max(rawSamples[name] ?? 0, obytes32)
        }

        // Accumulate 32-bit wraparound monotonically per interface
        let samplesSnapshot = rawSamples
        return fallbackAccumulatorLock.withLock { table in
            var result: [String: UInt64] = [:]
            for (name, raw32) in samplesSnapshot {
                if var existing = table[name] {
                    let delta = accumulateCounterDelta(
                        previous: existing.lastRaw32,
                        current: raw32,
                        is32BitCounter: true
                    )
                    existing.lastRaw32 = raw32
                    existing.accumulated64 &+= delta
                    table[name] = existing
                    result[name] = existing.accumulated64
                } else {
                    table[name] = Fallback32State(lastRaw32: raw32, accumulated64: raw32)
                    result[name] = raw32
                }
            }
            // Prune disappeared interfaces so fresh reconnects start cleanly
            for staleKey in table.keys where samplesSnapshot[staleKey] == nil {
                table.removeValue(forKey: staleKey)
            }
            return result
        }
    }
}

/// Zero-sudo background monitor combining expanded forensic `/usr/bin/log stream --info --debug --style compact`
/// (Configurator DeviceService, Finder AMPDevicesAgent/Discovery/DevicesUI, MobileDeviceUpdater, usbmuxd,
/// remoted, and USB/Thunderbolt/anri* kernel events) with 1-second kernel `anri*` USB-C byte-counter sampling.
nonisolated final class DeviceServiceLiveMonitor: @unchecked Sendable {
    static let forensicUnifiedLogPredicate: String = """
    process == "com.apple.configurator.xpc.DeviceService" \
    OR process == "AMPDevicesAgent" \
    OR process == "AMPDeviceDiscoveryAgent" \
    OR process == "com.apple.amp.devicesui" \
    OR process == "MobileDeviceUpdater" \
    OR process == "usbmuxd" \
    OR process == "remoted" \
    OR (process == "kernel" AND (eventMessage CONTAINS[c] "anri" OR eventMessage CONTAINS[c] "USB" OR eventMessage CONTAINS[c] "Thunderbolt" OR eventMessage CONTAINS[c] "DFU" OR eventMessage CONTAINS[c] "AppleMobileDevice"))
    """

    /// M-17: Global lock table of `anri*` interfaces currently claimed by active monitor instances
    /// so parallel restores on multiple USB-C ports never cross-contaminate each other's byte counters.
    private static let claimedInterfacesLock = OSAllocatedUnfairLock(initialState: [String: UUID]())

    private let monitorID = UUID()
    private let targetECIDNormalized: String?
    private let onLogLine: @Sendable (String) -> Void
    private let onInterfaceSample: @Sendable (String, UInt64, TimeInterval) -> Void
    private let onRawUnifiedLine: (@Sendable (String) -> Void)?
    private let startedAt: Date
    private let initialANRIs: Set<String>

    private let stateLock = OSAllocatedUnfairLock(initialState: MonitorState())

    /// H-20: Strictly match ONLY explicit ECID-labeled fields (`ecid:`, `ecid=`, `ecid `, or
    /// `ACURestoreLogs/Restore/<HEX>/`) — NEVER bare 64-bit heap object pointers (`0x6000...` / `0x7f...`).
    private static let explicitECIDRegex = try? NSRegularExpression(
        pattern: #"(?i)\becid\s*[:=]\s*(0x[0-9a-f]{4,16}|[0-9a-f]{4,20})\b|\becid\s+(0x[0-9a-f]{4,16}|[0-9a-f]{4,20})\b|ACURestoreLogs/Restore/([0-9a-f]{4,16})/"#
    )

    private struct MonitorState {
        var stopped: Bool = false
        var process: Process?
        var stdoutReadHandle: FileHandle?
        var pollingTask: Task<Void, Never>?
        var partialBuffer: String = ""
        var trackedInterface: String?
    }

    init(
        targetECID: String? = nil,
        startedAt: Date = Date(),
        onLogLine: @escaping @Sendable (String) -> Void,
        onInterfaceSample: @escaping @Sendable (String, UInt64, TimeInterval) -> Void,
        onRawUnifiedLine: (@Sendable (String) -> Void)? = nil
    ) {
        if let ecid = targetECID {
            let canonical = ECIDNormalizer.canonicalKey(ecid)
            self.targetECIDNormalized = canonical.isEmpty ? nil : canonical
        } else {
            self.targetECIDNormalized = nil
        }
        self.startedAt = startedAt
        self.initialANRIs = Set(KernelInterfaceByteReader.snapshotANRIInterfaces().keys)
        self.onLogLine = onLogLine
        self.onInterfaceSample = onInterfaceSample
        self.onRawUnifiedLine = onRawUnifiedLine
    }

    deinit {
        stop()
    }

    /// H-20: Returns `true` ONLY when the line explicitly references a foreign ECID (hex or decimal,
    /// normalized via `ECIDNormalizer`) and does NOT reference our target ECID.
    /// Bare 64-bit heap pointers (`0x6000...` / `0x7f...` without an explicit `ecid` label) are ignored.
    nonisolated func lineBelongsToAnotherECID(_ line: String) -> Bool {
        guard let target = targetECIDNormalized else { return false }
        guard let regex = Self.explicitECIDRegex else { return false }
        let nsRange = NSRange(line.startIndex..., in: line)
        let matches = regex.matches(in: line, range: nsRange)
        guard !matches.isEmpty else { return false }

        var sawMatchingECID = false
        var sawForeignECID = false
        for m in matches {
            var captured: String?
            for idx in 1..<m.numberOfRanges {
                let r = m.range(at: idx)
                if r.location != NSNotFound, let swiftRange = Range(r, in: line) {
                    captured = String(line[swiftRange])
                    break
                }
            }
            guard let rawCandidate = captured else { continue }
            let normalized = ECIDNormalizer.canonicalKey(rawCandidate)
            guard !normalized.isEmpty else { continue }
            if normalized == target {
                sawMatchingECID = true
            } else {
                sawForeignECID = true
            }
        }
        return sawForeignECID && !sawMatchingECID
    }

    func setPreferredInterface(_ iface: String) {
        let lower = iface.lowercased()
        let claimed = claimInterfaceIfAvailable(lower)
        if claimed {
            stateLock.withLock { $0.trackedInterface = lower }
        }
    }

    private func claimInterfaceIfAvailable(_ iface: String) -> Bool {
        let myID = monitorID
        return Self.claimedInterfacesLock.withLock { claims in
            if let existing = claims[iface], existing != myID {
                return false
            }
            claims[iface] = myID
            return true
        }
    }

    private func isClaimedByAnotherMonitor(_ iface: String) -> Bool {
        let myID = monitorID
        return Self.claimedInterfacesLock.withLock { claims in
            guard let existing = claims[iface] else { return false }
            return existing != myID
        }
    }

    private func releaseClaimedInterfaces() {
        let myID = monitorID
        Self.claimedInterfacesLock.withLock { claims in
            let owned = claims.filter { $0.value == myID }.map(\.key)
            for key in owned {
                claims.removeValue(forKey: key)
            }
        }
    }

    func start() {
        startLogStreamProcess()
        startInterfacePollingLoop()
    }

    func stop() {
        let (proc, task, readHandle): (Process?, Task<Void, Never>?, FileHandle?) = stateLock.withLock { st in
            st.stopped = true
            let p = st.process
            let t = st.pollingTask
            let h = st.stdoutReadHandle
            st.process = nil
            st.pollingTask = nil
            st.stdoutReadHandle = nil
            st.trackedInterface = nil
            return (p, t, h)
        }
        releaseClaimedInterfaces()
        task?.cancel()
        if let readHandle {
            readHandle.readabilityHandler = nil
            try? readHandle.close()
        }
        if let proc {
            Self.terminateAndReap(proc)
        }
    }

    private static func terminateAndReap(_ proc: Process) {
        if proc.isRunning {
            proc.terminate()
        }
        DispatchQueue.global(qos: .utility).async {
            let exitSem = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .utility).async {
                proc.waitUntilExit()
                exitSem.signal()
            }
            if exitSem.wait(timeout: .now() + 1.0) == .timedOut && proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
                _ = exitSem.wait(timeout: .now() + 1.0)
            }
        }
    }

    private func startLogStreamProcess() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        proc.arguments = [
            "stream",
            "--info",
            "--debug",
            "--style",
            "compact",
            "--predicate",
            Self.forensicUnifiedLogPredicate
        ]
        let outPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let readHandle = outPipe.fileHandleForReading
        let writeHandle = outPipe.fileHandleForWriting

        readHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                try? handle.close()
                return
            }
            guard let self else {
                handle.readabilityHandler = nil
                try? handle.close()
                return
            }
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
                if line.hasPrefix("Filtering the log data using") || line.hasPrefix("Timestamp ") {
                    continue
                }
                if self.lineBelongsToAnotherECID(line) { continue }
                self.onRawUnifiedLine?(line)

                let lower = line.lowercased()
                let isDeviceServiceOrRestoreProcess =
                    lower.contains("com.apple.configurator.xpc.deviceservice")
                    || lower.contains("(mobiledevice)")
                    || lower.contains("mobiledeviceupdater")
                    || lower.contains("anri")

                if isDeviceServiceOrRestoreProcess {
                    if let iface = DeviceServiceUnifiedLogParser.extractANRIInterface(from: line) {
                        self.setPreferredInterface(iface)
                    }
                    self.onLogLine(line)
                }
            }
        }

        do {
            try proc.run()
            try? writeHandle.close()
            let alreadyStopped: Bool = stateLock.withLock { st in
                if st.stopped {
                    return true
                }
                st.process = proc
                st.stdoutReadHandle = readHandle
                return false
            }
            if alreadyStopped {
                readHandle.readabilityHandler = nil
                try? readHandle.close()
                Self.terminateAndReap(proc)
            }
        } catch {
            readHandle.readabilityHandler = nil
            try? writeHandle.close()
            try? readHandle.close()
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
                    // M-17: Prefer a uniquely new, unclaimed `anri*` interface that appeared after this restore started.
                    let freshUnclaimed = snap.keys.filter {
                        !self.initialANRIs.contains($0) && !self.isClaimedByAnotherMonitor($0.lowercased())
                    }
                    if freshUnclaimed.count == 1, let fresh = freshUnclaimed.first {
                        self.setPreferredInterface(fresh)
                        return fresh
                    }
                    // Fallback ONLY when exactly ONE unclaimed active `anri*` interface exists on the host.
                    let unclaimedAll = snap.keys.filter { !self.isClaimedByAnotherMonitor($0.lowercased()) }
                    if snap.count == 1, unclaimedAll.count == 1, let only = unclaimedAll.first {
                        self.setPreferredInterface(only)
                        return only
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
        // M-17: Fix stop/start race — if `stop()` was already called before storing `pollingTask`, cancel immediately.
        stateLock.withLock { st in
            if st.stopped {
                task.cancel()
            } else {
                st.pollingTask = task
            }
        }
    }
}
