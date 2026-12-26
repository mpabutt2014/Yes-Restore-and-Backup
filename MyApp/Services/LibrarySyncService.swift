//
//  LibrarySyncService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Darwin
import Foundation
import os

nonisolated struct LibrarySyncService: Sendable {
    static let defaultHostReserveBytes: Int64 = 25 * 1_073_741_824  // 25 GB Host boot SSD safety reserve
    static let defaultDriveReserveBytes: Int64 = 5 * 1_073_741_824  // 5 GB External drive safety reserve

    static var defaultHostWorkspacePath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("YesRestoreBackup", isDirectory: true)
            .path
    }

    // MARK: - Host Mac Workspace Inspection & Setup

    nonisolated func inspectHostWorkspace(at path: String) async -> HostWorkspaceStatus {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let rootURL = URL(fileURLWithPath: path, isDirectory: true)
            let imgsDir = rootURL.appendingPathComponent("imgs", isDirectory: true)
            let ipswDir = rootURL.appendingPathComponent("ipsw", isDirectory: true)
            let instDir = rootURL.appendingPathComponent("installers", isDirectory: true)
            let logsDir = rootURL.appendingPathComponent("logs", isDirectory: true)

            let isInit = fm.fileExists(atPath: imgsDir.path)
                && fm.fileExists(atPath: ipswDir.path)
                && fm.fileExists(atPath: logsDir.path)

            let dmgCount = Self.countFiles(in: imgsDir, matchingExtensions: ["dmg"])
            let ipswCount = Self.countFiles(in: ipswDir, matchingExtensions: ["ipsw"])
                + Self.countFiles(in: ipswDir.appendingPathComponent("intel-t2", isDirectory: true), matchingExtensions: ["ipsw"])
            let instCount = Self.countFiles(in: instDir, matchingExtensions: ["app", "pkg", "dmg"])

            let probeURL = fm.fileExists(atPath: rootURL.path)
                ? rootURL
                : rootURL.deletingLastPathComponent()
            let (avail, total) = Self.realUnallocatedSpace(at: probeURL)

            let appsBundlePath = "/Applications/Yes Restore & Backup.app"
            let inApps = fm.fileExists(atPath: appsBundlePath)
            let runningFromApps = Bundle.main.bundleURL.standardizedFileURL.path == appsBundlePath

            return HostWorkspaceStatus(
                path: path,
                isInitialized: isInit,
                isAppInApplications: inApps,
                runningFromApplications: runningFromApps,
                dmgCount: dmgCount,
                ipswCount: ipswCount,
                installerCount: instCount,
                availableBytes: avail,
                totalBytes: total
            )
        }.value
    }

    nonisolated func setupHostWorkspace(at path: String, installToApplications: Bool) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let rootURL = URL(fileURLWithPath: path, isDirectory: true)
            for sub in ["imgs", "ipsw", "ipsw/intel-t2", "installers", "logs/jobs"] {
                try fm.createDirectory(at: rootURL.appendingPathComponent(sub, isDirectory: true), withIntermediateDirectories: true)
            }

            var notes: [String] = []
            let appsDest = URL(fileURLWithPath: "/Applications/Yes Restore & Backup.app", isDirectory: true)
            let sourceBundle = Bundle.main.bundleURL
            if installToApplications,
               sourceBundle.pathExtension == "app",
               sourceBundle.standardizedFileURL != appsDest.standardizedFileURL {
                let staged = URL(fileURLWithPath: "/Applications/.Yes Restore & Backup.app.staging-\(UUID().uuidString)", isDirectory: true)
                defer {
                    if fm.fileExists(atPath: staged.path) {
                        try? fm.removeItem(at: staged)
                    }
                }
                do {
                    try fm.copyItem(at: sourceBundle, to: staged)
                    try AuditAndSyncService.replaceOrMoveItem(at: appsDest, with: staged, using: fm)
                    // Preserve macOS codesign seal when the copied bundle is signed.
                    let signCheck = Process()
                    signCheck.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                    signCheck.arguments = ["-d", appsDest.path]
                    signCheck.standardOutput = FileHandle.nullDevice
                    signCheck.standardError = FileHandle.nullDevice
                    let isSigned = (try? { try signCheck.run(); signCheck.waitUntilExit(); return signCheck.terminationStatus == 0 }()) ?? false
                    if !isSigned {
                        let resDir = appsDest.appendingPathComponent("Contents/Resources", isDirectory: true)
                        for bin in ["macdeploy.sh", "recovery_restore.sh", "sysprep.sh", "yes-vdm-helper", "yes-apfs-efi-embed"] {
                            let u = resDir.appendingPathComponent(bin)
                            if fm.fileExists(atPath: u.path) {
                                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
                            }
                        }
                    }
                    notes.append("Installed app to /Applications/Yes Restore & Backup.app")
                } catch {
                    notes.append("Skipped /Applications copy (\(error.localizedDescription))")
                }
            }

            // Write convenient local Host Terminal launcher pointing to /Applications or current bundle
            let launcherURL = rootURL.appendingPathComponent("macdeploy")
            let targetBundlePath = fm.fileExists(atPath: appsDest.path) ? appsDest.path : sourceBundle.path
            let launcher = """
            #!/bin/bash
            # Yes Restore & Backup — Host Mac CLI Launcher
            # Developed by Muhammad Muzammal Ashraf
            RES_DIR="\(targetBundlePath)/Contents/Resources"
            if [ -x /bin/zsh ] && [ -f "$RES_DIR/macdeploy.sh" ]; then
                exec /bin/zsh -f "$RES_DIR/macdeploy.sh" "$@"
            else
                echo "ERROR: Engine scripts not found in $RES_DIR" >&2
                exit 1
            fi
            """
            try launcher.write(to: launcherURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherURL.path)

            notes.insert("Host Mac Workspace ready at \(rootURL.path)", at: 0)
            return notes.joined(separator: " • ")
        }.value
    }

    // MARK: - Smart External Volume Discovery

    nonisolated static func hasExistingWorkspace(at path: String) -> Bool {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: path, isDirectory: true)
        guard fm.fileExists(atPath: root.path) else { return false }
        return fm.fileExists(atPath: root.appendingPathComponent("macdeploy").path)
            || fm.fileExists(atPath: root.appendingPathComponent("imgs").path)
            || fm.fileExists(atPath: root.appendingPathComponent("ipsw").path)
            || fm.fileExists(atPath: root.appendingPathComponent("Yes Restore & Backup.app").path)
    }

    nonisolated func listMountedExternalVolumes() async -> [MountedExternalVolumeOption] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard let urls = fm.mountedVolumeURLs(
                includingResourceValuesForKeys: [
                    .volumeNameKey,
                    .volumeIsInternalKey,
                    .volumeIsReadOnlyKey,
                    .volumeIsBrowsableKey,
                    .volumeAvailableCapacityKey,
                    .volumeTotalCapacityKey
                ],
                options: [.skipHiddenVolumes]
            ) else {
                return []
            }

            var results: [MountedExternalVolumeOption] = []
            for url in urls {
                let p = url.standardizedFileURL.path
                if p == "/" || !p.hasPrefix("/Volumes/") { continue }
                let vals = try? url.resourceValues(forKeys: [
                    .volumeNameKey,
                    .volumeIsInternalKey,
                    .volumeIsReadOnlyKey,
                    .volumeAvailableCapacityKey,
                    .volumeTotalCapacityKey
                ])
                if vals?.volumeIsInternal == true { continue }
                if vals?.volumeIsReadOnly == true { continue }

                let name = vals?.volumeName ?? url.lastPathComponent
                let (avail, total) = Self.realUnallocatedSpace(at: url)
                let hasWS = Self.hasExistingWorkspace(at: p)
                let dmgCount = Self.countFiles(in: url.appendingPathComponent("imgs", isDirectory: true), matchingExtensions: ["dmg"])
                let ipswCount = Self.countFiles(in: url.appendingPathComponent("ipsw", isDirectory: true), matchingExtensions: ["ipsw"])
                    + Self.countFiles(in: url.appendingPathComponent("ipsw/intel-t2", isDirectory: true), matchingExtensions: ["ipsw"])

                results.append(
                    MountedExternalVolumeOption(
                        name: name,
                        path: p,
                        availableBytes: avail,
                        totalBytes: total,
                        hasExistingWorkspace: hasWS,
                        existingDMGCount: dmgCount,
                        existingIPSWCount: ipswCount
                    )
                )
            }
            return results.sorted { lhs, rhs in
                if lhs.hasExistingWorkspace != rhs.hasExistingWorkspace {
                    return lhs.hasExistingWorkspace
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }.value
    }

    // MARK: - Two-Way Sync Plan Builder (Zero Blind Spots)

    nonisolated func buildSyncPlan(
        hostPath: String,
        drivePath: String,
        direction: SyncDirection,
        categories: Set<SyncCategory>,
        hostReserveBytes: Int64 = LibrarySyncService.defaultHostReserveBytes,
        driveReserveBytes: Int64 = LibrarySyncService.defaultDriveReserveBytes
    ) async -> SyncPlan {
        await Task.detached(priority: .userInitiated) {
            let hostURL = URL(fileURLWithPath: hostPath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            let driveURL = URL(fileURLWithPath: drivePath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()

            let (hostAvail, _) = Self.realUnallocatedSpace(at: hostURL)
            let (driveAvail, _) = Self.realUnallocatedSpace(at: driveURL)

            // Hard self-sync / parent-child overlap protection
            let hp = hostURL.path
            let dp = driveURL.path
            var blockedReason: String?
            if hp == dp {
                blockedReason = "Host Mac Workspace and External Drive point to the exact same path (\(hp)). Choose a different External Drive."
            } else if dp.hasPrefix(hp + "/") || hp.hasPrefix(dp + "/") {
                blockedReason = "Host Mac Workspace and External Drive overlap (one folder is inside the other)."
            } else if dp == "/" {
                blockedReason = "External Drive cannot be the root boot volume (/)."
            } else if !FileManager.default.fileExists(atPath: driveURL.path) {
                blockedReason = "External Drive path is not mounted: \(drivePath)"
            }

            if let blockedReason {
                return SyncPlan(
                    hostPath: hp,
                    drivePath: dp,
                    direction: direction,
                    items: [],
                    hostAvailableBytes: hostAvail,
                    driveAvailableBytes: driveAvail,
                    hostReserveBytes: hostReserveBytes,
                    driveReserveBytes: driveReserveBytes,
                    selfSyncBlockedReason: blockedReason
                )
            }

            var planItems: [SyncPlanItem] = []

            for cat in SyncCategory.allCases where categories.contains(cat) {
                let sub = cat.subfolderName
                let hostSub = hostURL.appendingPathComponent(sub, isDirectory: true)
                let driveSub = driveURL.appendingPathComponent(sub, isDirectory: true)

                let hostMap = Self.scanCategoryEntries(in: hostSub, category: cat)
                let driveMap = Self.scanCategoryEntries(in: driveSub, category: cat)
                let allNames = Set(hostMap.keys).union(driveMap.keys).sorted {
                    $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
                }

                for name in allNames {
                    let hEntry = hostMap[name]
                    let dEntry = driveMap[name]
                    let relPath = "\(sub)/\(name)"
                    let companionJSON: String? = (cat == .intelDMGs && name.lowercased().hasSuffix(".dmg"))
                        ? "\(sub)/\(String(name.dropLast(4))).json"
                        : nil

                    if let h = hEntry, dEntry == nil {
                        guard direction == .twoWay || direction == .hostToDrive else { continue }
                        planItems.append(
                            SyncPlanItem(
                                id: relPath,
                                category: cat,
                                fileName: name,
                                relativePath: relPath,
                                isDirectory: h.isDirectory,
                                action: .copyHostToDrive,
                                hostURL: h.url,
                                driveURL: driveSub.appendingPathComponent(name),
                                hostSizeBytes: h.sizeBytes,
                                driveSizeBytes: 0,
                                hostModified: h.modifiedDate,
                                driveModified: nil,
                                companionJSONRelativePath: companionJSON,
                                isSelected: true,
                                conflictChoice: .keepHost
                            )
                        )
                    } else if let d = dEntry, hEntry == nil {
                        guard direction == .twoWay || direction == .driveToHost else { continue }
                        planItems.append(
                            SyncPlanItem(
                                id: relPath,
                                category: cat,
                                fileName: name,
                                relativePath: relPath,
                                isDirectory: d.isDirectory,
                                action: .copyDriveToHost,
                                hostURL: hostSub.appendingPathComponent(name),
                                driveURL: d.url,
                                hostSizeBytes: 0,
                                driveSizeBytes: d.sizeBytes,
                                hostModified: nil,
                                driveModified: d.modifiedDate,
                                companionJSONRelativePath: companionJSON,
                                isSelected: true,
                                conflictChoice: .keepDrive
                            )
                        )
                    } else if let h = hEntry, let d = dEntry {
                        let identical = Self.entriesAreEquivalent(host: h, drive: d, category: cat)
                        if identical {
                            planItems.append(
                                SyncPlanItem(
                                    id: relPath,
                                    category: cat,
                                    fileName: name,
                                    relativePath: relPath,
                                    isDirectory: h.isDirectory,
                                    action: .alreadyInSync,
                                    hostURL: h.url,
                                    driveURL: d.url,
                                    hostSizeBytes: h.sizeBytes,
                                    driveSizeBytes: d.sizeBytes,
                                    hostModified: h.modifiedDate,
                                    driveModified: d.modifiedDate,
                                    companionJSONRelativePath: companionJSON,
                                    isSelected: false,
                                    conflictChoice: .skip
                                )
                            )
                        } else {
                            let defaultChoice: ConflictResolutionChoice
                            switch direction {
                            case .twoWay: defaultChoice = .keepNewer
                            case .hostToDrive: defaultChoice = .keepHost
                            case .driveToHost: defaultChoice = .keepDrive
                            }
                            planItems.append(
                                SyncPlanItem(
                                    id: relPath,
                                    category: cat,
                                    fileName: name,
                                    relativePath: relPath,
                                    isDirectory: h.isDirectory,
                                    action: .conflict,
                                    hostURL: h.url,
                                    driveURL: d.url,
                                    hostSizeBytes: h.sizeBytes,
                                    driveSizeBytes: d.sizeBytes,
                                    hostModified: h.modifiedDate,
                                    driveModified: d.modifiedDate,
                                    companionJSONRelativePath: companionJSON,
                                    isSelected: true,
                                    conflictChoice: defaultChoice
                                )
                            )
                        }
                    }
                }
            }

            return SyncPlan(
                hostPath: hp,
                drivePath: dp,
                direction: direction,
                items: planItems,
                hostAvailableBytes: hostAvail,
                driveAvailableBytes: driveAvail,
                hostReserveBytes: hostReserveBytes,
                driveReserveBytes: driveReserveBytes,
                selfSyncBlockedReason: nil
            )
        }.value
    }

    // MARK: - Atomic Chunked Two-Way Sync Executor

    nonisolated func executeSyncPlan(
        _ plan: SyncPlan,
        mergeAuditCSV: Bool,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (SyncProgressUpdate) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async -> SyncExecutionReport {
        await Task.detached(priority: .userInitiated) {
            guard plan.canExecute else {
                let reason = plan.selfSyncBlockedReason ?? "Insufficient free disk space for selected sync plan."
                onLog("[SYNC ERROR] \(reason)")
                return SyncExecutionReport(
                    copiedToDriveCount: 0,
                    copiedToHostCount: 0,
                    bytesTransferred: 0,
                    mergedAuditRows: 0,
                    skippedCount: plan.items.count,
                    errors: [reason],
                    wasCancelled: false
                )
            }

            let fm = FileManager.default
            let hostRoot = URL(fileURLWithPath: plan.hostPath, isDirectory: true)
            let driveRoot = URL(fileURLWithPath: plan.drivePath, isDirectory: true)

            // Build concrete ordered transfer operations (strictly additive — NEVER deletes!)
            struct TransferOp {
                let sourceURL: URL
                let destURL: URL
                let isDirectory: Bool
                let sizeBytes: Int64
                let toDrive: Bool
                let displayName: String
                let companionSourceURL: URL?
                let companionDestURL: URL?
            }

            var ops: [TransferOp] = []
            var skippedCount = 0

            for item in plan.items {
                guard item.isSelected else {
                    skippedCount += 1
                    continue
                }
                let compSrcH = item.companionJSONRelativePath.map { hostRoot.appendingPathComponent($0) }
                let compDstD = item.companionJSONRelativePath.map { driveRoot.appendingPathComponent($0) }

                switch item.action {
                case .alreadyInSync:
                    skippedCount += 1
                case .copyHostToDrive:
                    if let src = item.hostURL {
                        let dst = driveRoot.appendingPathComponent(item.relativePath)
                        ops.append(TransferOp(
                            sourceURL: src,
                            destURL: dst,
                            isDirectory: item.isDirectory,
                            sizeBytes: item.hostSizeBytes,
                            toDrive: true,
                            displayName: item.fileName,
                            companionSourceURL: compSrcH,
                            companionDestURL: compDstD
                        ))
                    }
                case .copyDriveToHost:
                    if let src = item.driveURL {
                        let dst = hostRoot.appendingPathComponent(item.relativePath)
                        ops.append(TransferOp(
                            sourceURL: src,
                            destURL: dst,
                            isDirectory: item.isDirectory,
                            sizeBytes: item.driveSizeBytes,
                            toDrive: false,
                            displayName: item.fileName,
                            companionSourceURL: compDstD,
                            companionDestURL: compSrcH
                        ))
                    }
                case .conflict:
                    switch item.conflictChoice {
                    case .skip:
                        skippedCount += 1
                    case .keepHost:
                        if let src = item.hostURL {
                            ops.append(TransferOp(
                                sourceURL: src,
                                destURL: driveRoot.appendingPathComponent(item.relativePath),
                                isDirectory: item.isDirectory,
                                sizeBytes: item.hostSizeBytes,
                                toDrive: true,
                                displayName: item.fileName,
                                companionSourceURL: compSrcH,
                                companionDestURL: compDstD
                            ))
                        }
                    case .keepDrive:
                        if let src = item.driveURL {
                            ops.append(TransferOp(
                                sourceURL: src,
                                destURL: hostRoot.appendingPathComponent(item.relativePath),
                                isDirectory: item.isDirectory,
                                sizeBytes: item.driveSizeBytes,
                                toDrive: false,
                                displayName: item.fileName,
                                companionSourceURL: compDstD,
                                companionDestURL: compSrcH
                            ))
                        }
                    case .keepNewer:
                        let hDate = item.hostModified ?? .distantPast
                        let dDate = item.driveModified ?? .distantPast
                        if hDate >= dDate, let src = item.hostURL {
                            ops.append(TransferOp(
                                sourceURL: src,
                                destURL: driveRoot.appendingPathComponent(item.relativePath),
                                isDirectory: item.isDirectory,
                                sizeBytes: item.hostSizeBytes,
                                toDrive: true,
                                displayName: item.fileName,
                                companionSourceURL: compSrcH,
                                companionDestURL: compDstD
                            ))
                        } else if let src = item.driveURL {
                            ops.append(TransferOp(
                                sourceURL: src,
                                destURL: hostRoot.appendingPathComponent(item.relativePath),
                                isDirectory: item.isDirectory,
                                sizeBytes: item.driveSizeBytes,
                                toDrive: false,
                                displayName: item.fileName,
                                companionSourceURL: compDstD,
                                companionDestURL: compSrcH
                            ))
                        }
                    case .keepBoth:
                        if let src = item.hostURL {
                            let renamed = Self.suffixedFileName(item.fileName, suffix: " (from Host)")
                            let dst = driveRoot.appendingPathComponent("\(item.category.subfolderName)/\(renamed)")
                            ops.append(TransferOp(
                                sourceURL: src,
                                destURL: dst,
                                isDirectory: item.isDirectory,
                                sizeBytes: item.hostSizeBytes,
                                toDrive: true,
                                displayName: renamed,
                                companionSourceURL: nil,
                                companionDestURL: nil
                            ))
                        }
                        if let src = item.driveURL {
                            let renamed = Self.suffixedFileName(item.fileName, suffix: " (from Drive)")
                            let dst = hostRoot.appendingPathComponent("\(item.category.subfolderName)/\(renamed)")
                            ops.append(TransferOp(
                                sourceURL: src,
                                destURL: dst,
                                isDirectory: item.isDirectory,
                                sizeBytes: item.driveSizeBytes,
                                toDrive: false,
                                displayName: renamed,
                                companionSourceURL: nil,
                                companionDestURL: nil
                            ))
                        }
                    }
                }
            }

            let totalBytes = max(1, ops.reduce(0) { $0 + $1.sizeBytes })
            var cumulativeCopied: Int64 = 0
            var copiedToDrive = 0
            var copiedToHost = 0
            var errors: [String] = []
            var cancelled = false
            let startedAt = Date()

            for (idx, op) in ops.enumerated() {
                if isCancelled() {
                    cancelled = true
                    onLog("[SYNC] Cancelled by user before \(op.displayName).")
                    break
                }

                let dirLabel = op.toDrive ? "Host → External Drive" : "External Drive → Host"
                onLog("[SYNC] [\(idx + 1)/\(ops.count)] \(dirLabel): \(op.displayName) (\(ByteCountFormatter.string(fromByteCount: op.sizeBytes, countStyle: .file)))")

                do {
                    try fm.createDirectory(at: op.destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let baseBeforeFile = cumulativeCopied
                    if op.isDirectory {
                        try Self.atomicCopyDirectory(from: op.sourceURL, to: op.destURL, isCancelled: isCancelled)
                        cumulativeCopied += op.sizeBytes
                        let elapsed = max(0.25, Date().timeIntervalSince(startedAt))
                        onProgress(SyncProgressUpdate(
                            fraction: min(1.0, Double(cumulativeCopied) / Double(totalBytes)),
                            currentFileName: op.displayName,
                            directionLabel: dirLabel,
                            bytesCopied: cumulativeCopied,
                            totalBytes: totalBytes,
                            bytesPerSecond: Double(cumulativeCopied) / elapsed,
                            completedFiles: idx + 1,
                            totalFiles: ops.count
                        ))
                    } else {
                        try Self.atomicChunkedCopyFile(
                            from: op.sourceURL,
                            to: op.destURL,
                            isCancelled: isCancelled
                        ) { fileWritten in
                            let nowCopied = baseBeforeFile + fileWritten
                            let elapsed = max(0.25, Date().timeIntervalSince(startedAt))
                            onProgress(SyncProgressUpdate(
                                fraction: min(1.0, Double(nowCopied) / Double(totalBytes)),
                                currentFileName: op.displayName,
                                directionLabel: dirLabel,
                                bytesCopied: nowCopied,
                                totalBytes: totalBytes,
                                bytesPerSecond: Double(nowCopied) / elapsed,
                                completedFiles: idx,
                                totalFiles: ops.count
                            ))
                        }
                        cumulativeCopied += op.sizeBytes
                    }

                    // Sync companion .json sidecar manifest right after .dmg completes atomically
                    if let cSrc = op.companionSourceURL, let cDst = op.companionDestURL, fm.fileExists(atPath: cSrc.path) {
                        try? Self.atomicChunkedCopyFile(from: cSrc, to: cDst, isCancelled: { false }, onBytes: { _ in })
                    }

                    if op.toDrive { copiedToDrive += 1 } else { copiedToHost += 1 }
                } catch is CancellationError {
                    cancelled = true
                    onLog("[SYNC] Cancelled mid-file — cleaned temporary .yes_sync_part for \(op.displayName).")
                    break
                } catch {
                    errors.append("\(op.displayName): \(error.localizedDescription)")
                    onLog("[SYNC ERROR] \(op.displayName): \(error.localizedDescription)")
                }
            }

            var mergedRows = 0
            if mergeAuditCSV && !cancelled {
                mergedRows = Self.mergeAuditHistoryCSV(hostRoot: hostRoot, driveRoot: driveRoot)
                if mergedRows > 0 {
                    onLog("[SYNC] Merged \(mergedRows) new audit history record(s) between Host Mac and External Drive.")
                }
            }

            onProgress(SyncProgressUpdate(
                fraction: cancelled ? Double(cumulativeCopied) / Double(totalBytes) : 1.0,
                currentFileName: cancelled ? "Cancelled" : "Sync complete",
                directionLabel: plan.direction.rawValue,
                bytesCopied: cumulativeCopied,
                totalBytes: totalBytes,
                bytesPerSecond: Double(cumulativeCopied) / max(0.25, Date().timeIntervalSince(startedAt)),
                completedFiles: copiedToDrive + copiedToHost,
                totalFiles: ops.count
            ))

            return SyncExecutionReport(
                copiedToDriveCount: copiedToDrive,
                copiedToHostCount: copiedToHost,
                bytesTransferred: cumulativeCopied,
                mergedAuditRows: mergedRows,
                skippedCount: skippedCount,
                errors: errors,
                wasCancelled: cancelled
            )
        }.value
    }

    // MARK: - Deduplicated Append-Only Audit History CSV Merge

    nonisolated static func mergeAuditHistoryCSV(hostRoot: URL, driveRoot: URL) -> Int {
        let hostCSV = hostRoot.appendingPathComponent("logs/restore_history.csv").standardizedFileURL
        let driveCSV = driveRoot.appendingPathComponent("logs/restore_history.csv").standardizedFileURL

        let performLockedMerge: () -> Int = {
            let hostEntries = (try? String(contentsOf: hostCSV, encoding: .utf8)).map(AuditAndSyncService.parseAuditCSV) ?? []
            let driveEntries = (try? String(contentsOf: driveCSV, encoding: .utf8)).map(AuditAndSyncService.parseAuditCSV) ?? []

            guard !hostEntries.isEmpty || !driveEntries.isEmpty else { return 0 }

            func key(_ e: AuditLogEntry) -> String {
                "\(e.timestamp)|\(e.mode)|\(e.serial)|\(e.modelID)|\(e.image)|\(e.status)|\(e.durationSeconds)"
            }

            // Preserve chronological order (parseAuditCSV reverses to newest-first, so reverse back)
            let hostChron = Array(hostEntries.reversed())
            let driveChron = Array(driveEntries.reversed())
            let hostKeys = Set(hostChron.map(key))
            let driveKeys = Set(driveChron.map(key))

            var merged: [AuditLogEntry] = []
            var seen = Set<String>()
            for entry in hostChron + driveChron {
                let k = key(entry)
                if seen.insert(k).inserted {
                    merged.append(entry)
                }
            }
            let isoParser = ISO8601DateFormatter()
            let isoFrac = ISO8601DateFormatter()
            isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            func parsedDate(_ ts: String) -> Date? {
                isoFrac.date(from: ts) ?? isoParser.date(from: ts)
            }
            merged.sort { lhs, rhs in
                if let ld = parsedDate(lhs.timestamp), let rd = parsedDate(rhs.timestamp), ld != rd {
                    return ld < rd
                }
                return lhs.timestamp < rhs.timestamp
            }

            let newForHost = merged.filter { !hostKeys.contains(key($0)) }.count
            let newForDrive = merged.filter { !driveKeys.contains(key($0)) }.count
            guard newForHost > 0 || newForDrive > 0 else { return 0 }

            let csvText = AuditAndSyncService.formatAuditCSV(entries: merged)
            var persistedCount = 0
            let targets: [(url: URL, newCount: Int)] = hostCSV.path == driveCSV.path
                ? [(hostCSV, newForHost + newForDrive)]
                : [(hostCSV, newForHost), (driveCSV, newForDrive)]
            for target in targets where target.newCount > 0 {
                do {
                    try FileManager.default.createDirectory(at: target.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try csvText.write(to: target.url, atomically: true, encoding: .utf8)
                    persistedCount += target.newCount
                } catch {
                    // Do not count rows that failed to persist (e.g., read-only volume or I/O failure)
                }
            }
            return persistedCount
        }

        // Acquire cross-process POSIX locks in canonical path order so concurrent writers cannot
        // race or deadlock during two-way audit merge.
        if hostCSV.path == driveCSV.path {
            return AuditAndSyncService.withAuditFileLock(csvURL: hostCSV, exclusive: true, performLockedMerge)
        }
        let ordered = [hostCSV, driveCSV].sorted { $0.path < $1.path }
        return AuditAndSyncService.withAuditFileLock(csvURL: ordered[0], exclusive: true) {
            AuditAndSyncService.withAuditFileLock(csvURL: ordered[1], exclusive: true, performLockedMerge)
        }
    }

    // MARK: - Master Bench Drive Auto-Sizer & TSV Plan Generator

    nonisolated static func isRosettaInstalled() -> Bool {
        FileManager.default.fileExists(atPath: "/Library/Apple/usr/share/rosetta/rosetta")
    }

    nonisolated func scanInstallersForMasterDrive(
        hostWorkspacePath: String,
        extraSearchRoot: String? = nil,
        extraURLs: [URL] = []
    ) async -> [MasterInstallerSlot] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var candidates: [URL] = []
            var searchDirs: [URL] = [
                URL(fileURLWithPath: hostWorkspacePath, isDirectory: true).appendingPathComponent("installers", isDirectory: true),
                URL(fileURLWithPath: "/Applications", isDirectory: true)
            ]
            if let extraRoot = extraSearchRoot, !extraRoot.isEmpty {
                searchDirs.append(URL(fileURLWithPath: extraRoot, isDirectory: true).appendingPathComponent("installers", isDirectory: true))
            }
            for dir in searchDirs {
                guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for u in urls {
                    let ext = u.pathExtension.lowercased()
                    let name = u.lastPathComponent.lowercased()
                    if ext == "app" && name.contains("install macos") {
                        candidates.append(u)
                    } else if dir.path != "/Applications" && (ext == "pkg" || ext == "dmg") {
                        candidates.append(u)
                    }
                }
            }
            candidates.append(contentsOf: extraURLs)

            var seenPaths = Set<String>()
            var slots: [MasterInstallerSlot] = []
            for u in candidates {
                let canon = u.standardizedFileURL.path
                guard seenPaths.insert(canon).inserted, fm.fileExists(atPath: canon) else { continue }
                let sizeBytes = Self.itemTotalBytes(at: u)
                guard sizeBytes > 100_000_000 else { continue } // ignore stubs < 100 MB
                let sizeGB = Double(sizeBytes) / 1_000_000_000.0
                let display = u.deletingPathExtension().lastPathComponent
                let isLegacyPre11 = display.localizedCaseInsensitiveContains("catalina")
                    || display.localizedCaseInsensitiveContains("mojave")
                    || display.localizedCaseInsensitiveContains("high sierra")
                let minFloor = isLegacyPre11 ? 12 : 18
                let recGB = max(minFloor, Int(ceil(sizeGB)) + 3)

                let cimURL = u.appendingPathComponent("Contents/Resources/createinstallmedia")
                let needsRosetta = Self.binaryIsX86Only(at: cimURL)

                slots.append(
                    MasterInstallerSlot(
                        id: canon,
                        displayName: display,
                        partitionName: Self.sanitizePartitionName(display, prefix: "Inst_"),
                        sourcePath: canon,
                        sourceSizeBytes: sizeBytes,
                        recommendedGB: recGB,
                        allocatedGB: recGB,
                        requiresRosettaOnArm64: needsRosetta,
                        isSelected: false
                    )
                )
            }
            return slots.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }.value
    }

    nonisolated func scanLiveOSImagesForMasterDrive(hostWorkspacePath: String, extraSearchRoot: String? = nil) async -> [MasterLiveOSSlot] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var dirs: [URL] = [
                URL(fileURLWithPath: hostWorkspacePath, isDirectory: true).appendingPathComponent("imgs", isDirectory: true)
            ]
            if let extraRoot = extraSearchRoot, !extraRoot.isEmpty {
                dirs.append(URL(fileURLWithPath: extraRoot, isDirectory: true).appendingPathComponent("imgs", isDirectory: true))
            }
            var urls: [URL] = []
            var seenCanon = Set<String>()
            for d in dirs {
                if let found = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
                    for u in found where seenCanon.insert(u.standardizedFileURL.path).inserted {
                        urls.append(u)
                    }
                }
            }

            var slots: [MasterLiveOSSlot] = []
            for url in urls where url.pathExtension.lowercased() == "dmg" {
                let name = url.lastPathComponent
                if name.hasPrefix(".") || name.hasSuffix(".yes_sync_part") { continue }
                let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                guard fileSize > 500_000_000 else { continue }

                let estimatedRestored = Self.estimateDMGRestoredBytes(at: url, fallbackFileSize: fileSize)
                let restoredGB = Double(estimatedRestored) / 1_000_000_000.0
                let recGB = max(35, Int(ceil(restoredGB)) + 15)

                let stem = url.deletingPathExtension().lastPathComponent
                let cleanLabel = Self.friendlyLiveOSLabel(from: stem)
                let partName = Self.sanitizePartitionName(cleanLabel, prefix: "Live_")

                slots.append(
                    MasterLiveOSSlot(
                        id: url.standardizedFileURL.path,
                        displayName: name,
                        partitionName: partName,
                        bootLabel: cleanLabel,
                        dmgPath: url.standardizedFileURL.path,
                        dmgFileSizeBytes: fileSize,
                        estimatedRestoredBytes: estimatedRestored,
                        recommendedGB: recGB,
                        allocatedGB: recGB,
                        isSelected: false
                    )
                )
            }
            return slots.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }.value
    }

    nonisolated static func computeMasterDriveSpaceSummary(
        physicalDiskBytes: Int64,
        customBudgetGB: Int?,
        installers: [MasterInstallerSlot],
        liveOSes: [MasterLiveOSSlot],
        syncBytes: Int64
    ) -> MasterDriveSpaceSummary {
        // Reserve ~2 GB for GPT header, 209 MB EFI partition, and partition alignment overhead
        let physicalGB = max(0, Int(physicalDiskBytes / 1_000_000_000) - 2)
        let budgetGB: Int
        if let custom = customBudgetGB, custom > 0 {
            budgetGB = min(custom, physicalGB)
        } else {
            budgetGB = physicalGB
        }

        let instGB = installers.filter(\.isSelected).reduce(0) { $0 + max(1, $1.allocatedGB) }
        let liveGB = liveOSes.filter(\.isSelected).reduce(0) { $0 + max(1, $1.allocatedGB) }
        let remaining = budgetGB - instGB - liveGB
        let reqSyncGB = Int(ceil(Double(syncBytes) / 1_000_000_000.0)) + 5 // +5 GB App/CLI/logs buffer

        if let custom = customBudgetGB, custom > physicalGB {
            return MasterDriveSpaceSummary(
                physicalDiskGB: physicalGB,
                usableBudgetGB: budgetGB,
                installersTotalGB: instGB,
                liveOSTotalGB: liveGB,
                remainingMainOSGB: remaining,
                requiredSyncGB: reqSyncGB,
                isValid: false,
                validationMessage: "Custom budget (\(custom) GB) exceeds usable disk capacity (\(physicalGB) GB)."
            )
        }

        if remaining < max(10, reqSyncGB) {
            let needed = max(10, reqSyncGB) - remaining
            return MasterDriveSpaceSummary(
                physicalDiskGB: physicalGB,
                usableBudgetGB: budgetGB,
                installersTotalGB: instGB,
                liveOSTotalGB: liveGB,
                remainingMainOSGB: remaining,
                requiredSyncGB: reqSyncGB,
                isValid: false,
                validationMessage: "Short by \(needed) GB for Main 'os' partition (needs at least \(max(10, reqSyncGB)) GB for App + selected synced images). Deselect an item or reduce Live OS headroom."
            )
        }

        return MasterDriveSpaceSummary(
            physicalDiskGB: physicalGB,
            usableBudgetGB: budgetGB,
            installersTotalGB: instGB,
            liveOSTotalGB: liveGB,
            remainingMainOSGB: remaining,
            requiredSyncGB: reqSyncGB,
            isValid: true,
            validationMessage: "Layout fits cleanly: \(remaining) GB allocated to Main 'os' partition (\(reqSyncGB) GB needed for App + synced images)."
        )
    }

    nonisolated static func writeMasterDrivePlanTSV(
        mainVolumeName: String,
        mainFS: MasterMainFSFormat,
        useRemainderForMain: Bool,
        mainExplicitGB: Int,
        appBundlePath: String,
        installers: [MasterInstallerSlot],
        liveOSes: [MasterLiveOSSlot],
        syncPairs: [(relativePath: String, sourcePath: String)]
    ) throws -> URL {
        func validateTSVField(_ value: String, fieldName: String) throws -> String {
            if value.contains("\t") || value.contains("\r") || value.contains("\n") || value.utf8.contains(0) {
                throw NSError(
                    domain: "LibrarySyncService",
                    code: 400,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Invalid control character in Master Drive plan field '\(fieldName)': tabs, newlines, and NUL bytes are not allowed."
                    ]
                )
            }
            return value
        }

        let cleanMain = mainVolumeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "os"
            : sanitizePartitionName(mainVolumeName, prefix: "")
        let mainSizeSpec = useRemainderForMain ? "R" : "\(max(10, mainExplicitGB))G"
        let validMain = try validateTSVField(cleanMain, fieldName: "mainVolumeName")
        let validMainFS = try validateTSVField(mainFS.rawValue, fieldName: "mainFS")
        let validMainSize = try validateTSVField(mainSizeSpec, fieldName: "mainSizeSpec")
        let validAppBundle = try validateTSVField(appBundlePath, fieldName: "appBundlePath")

        var lines: [String] = [
            "# Yes Restore & Backup Master Drive Plan",
            "MAIN_OS\t\(validMain)\t\(validMainFS)\t\(validMainSize)\t\(validAppBundle)"
        ]
        for slot in installers where slot.isSelected {
            let pName = try validateTSVField(slot.partitionName, fieldName: "installer.partitionName")
            let src = try validateTSVField(slot.sourcePath, fieldName: "installer.sourcePath")
            lines.append("INSTALLER\t\(pName)\t\(slot.allocatedGB)\t\(src)")
        }
        for slot in liveOSes where slot.isSelected {
            let pName = try validateTSVField(slot.partitionName, fieldName: "liveOS.partitionName")
            let dmg = try validateTSVField(slot.dmgPath, fieldName: "liveOS.dmgPath")
            let label = try validateTSVField(slot.bootLabel, fieldName: "liveOS.bootLabel")
            lines.append("LIVE_OS\t\(pName)\t\(slot.allocatedGB)\t\(dmg)\t\(label)")
        }
        for pair in syncPairs {
            let rel = try validateTSVField(pair.relativePath, fieldName: "syncPair.relativePath")
            let src = try validateTSVField(pair.sourcePath, fieldName: "syncPair.sourcePath")
            lines.append("SYNC_FILE\t\(rel)\t\(src)")
        }

        let planURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("yes_master_plan_\(UUID().uuidString).tsv")
        let payload = Data((lines.joined(separator: "\n") + "\n").utf8)
        let fd = Darwin.open(planURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            let errCode = errno
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errCode),
                userInfo: [
                    NSLocalizedDescriptionKey: "Failed to create Master Drive plan file securely: \(String(cString: strerror(errCode)))"
                ]
            )
        }
        var writeFailed = false
        var writeErrno: Int32 = 0
        payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: totalWritten), rawBuf.count - totalWritten)
                if n < 0 {
                    if errno == EINTR { continue }
                    writeFailed = true
                    writeErrno = errno
                    break
                }
                totalWritten += n
            }
        }
        let closeResult = Darwin.close(fd)
        if writeFailed || closeResult != 0 {
            let errCode = writeFailed ? writeErrno : errno
            try? FileManager.default.removeItem(at: planURL)
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errCode),
                userInfo: [
                    NSLocalizedDescriptionKey: "Failed to write Master Drive plan file: \(String(cString: strerror(errCode)))"
                ]
            )
        }
        return planURL
    }

    // MARK: - Internal Fast File Helpers (Zero External Dependencies)

    private struct ScannedEntry {
        let url: URL
        let name: String
        let isDirectory: Bool
        let sizeBytes: Int64
        let modifiedDate: Date
        let sidecarSHA256: String?
    }

    private nonisolated static func scanCategoryEntries(in dir: URL, category: SyncCategory) -> [String: ScannedEntry] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }

        var map: [String: ScannedEntry] = [:]
        for url in urls {
            let name = url.lastPathComponent
            if name.hasPrefix(".") || name.hasSuffix(".yes_sync_part") || name.hasSuffix(".download") || name.hasSuffix(".part") || name.hasSuffix(".tmp") || name.contains(".yes_stage_") {
                continue
            }
            let ext = url.pathExtension.lowercased()
            switch category {
            case .intelDMGs:
                guard ext == "dmg" else { continue }
            case .appleSiliconIPSWs:
                guard ext == "ipsw" else { continue }
            case .installers:
                guard ext == "app" || ext == "pkg" || ext == "dmg" else { continue }
            }

            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            let isDir = vals?.isDirectory ?? false
            let sizeBytes = isDir ? itemTotalBytes(at: url) : Int64(vals?.fileSize ?? 0)
            let modDate = vals?.contentModificationDate ?? .distantPast

            var sha: String?
            if category == .intelDMGs && ext == "dmg" {
                let jsonURL = url.deletingPathExtension().appendingPathExtension("json")
                if let data = try? Data(contentsOf: jsonURL),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let s = obj["sha256"] as? String, !s.isEmpty {
                    sha = s.lowercased()
                }
            }

            map[name] = ScannedEntry(
                url: url,
                name: name,
                isDirectory: isDir,
                sizeBytes: sizeBytes,
                modifiedDate: modDate,
                sidecarSHA256: sha
            )
        }
        // Also include Intel T2 BridgeOS IPSWs stored in ipsw/intel-t2/
        if category == .appleSiliconIPSWs {
            let t2Dir = dir.appendingPathComponent("intel-t2", isDirectory: true)
            if let t2URLs = try? fm.contentsOfDirectory(
                at: t2Dir,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) {
                for url in t2URLs {
                    let fname = url.lastPathComponent
                    if fname.hasPrefix(".") || fname.hasSuffix(".part") || fname.hasSuffix(".yes_sync_part") || fname.hasSuffix(".tmp") {
                        continue
                    }
                    guard url.pathExtension.lowercased() == "ipsw" else { continue }
                    let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                    let relKey = "intel-t2/\(fname)"
                    map[relKey] = ScannedEntry(
                        url: url,
                        name: relKey,
                        isDirectory: false,
                        sizeBytes: Int64(vals?.fileSize ?? 0),
                        modifiedDate: vals?.contentModificationDate ?? .distantPast,
                        sidecarSHA256: nil
                    )
                }
            }
        }

        return map
    }

    private nonisolated static func entriesAreEquivalent(host: ScannedEntry, drive: ScannedEntry, category: SyncCategory) -> Bool {
        if host.isDirectory != drive.isDirectory { return false }
        if host.sizeBytes != drive.sizeBytes { return false }
        if host.isDirectory {
            return abs(host.modifiedDate.timeIntervalSince(drive.modifiedDate)) < 5.0
        }
        if category == .intelDMGs, let hSHA = host.sidecarSHA256, let dSHA = drive.sidecarSHA256 {
            return hSHA == dSHA
        }
        // Fast 3-point 64 KB head + middle + tail fingerprint (< 2 ms per 15 GB file)
        guard let hFP = fastThreePointFingerprint(url: host.url, size: host.sizeBytes),
              let dFP = fastThreePointFingerprint(url: drive.url, size: drive.sizeBytes) else {
            return false
        }
        return hFP == dFP
    }

    nonisolated static func fastThreePointFingerprint(url: URL, size: Int64) -> Data? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let chunk = 65_536
        var out = Data()
        if size <= Int64(chunk * 3) {
            if let all = try? fh.readToEnd() { out.append(all) }
            return out
        }
        let offsets: [UInt64] = [
            0,
            UInt64(max(0, (size / 2) - Int64(chunk / 2))),
            UInt64(max(0, size - Int64(chunk)))
        ]
        for off in offsets {
            do {
                try fh.seek(toOffset: off)
                if let d = try fh.read(upToCount: chunk) {
                    out.append(d)
                }
            } catch {
                return nil
            }
        }
        return out
    }

    private nonisolated static func atomicChunkedCopyFile(
        from sourceURL: URL,
        to destURL: URL,
        isCancelled: @Sendable () -> Bool,
        onBytes: (Int64) -> Void
    ) throws {
        let fm = FileManager.default
        let destDir = destURL.deletingLastPathComponent()
        let tempURL = destDir.appendingPathComponent(".\(destURL.lastPathComponent).yes_sync_part")
        if fm.fileExists(atPath: tempURL.path) {
            try? fm.removeItem(at: tempURL)
        }

        let srcVals = try sourceURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let expectedSize = Int64(srcVals.fileSize ?? 0)

        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            throw NSError(domain: "YesRestoreBackup", code: 20, userInfo: [
                NSLocalizedDescriptionKey: "Unable to create staging file at \(tempURL.path)"
            ])
        }

        do {
            do {
                let reader = try FileHandle(forReadingFrom: sourceURL)
                let writer = try FileHandle(forWritingTo: tempURL)
                defer {
                    try? reader.close()
                    try? writer.close()
                }

                let bufferSize = 4 * 1024 * 1024 // 4 MB streamed chunks
                var written: Int64 = 0
                while true {
                    if isCancelled() {
                        throw CancellationError()
                    }
                    let data = try autoreleasepool { () -> Data? in
                        try reader.read(upToCount: bufferSize)
                    }
                    guard let chunk = data, !chunk.isEmpty else { break }
                    try writer.write(contentsOf: chunk)
                    written += Int64(chunk.count)
                    onBytes(written)
                }
                try writer.synchronize()

                if expectedSize > 0 && written != expectedSize {
                    throw NSError(domain: "YesRestoreBackup", code: 21, userInfo: [
                        NSLocalizedDescriptionKey: "Short copy for \(sourceURL.lastPathComponent): wrote \(written) of \(expectedSize) bytes."
                    ])
                }
            }

            if let modDate = srcVals.contentModificationDate {
                try? fm.setAttributes([.modificationDate: modDate], ofItemAtPath: tempURL.path)
            }

            try AuditAndSyncService.replaceOrMoveItem(at: destURL, with: tempURL, using: fm)
        } catch {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
            throw error
        }
    }

    private nonisolated static func atomicCopyDirectory(
        from sourceURL: URL,
        to destURL: URL,
        isCancelled: @Sendable () -> Bool
    ) throws {
        if isCancelled() { throw CancellationError() }
        let fm = FileManager.default
        let tempURL = destURL.deletingLastPathComponent().appendingPathComponent(".\(destURL.lastPathComponent).yes_sync_part", isDirectory: true)
        if fm.fileExists(atPath: tempURL.path) {
            try? fm.removeItem(at: tempURL)
        }
        do {
            try fm.copyItem(at: sourceURL, to: tempURL)
            if isCancelled() {
                try? fm.removeItem(at: tempURL)
                throw CancellationError()
            }
            try AuditAndSyncService.replaceOrMoveItem(at: destURL, with: tempURL, using: fm)
        } catch {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
            throw error
        }
    }

    nonisolated static func realUnallocatedSpace(at url: URL) -> (available: Int64, total: Int64) {
        let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        let avail = Int64(vals?.volumeAvailableCapacity ?? 0)
        let total = Int64(vals?.volumeTotalCapacity ?? 0)
        return (avail, total)
    }

    private nonisolated static func countFiles(in dir: URL, matchingExtensions exts: Set<String>) -> Int {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return 0
        }
        return urls.filter { u in
            let name = u.lastPathComponent
            if name.hasPrefix(".") || name.hasSuffix(".yes_sync_part") { return false }
            return exts.contains(u.pathExtension.lowercased())
        }.count
    }

    private nonisolated static func itemTotalBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        var total: Int64 = 0
        if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: []) {
            for case let fileURL as URL in en {
                if let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                   vals.isRegularFile == true {
                    total += Int64(vals.fileSize ?? 0)
                }
            }
        }
        return total
    }

    private nonisolated static func estimateDMGRestoredBytes(at dmgURL: URL, fallbackFileSize: Int64) -> Int64 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["imageinfo", "-plist", dmgURL.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            try? pipe.fileHandleForWriting.close()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            try? pipe.fileHandleForReading.close()
            proc.waitUntilExit()
            if proc.terminationStatus == 0,
               let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let sizeInfo = plist["Size Information"] as? [String: Any],
               let totalBytes = sizeInfo["Total Bytes"] as? NSNumber,
               totalBytes.int64Value > 1_000_000_000 {
                return totalBytes.int64Value
            }
        } catch {}
        return Int64(Double(fallbackFileSize) * 1.9)
    }

    private nonisolated static func binaryIsX86Only(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
        proc.arguments = ["-archs", url.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            try? pipe.fileHandleForWriting.close()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            try? pipe.fileHandleForReading.close()
            proc.waitUntilExit()
            let archs = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return archs.contains("x86_64") && !archs.contains("arm64")
        } catch {
            return false
        }
    }

    nonisolated static func sanitizePartitionName(_ raw: String, prefix: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "Install macOS ", with: "")
            .replacingOccurrences(of: "Intel_macOS_", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        let combined = prefix + (cleaned.isEmpty ? "Vol" : cleaned)
        return String(combined.prefix(24))
    }

    nonisolated static func friendlyLiveOSLabel(from stem: String) -> String {
        let lower = stem.lowercased()
        let known = ["Tahoe", "Sequoia", "Sonoma", "Ventura", "Monterey", "Big Sur", "Catalina", "Mojave", "High Sierra"]
        for os in known {
            if lower.contains(os.lowercased().replacingOccurrences(of: " ", with: "")) || lower.contains(os.lowercased()) {
                return "LiveOS \(os)"
            }
        }
        return "LiveOS \(String(stem.prefix(18)))"
    }

    nonisolated static func suffixedFileName(_ fileName: String, suffix: String) -> String {
        let nsPath = fileName as NSString
        let parentDir = nsPath.deletingLastPathComponent
        let baseNS = nsPath.lastPathComponent as NSString
        let ext = baseNS.pathExtension
        let stem = baseNS.deletingPathExtension
        let suffixedBase = ext.isEmpty ? "\(stem)\(suffix)" : "\(stem)\(suffix).\(ext)"
        if parentDir.isEmpty || parentDir == "." {
            return suffixedBase
        }
        if parentDir == "/" {
            return "/\(suffixedBase)"
        }
        return "\(parentDir)/\(suffixedBase)"
    }
}
