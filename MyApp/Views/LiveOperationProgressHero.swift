//
//  LiveOperationProgressHero.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

nonisolated struct OperationStagePillDescriptor: Identifiable, Equatable, Sendable {
    let id: Int
    let title: String
}

nonisolated enum OperationBannerSeverity: Equatable, Sendable {
    case info
    case amber
    case warning
}

nonisolated struct OperationHeroGuidanceBanner: Equatable, Sendable {
    let icon: String
    let title: String
    let message: String
    let severity: OperationBannerSeverity
}

struct OperationHeroItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let progress: Double
    let isRunning: Bool
    let isDryRun: Bool
    let didFail: Bool
    var isLikelyPostFlashSuccess: Bool = false
    let startedAt: Date?
    let completedAt: Date?
    let accentColor: Color
    let stages: [OperationStagePillDescriptor]
    let activeStageIndex: Int
    var targetScreenHint: String? = nil
    var waitCoach: OperationHeroGuidanceBanner? = nil
    var enableMSeriesWaitCoach: Bool = false
    var throughputText: String? = nil
    var isCancelling: Bool = false
    var onCancel: (() -> Void)? = nil
    var onSelect: (() -> Void)? = nil
    var showSafeToUnplugBanner: Bool = true
    var safeToUnplugStatusBadge: String = "Completed"
    var hardwareQCSnapshot: HardwareQCSnapshot? = nil
    var onPrintQRSticker: (() -> Void)? = nil
}

/// Shared top-of-screen Live Progress Hero container used uniformly across
/// Intel TDM, Apple Silicon DFU, Intel T2 DFU, Backup & Images, Sync, and Master Drive Builder.
struct LiveOperationProgressHeroSection: View {
    let runningTitle: String
    let completedTitle: String
    let accentColor: Color
    let items: [OperationHeroItem]
    var onViewConsole: (() -> Void)? = nil

    private var hasRunning: Bool {
        items.contains(where: \.isRunning)
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                heroHeader
                ForEach(items) { item in
                    OperationProgressHeroCard(item: item)
                }
            }
            .padding(6)
        }
    }

    private var heroHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: hasRunning ? "waveform.path.ecg" : "checkmark.seal.fill")
                .font(.title3)
                .foregroundStyle(hasRunning ? accentColor : .green)
            Text(hasRunning ? runningTitle : completedTitle)
                .font(.headline)
            if hasRunning {
                StatusPill(text: "LIVE TELEMETRY", tint: accentColor)
            }
            Spacer()
            if let onViewConsole {
                Button(action: onViewConsole) {
                    Label("View Console", systemImage: "terminal.fill")
                }
                .controlSize(.small)
            }
        }
    }
}

/// Unified high-visibility progress card featuring status pill, bold live step line,
/// large monospaced percentage + isolated elapsed/ETA clock, full-width progress bar,
/// multi-stage pill stepper, and Safe-to-Unplug completion handoff callout.
struct OperationProgressHeroCard: View {
    let item: OperationHeroItem
    var now: Date? = nil

    @State private var isHovering = false

    private var clampedProgress: Double {
        max(0.0, min(1.0, item.progress))
    }

    private var displayAccent: Color {
        if item.didFail {
            return item.isLikelyPostFlashSuccess ? .orange : .red
        }
        return item.isRunning ? item.accentColor : .green
    }

    private var statusIcon: String {
        if item.isRunning { return "bolt.circle.fill" }
        if item.didFail {
            return item.isLikelyPostFlashSuccess ? "exclamationmark.triangle.fill" : "xmark.octagon.fill"
        }
        return "checkmark.circle.fill"
    }

    private var statusLabel: String {
        if item.isRunning { return "IN PROGRESS" }
        if item.didFail {
            return item.isLikelyPostFlashSuccess ? "CHECK TARGET SCREEN" : "FAILED"
        }
        return "SUCCESS"
    }

    var body: some View {
        let accent = displayAccent
        let pctInt = Int((clampedProgress * 100.0).rounded())
        let interactive = item.onSelect != nil

        VStack(alignment: .leading, spacing: 10) {
            topRow(accent: accent, pctInt: pctInt)

            ProgressView(value: clampedProgress)
                .progressViewStyle(.linear)
                .tint(accent)
                .accessibilityLabel("\(item.title), \(statusLabel), \(pctInt) percent")
                .accessibilityValue(item.subtitle)

            if !item.stages.isEmpty {
                stagePipelineRow
            }

            if !item.isRunning && !item.didFail && !item.isDryRun && item.showSafeToUnplugBanner {
                SafeToUnplugBannerCard(
                    deviceLabel: item.title,
                    detail: item.subtitle.isEmpty ? nil : item.subtitle,
                    statusBadge: item.safeToUnplugStatusBadge,
                    hardwareQC: item.hardwareQCSnapshot,
                    compact: true,
                    onPrintQRSticker: item.onPrintQRSticker
                )
            }

            if let hint = item.targetScreenHint, !hint.isEmpty {
                targetScreenHintStrip(hint, accent: accent)
            }

            if let staticCoach = item.waitCoach {
                waitCoachStrip(staticCoach)
            } else if item.enableMSeriesWaitCoach && item.isRunning {
                MSeriesWaitCoachLeaf(
                    startedAt: item.startedAt,
                    isRunning: item.isRunning,
                    isDryRun: item.isDryRun,
                    fixedNow: now,
                    accentColor: item.accentColor
                )
            }
        }
        .padding(10)
        .background(accent.opacity(interactive && isHovering ? 0.11 : 0.07))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                .stroke(accent.opacity(interactive && isHovering ? 0.45 : 0.28), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if interactive {
                isHovering = hovering
            }
        }
        .onTapGesture {
            item.onSelect?()
        }
    }

    private func topRow(accent: Color, pctInt: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: statusIcon)
                .font(.title3)
                .foregroundStyle(accent)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    if item.isDryRun {
                        StatusPill(text: "DRY-RUN", tint: .orange)
                    }
                    StatusPill(text: statusLabel, tint: accent)
                }
                Text(item.subtitle.isEmpty ? (item.isRunning ? "Working..." : "Completed") : item.subtitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(item.didFail && !item.isLikelyPostFlashSuccess ? .red : .primary)
                    .lineLimit(2)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text("\(pctInt)%")
                    .font(.title2.bold().monospacedDigit())
                    .foregroundStyle(accent)
                OperationElapsedETALeaf(
                    startedAt: item.startedAt,
                    completedAt: item.completedAt,
                    progress: clampedProgress,
                    isRunning: item.isRunning,
                    accentColor: item.accentColor,
                    throughputText: item.throughputText,
                    fixedNow: now
                )
            }

            if item.isRunning, let onCancel = item.onCancel {
                Button(item.isCancelling ? "Cancelling…" : "Cancel", role: .destructive, action: onCancel)
                    .controlSize(.small)
                    .disabled(item.isCancelling)
            }
        }
    }

    private var stagePipelineRow: some View {
        HStack(spacing: 6) {
            ForEach(item.stages) { stage in
                stagePill(stage: stage)
            }
        }
    }

    private func stagePill(stage: OperationStagePillDescriptor) -> some View {
        let isDone = stage.id < item.activeStageIndex || (!item.isRunning && !item.didFail)
        let isCurrent = item.isRunning && stage.id == item.activeStageIndex
        let isFailedHere = item.didFail && stage.id == item.activeStageIndex
        let pillColor: Color = isFailedHere
            ? (item.isLikelyPostFlashSuccess ? .orange : .red)
            : (isDone ? .green : (isCurrent ? item.accentColor : .secondary))
        let iconName = isFailedHere
            ? (item.isLikelyPostFlashSuccess ? "exclamationmark.circle.fill" : "xmark.circle.fill")
            : (isDone ? "checkmark.circle.fill" : (isCurrent ? "arrow.triangle.2.circlepath.circle.fill" : "circle"))
        let bgOpacity = isCurrent ? 0.16 : (isDone ? 0.10 : 0.05)

        return HStack(spacing: 4) {
            Image(systemName: iconName)
                .font(.caption)
                .foregroundStyle(pillColor)
            Text(stage.title)
                .font(.caption.weight(isCurrent ? .bold : .medium))
                .foregroundStyle(isCurrent || isDone || isFailedHere ? pillColor : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(pillColor.opacity(bgOpacity))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        .help(stage.title)
    }

    private func targetScreenHintStrip(_ text: String, accent: Color) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "laptopcomputer")
                .font(.caption)
                .foregroundStyle(accent)
                .padding(.top, 1)
            Text("Target Mac Screen Right Now: ")
                .font(.caption.bold())
                .foregroundStyle(.primary)
            + Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(accent.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
    }

    private func waitCoachStrip(_ coach: OperationHeroGuidanceBanner) -> some View {
        OperationWaitCoachBannerView(coach: coach, accentColor: item.accentColor)
    }
}

/// Strictly isolated 1-second timer leaf view so only elapsed/ETA text re-renders per tick
/// instead of re-evaluating the entire progress hero card hierarchy.
private struct OperationElapsedETALeaf: View {
    let startedAt: Date?
    let completedAt: Date?
    let progress: Double
    let isRunning: Bool
    let accentColor: Color
    let throughputText: String?
    let fixedNow: Date?

    var body: some View {
        if let fixedNow {
            metricsRow(now: fixedNow)
        } else if isRunning {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                metricsRow(now: context.date)
            }
        } else {
            metricsRow(now: completedAt ?? Date())
        }
    }

    private func metricsRow(now: Date) -> some View {
        HStack(spacing: 6) {
            if let elapsed = OperationStageMapper.formatElapsed(
                startedAt: startedAt,
                completedAt: isRunning ? nil : completedAt,
                now: now
            ) {
                Text("Elapsed: \(elapsed)")
            }
            if let eta = OperationStageMapper.formatETA(
                startedAt: startedAt,
                progress: progress,
                isRunning: isRunning,
                now: now
            ) {
                Text("• \(eta)")
                    .foregroundStyle(accentColor)
            }
            if isRunning, let speed = throughputText, !speed.isEmpty {
                Text("• \(speed)")
                    .foregroundStyle(.teal)
                    .fontWeight(.semibold)
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

/// Coarse-interval leaf view for the Apple Silicon wait-time coach (thresholds at 12m and 20m).
private struct MSeriesWaitCoachLeaf: View {
    let startedAt: Date?
    let isRunning: Bool
    let isDryRun: Bool
    let fixedNow: Date?
    let accentColor: Color

    var body: some View {
        if let fixedNow {
            if let coach = OperationStageMapper.mSeriesWaitCoach(
                startedAt: startedAt,
                isRunning: isRunning,
                isDryRun: isDryRun,
                now: fixedNow
            ) {
                OperationWaitCoachBannerView(coach: coach, accentColor: accentColor)
            }
        } else {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                if let coach = OperationStageMapper.mSeriesWaitCoach(
                    startedAt: startedAt,
                    isRunning: isRunning,
                    isDryRun: isDryRun,
                    now: context.date
                ) {
                    OperationWaitCoachBannerView(coach: coach, accentColor: accentColor)
                }
            }
        }
    }
}

private struct OperationWaitCoachBannerView: View {
    let coach: OperationHeroGuidanceBanner
    let accentColor: Color

    var body: some View {
        let tint: Color = {
            switch coach.severity {
            case .info: return accentColor
            case .amber: return .orange
            case .warning: return .red
            }
        }()
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: coach.icon)
                .font(.caption)
                .foregroundStyle(tint)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(coach.title)
                    .font(.caption.bold())
                    .foregroundStyle(tint)
                Text(coach.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(tint.opacity(coach.severity == .warning ? 0.14 : 0.08))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                .stroke(tint.opacity(coach.severity == .info ? 0.15 : 0.35), lineWidth: 1)
        )
    }
}

// MARK: - Pure Testable Stage & Time Mapping Across All App Operations

nonisolated enum OperationStageMapper {
    // 1. Intel Target Disk Mode
    static let tdmRestoreStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Erase SSD"),
        .init(id: 1, title: "2. Restore macOS"),
        .init(id: 2, title: "3. Preboot & Boot"),
        .init(id: 3, title: "4. Finalize & Eject")
    ]

    static let tdmSysprepStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Verify Volume"),
        .init(id: 1, title: "2. Clean User Data"),
        .init(id: 2, title: "3. Reset OOBE"),
        .init(id: 3, title: "4. Finalize & Eject")
    ]

    static let tdmRepairBootStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Verify APFS"),
        .init(id: 1, title: "2. Rebuild Preboot"),
        .init(id: 2, title: "3. Bless System"),
        .init(id: 3, title: "4. Finalize & Eject")
    ]

    static let tdmAddUserStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Validate Drive"),
        .init(id: 1, title: "2. UID & Checks"),
        .init(id: 2, title: "3. Account DB"),
        .init(id: 3, title: "4. Home & Login"),
        .init(id: 4, title: "5. Verify & Ready")
    ]

    // 2. Apple Silicon (M-Series)
    static let mSeriesDFURestoreStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. IPSW & DFU Boot"),
        .init(id: 1, title: "2. Stream macOS"),
        .init(id: 2, title: "3. Cryptex & Preboot"),
        .init(id: 3, title: "4. RecoveryOS & Seal"),
        .init(id: 4, title: "5. Boot to 'Hello'")
    ]

    static let mSeriesDFUReviveStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. IPSW & TSS"),
        .init(id: 1, title: "2. DFU Bootloader"),
        .init(id: 2, title: "3. Repair Firmware"),
        .init(id: 3, title: "4. Reboot & Verify")
    ]

    static let mSeriesOOBEStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Pre-Flight"),
        .init(id: 1, title: "2. Clean User Data"),
        .init(id: 2, title: "3. Reset OOBE"),
        .init(id: 3, title: "4. Ready ('Hello')")
    ]

    static let ipswDownloadStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Connect Apple CDN"),
        .init(id: 1, title: "2. Download IPSW"),
        .init(id: 2, title: "3. Verify SHA-1"),
        .init(id: 3, title: "4. Ready to Flash")
    ]

    static let bridgeOSDownloadStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Connect Apple CDN"),
        .init(id: 1, title: "2. Download BridgeOS"),
        .init(id: 2, title: "3. Verify Manifest"),
        .init(id: 3, title: "4. Ready to Flash")
    ]

    // 3. Intel T2 DFU (BridgeOS)
    static let intelT2DFURestoreStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. TSS & DFU Boot"),
        .init(id: 1, title: "2. Boot RestoreOS"),
        .init(id: 2, title: "3. Flash BridgeOS"),
        .init(id: 3, title: "4. Verify & Complete")
    ]

    static let intelT2DFUReviveStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. TSS & DFU Boot"),
        .init(id: 1, title: "2. Boot RestoreOS"),
        .init(id: 2, title: "3. Repair BridgeOS"),
        .init(id: 3, title: "4. Verify & Complete")
    ]

    // 4. Backup & Images
    static let backupCaptureStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Inspect Volume"),
        .init(id: 1, title: "2. Capture Image"),
        .init(id: 2, title: "3. OOBE / ASR Scan"),
        .init(id: 3, title: "4. Verify & Save")
    ]

    static let masterDownloadStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Connect Source"),
        .init(id: 1, title: "2. Download DMG"),
        .init(id: 2, title: "3. Verify Checksum"),
        .init(id: 3, title: "4. Ready in Library")
    ]

    static let installerBuilderStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Erase Target"),
        .init(id: 1, title: "2. Write Installer"),
        .init(id: 2, title: "3. Bless Bootable"),
        .init(id: 3, title: "4. Complete")
    ]

    // 5. Library Sync & Master Drive Builder
    static let syncStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Scan Changes"),
        .init(id: 1, title: "2. Copy Files"),
        .init(id: 2, title: "3. Verify Data"),
        .init(id: 3, title: "4. Sync Complete")
    ]

    static let masterDriveStages: [OperationStagePillDescriptor] = [
        .init(id: 0, title: "1. Partition Drive"),
        .init(id: 1, title: "2. Copy Tools & DMGs"),
        .init(id: 2, title: "3. Build Installers"),
        .init(id: 3, title: "4. Drive Ready")
    ]

    // MARK: - Stage Index Classifiers

    static func tdmStages(forTitle title: String) -> [OperationStagePillDescriptor] {
        let lower = title.lowercased()
        if lower.contains("add local") || lower.contains("add user") {
            return tdmAddUserStages
        }
        if lower.contains("sysprep") || lower.contains("clean user") {
            return tdmSysprepStages
        }
        if lower.contains("repair") && lower.contains("boot") {
            return tdmRepairBootStages
        }
        return tdmRestoreStages
    }

    static func tdmStageIndex(
        title: String,
        step: String,
        progress: Double,
        isRunning: Bool,
        didFail: Bool
    ) -> Int {
        let lowerTitle = title.lowercased()
        if !isRunning && !didFail {
            return (lowerTitle.contains("add local") || lowerTitle.contains("add user")) ? 5 : 4
        }
        let lower = step.lowercased()

        if lowerTitle.contains("add local") || lowerTitle.contains("add user") {
            if !isRunning && !didFail { return 5 }
            if lower.contains("verify") || lower.contains("eject") || lower.contains("ready") || progress >= 0.90 { return 4 }
            if lower.contains("home") || lower.contains("preboot") || lower.contains("setup") || progress >= 0.70 { return 3 }
            if lower.contains("dslocal") || lower.contains("group") || lower.contains("provision") || progress >= 0.42 { return 2 }
            if lower.contains("uid") || lower.contains("account") || lower.contains("scan") || progress >= 0.22 { return 1 }
            return 0
        }

        if lowerTitle.contains("sysprep") || lowerTitle.contains("clean user") {
            if lower.contains("eject") || lower.contains("complete") || progress >= 0.90 { return 3 }
            if lower.contains("oobe") || lower.contains("setup") || lower.contains("hello") || progress >= 0.65 { return 2 }
            if lower.contains("clean") || lower.contains("remov") || lower.contains("user") || progress >= 0.25 { return 1 }
            return 0
        }

        if lowerTitle.contains("repair") && lowerTitle.contains("boot") {
            if lower.contains("eject") || lower.contains("complete") || progress >= 0.90 { return 3 }
            if lower.contains("bless") || lower.contains("apfs.efi") || progress >= 0.65 { return 2 }
            if lower.contains("preboot") || lower.contains("rebuild") || progress >= 0.30 { return 1 }
            return 0
        }

        if lower.contains("[4/4]") || lower.contains("eject") || lower.contains("finaliz") || lower.contains("completed") || progress >= 0.92 {
            return 3
        }
        if lower.contains("[3/4]") || lower.contains("preboot") || lower.contains("boot check") || lower.contains("apfs.efi") || lower.contains("bless") || progress >= 0.80 {
            return 2
        }
        if lower.contains("[2/4]") || lower.contains("asr") || lower.contains("restor") || lower.contains("block copy") || lower.contains("replicat") || progress >= 0.16 {
            return 1
        }
        return 0
    }

    static func mSeriesDFUStages(operation: AppleSiliconOperationKind) -> [OperationStagePillDescriptor] {
        operation == .dfuRestore ? mSeriesDFURestoreStages : mSeriesDFUReviveStages
    }

    static func mSeriesDFUStageIndex(
        operation: AppleSiliconOperationKind,
        step: String,
        progress: Double,
        isRunning: Bool,
        didFail: Bool
    ) -> Int {
        if operation == .dfuRevive {
            if !isRunning && !didFail { return 4 }
            let lower = step.lowercased()
            if lower.contains("reboot") || lower.contains("verif") || lower.contains("complete") || progress >= 0.85 { return 3 }
            if lower.contains("reviv") || lower.contains("repair") || lower.contains("flash") || lower.contains("install") || progress >= 0.40 { return 2 }
            if lower.contains("dfu") || lower.contains("bootloader") || lower.contains("ibec") || progress >= 0.12 { return 1 }
            return 0
        }

        if !isRunning && !didFail { return 5 }
        let lower = step.lowercased()
        if lower.contains("hello") || lower.contains("unmount") || lower.contains("completed") || progress >= 0.99 {
            return 4
        }
        if lower.contains("recoveryos") || lower.contains("seal") || lower.contains("snapshot") || lower.contains("attest") || progress >= 0.91 {
            return 3
        }
        if lower.contains("cryptex") || lower.contains("preboot") || lower.contains("boot polic") || lower.contains("bless") || lower.contains("kernel cache") || lower.contains("fixup") || progress >= 0.65 {
            return 2
        }
        if lower.contains("asr") || lower.contains("stream") || lower.contains("restoreos") || lower.contains("verifying restored") || progress >= 0.22 {
            return 1
        }
        return 0
    }

    static func mSeriesOOBEStageIndex(step: String, progress: Double, isRunning: Bool, didFail: Bool) -> Int {
        if !isRunning && !didFail { return 4 }
        let lower = step.lowercased()
        if lower.contains("hello") || lower.contains("complete") || lower.contains("ready") || progress >= 0.92 { return 3 }
        if lower.contains("oobe") || lower.contains("setup") || lower.contains("applesetupdone") || progress >= 0.65 { return 2 }
        if lower.contains("clean") || lower.contains("user") || lower.contains("remov") || progress >= 0.25 { return 1 }
        return 0
    }

    static func ipswDownloadStageIndex(step: String, progress: Double, isRunning: Bool, didFail: Bool) -> Int {
        if !isRunning && !didFail { return 4 }
        let lower = step.lowercased()
        if lower.contains("ready") || lower.contains("complete") || progress >= 0.99 { return 3 }
        if lower.contains("sha") || lower.contains("verif") || lower.contains("manifest") || lower.contains("finaliz") || progress >= 0.92 { return 2 }
        if lower.contains("download") || progress >= 0.05 { return 1 }
        return 0
    }

    static func intelT2DFUStages(operation: IntelT2OperationKind) -> [OperationStagePillDescriptor] {
        operation == .dfuRestore ? intelT2DFURestoreStages : intelT2DFUReviveStages
    }

    static func intelT2DFUStageIndex(
        operation: IntelT2OperationKind,
        step: String,
        progress: Double,
        isRunning: Bool,
        didFail: Bool
    ) -> Int {
        if !isRunning && !didFail { return 4 }
        let lower = step.lowercased()
        if lower.contains("verif") || lower.contains("complete") || lower.contains("bless") || lower.contains("unmount") || lower.contains("succeeded") || progress >= 0.85 {
            return 3
        }
        if lower.contains("flash") || lower.contains("bridgeos") || lower.contains("nand") || lower.contains("partition") || lower.contains("install") || lower.contains("system") || progress >= 0.35 {
            return 2
        }
        if lower.contains("recovery") || lower.contains("restoreos") || lower.contains("sep") || progress >= 0.20 {
            return 1
        }
        return 0
    }

    static func backupAndImagesStages(forTitle title: String, category: JobCategory) -> [OperationStagePillDescriptor] {
        if category == .backup { return backupCaptureStages }
        if category == .download { return masterDownloadStages }
        let lower = title.lowercased()
        if lower.contains("master") && lower.contains("drive") {
            return masterDriveStages
        }
        return installerBuilderStages
    }

    static func backupAndImagesStageIndex(
        title: String,
        category: JobCategory,
        step: String,
        progress: Double,
        isRunning: Bool,
        didFail: Bool
    ) -> Int {
        if !isRunning && !didFail { return 4 }
        let lower = step.lowercased()

        switch category {
        case .backup:
            if lower.contains("verif") || lower.contains("complete") || lower.contains("saved") || progress >= 0.90 { return 3 }
            if lower.contains("oobe") || lower.contains("asr") || lower.contains("scan") || lower.contains("clean") || progress >= 0.72 { return 2 }
            if lower.contains("creat") || lower.contains("captur") || lower.contains("copy") || lower.contains("hdiutil") || progress >= 0.15 { return 1 }
            return 0

        case .download:
            if lower.contains("ready") || lower.contains("complete") || progress >= 0.99 { return 3 }
            if lower.contains("checksum") || lower.contains("sha") || lower.contains("verif") || lower.contains("finaliz") || progress >= 0.90 { return 2 }
            if lower.contains("download") || progress >= 0.05 { return 1 }
            return 0

        case .tdmRestore, .maintenance:
            let lowerTitle = title.lowercased()
            if lowerTitle.contains("master") && lowerTitle.contains("drive") {
                return masterDriveStageIndex(step: step, progress: progress, isRunning: isRunning, didFail: didFail)
            }
            if lower.contains("complete") || lower.contains("done") || progress >= 0.95 { return 3 }
            if lower.contains("bless") || lower.contains("bootable") || lower.contains("finaliz") || progress >= 0.80 { return 2 }
            if lower.contains("copy") || lower.contains("install") || lower.contains("createinstallmedia") || lower.contains("writ") || progress >= 0.20 { return 1 }
            return 0
        }
    }

    static func syncStageIndex(fraction: Double, isRunning: Bool, didFail: Bool) -> Int {
        if !isRunning && !didFail { return 4 }
        if fraction >= 0.99 { return 3 }
        if fraction >= 0.90 { return 2 }
        if fraction >= 0.05 { return 1 }
        return 0
    }

    static func masterDriveStageIndex(step: String, progress: Double, isRunning: Bool, didFail: Bool) -> Int {
        if !isRunning && !didFail { return 4 }
        let lower = step.lowercased()
        if lower.contains("ready") || lower.contains("complete") || progress >= 0.96 { return 3 }
        if lower.contains("installer") || lower.contains("createinstallmedia") || progress >= 0.65 { return 2 }
        if lower.contains("copy") || lower.contains("sync") || lower.contains("tool") || lower.contains("dmg") || progress >= 0.20 { return 1 }
        return 0
    }

    // MARK: - Elapsed & ETA Formatting

    static func formatElapsed(startedAt: Date?, completedAt: Date?, now: Date) -> String? {
        guard let startedAt else { return nil }
        let end = completedAt ?? now
        let secs = max(0, Int(end.timeIntervalSince(startedAt)))
        let h = secs / 3600
        let m = (secs % 3600) / 60
        let s = secs % 60
        if h > 0 {
            return "\(h)h \(m)m \(s)s"
        }
        if m > 0 {
            return "\(m)m \(s)s"
        }
        return "\(s)s"
    }

    static func formatETA(startedAt: Date?, progress: Double, isRunning: Bool, now: Date) -> String? {
        guard isRunning, let startedAt, progress >= 0.04, progress < 0.99 else { return nil }
        let elapsed = now.timeIntervalSince(startedAt)
        guard elapsed >= 4 else { return nil }
        let remaining = max(0, Int((elapsed / progress) - elapsed))
        if remaining >= 3600 {
            return "\(remaining / 3600)h \((remaining % 3600) / 60)m left"
        }
        if remaining >= 60 {
            return "\(remaining / 60)m \(remaining % 60)s left"
        }
        return "\(remaining)s left"
    }

    // MARK: - First-Time User DFU Screen Hints & Smart Wait-Time Coach

    static func mSeriesTargetScreenHint(
        operation: AppleSiliconOperationKind,
        stageIndex: Int,
        isRunning: Bool,
        didFail: Bool
    ) -> String {
        if !isRunning && !didFail {
            return operation == .dfuRestore
                ? "Target Mac is booting into the clean 'Hello' Setup Assistant. Safe to unplug USB-C once 'Hello' appears."
                : "DFU Revive complete — Target Mac is booting normally with user data preserved."
        }
        if didFail {
            return "Check the target Mac screen: if 'Hello' is already visible, the restore succeeded; if you see a '!' Recovery icon, use 'Put Mac into DFU (1-Click)' and retry."
        }
        if operation == .dfuRevive {
            switch stageIndex {
            case 0, 1:
                return "Target Mac screen is completely BLACK — normal in DFU mode while uploading bootloader."
            case 2:
                return "Target Mac screen wakes up with an Apple logo & progress bar while repairing firmware — do NOT unplug USB-C."
            default:
                return "Target Mac is restarting into macOS with user data preserved."
            }
        }
        switch stageIndex {
        case 0:
            return "Target Mac screen is completely BLACK — normal in DFU mode while authenticating with Apple TSS & sending bootloader."
        case 1:
            return "Target Mac wakes up showing an Apple logo & progress bar while streaming macOS over USB-C — do NOT unplug."
        case 2:
            return "Target Mac shows an Apple logo & progress bar while installing Cryptex1 & Preboot — screen may appear steady for several minutes."
        case 3:
            return "Target Mac populates RecoveryOS, seals macOS (SSV), and restarts 1–2 times automatically — do NOT unplug or press keys!"
        default:
            return "Target Mac is finishing boot into the clean 'Hello' Setup Assistant — wait for 100% before unplugging."
        }
    }

    static func intelT2TargetScreenHint(
        operation: IntelT2OperationKind,
        stageIndex: Int,
        isRunning: Bool,
        didFail: Bool
    ) -> String {
        if !isRunning && !didFail {
            return operation == .dfuRestore
                ? "BridgeOS complete — T2 screen stays dark (SSD wiped). Hold 'T' at power-on to enter Target Disk Mode and install macOS."
                : "BridgeOS revive complete — T2 firmware repaired; Mac can now power on normally."
        }
        if didFail {
            return "Check if the T2 Mac exited DFU or needs a fresh USB-C DFU cycle (Left-Front Thunderbolt port on Intel T2 laptops)."
        }
        switch stageIndex {
        case 0:
            return "Target T2 Mac screen is completely BLACK — normal in DFU mode while requesting Apple TSS signature."
        case 1:
            return "Target T2 Mac boots RestoreOS (Apple logo may flash briefly) — keep USB-C cable steady."
        case 2:
            return "Flashing BridgeOS firmware onto the T2 chip (~2–5 min) — do NOT unplug USB-C."
        default:
            return "Verifying BridgeOS & finalizing T2 Security Chip — screen will go black when ready."
        }
    }

    static func mSeriesWaitCoach(
        startedAt: Date?,
        isRunning: Bool,
        isDryRun: Bool,
        now: Date
    ) -> OperationHeroGuidanceBanner? {
        guard isRunning, !isDryRun, let startedAt else { return nil }
        let elapsedMin = max(0, now.timeIntervalSince(startedAt) / 60.0)
        if elapsedMin < 12.0 {
            return OperationHeroGuidanceBanner(
                icon: "clock.badge.checkmark",
                title: "Working Normally (~10–15 min typical)",
                message: "M-Series DFU Restore streams ~15 GB over USB-C and seals macOS on internal NAND. You can step away — macOS will chime & notify you when done.",
                severity: .info
            )
        } else if elapsedMin < 20.0 {
            return OperationHeroGuidanceBanner(
                icon: "hourglass",
                title: "Extended Wait (12–20 min) — Still Normal",
                message: "Larger IPSWs or slower USB-C cables can take 15–18 min. If the Apple progress bar on the target Mac is still moving, keep waiting. If 'Hello' is ALREADY on screen, the restore succeeded!",
                severity: .amber
            )
        } else {
            return OperationHeroGuidanceBanner(
                icon: "exclamationmark.triangle.fill",
                title: "Over 20 Min Elapsed — Quick 3-Point Target Check",
                message: "1) Already on 'Hello' screen? Restore succeeded (Apple cfgutil post-flash hang) — safe to Cancel. 2) Apple progress bar still moving? Keep waiting. 3) Stuck black or on '!' Recovery? Cancel and use 1-Click VDM Force DFU to retry.",
                severity: .warning
            )
        }
    }
}
