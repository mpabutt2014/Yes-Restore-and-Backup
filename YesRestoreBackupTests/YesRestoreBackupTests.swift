//
//  YesRestoreBackupTests.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation
import os
import Testing
@testable import YesRestoreBackup

struct YesRestoreBackupTests {

    @Test func intelModelCatalogLoadsAndExcludesAppleSilicon() throws {
        let appBundle = Bundle(for: AppController.self)
        let service = ModelCatalogService()
        let models = service.loadCatalog(from: appBundle)

        #expect(models.count >= 40)

        // Confirm zero Apple Silicon Mac identifiers are included
        let appleSiliconEntries = models.filter {
            $0.modelIdentifier.hasPrefix("Mac1") || $0.modelIdentifier == "MacBookAir10,1" || $0.modelIdentifier == "MacBookPro17,1" || $0.modelIdentifier.hasPrefix("MacBookPro18,")
        }
        #expect(appleSiliconEntries.isEmpty)

        // Spot-check key Intel models across macOS tiers
        let mba2017 = try #require(models.first { $0.modelIdentifier == "MacBookAir7,2" })
        #expect(mba2017.latestOSMajor == 12)
        #expect(mba2017.hasT2 == false)

        let mbp2017 = try #require(models.first { $0.modelIdentifier == "MacBookPro14,1" })
        #expect(mbp2017.latestOSMajor == 13)
        #expect(mbp2017.hasT2 == false)

        let mba2018 = try #require(models.first { $0.modelIdentifier == "MacBookAir8,1" })
        #expect(mba2018.latestOSMajor == 14)
        #expect(mba2018.hasT2 == true)

        let mbp2018 = try #require(models.first { $0.modelIdentifier == "MacBookPro15,1" })
        #expect(mbp2018.latestOSMajor == 15)
        #expect(mbp2018.hasT2 == true)

        let mbp201916 = try #require(models.first { $0.modelIdentifier == "MacBookPro16,1" })
        #expect(mbp201916.latestOSMajor == 26)
        #expect(mbp201916.hasT2 == true)
    }

    @Test func modelResolverPrioritizesHighestCompatibleIntelManifestAndOverrides() {
        let service = ModelCatalogService()
        let mbp201916 = IntelMacModel(
            modelIdentifier: "MacBookPro16,1",
            marketingName: "MacBook Pro (16-inch, 2019)",
            family: "MacBook Pro",
            year: 2019,
            latestOSName: "Tahoe",
            latestOSMajor: 26,
            hasT2: true,
            legacyImageHints: ["Tahoe.dmg", "Sequoia.dmg"]
        )

        let sequoiaManifest = OSImageManifest(
            app: AppMetadata.appName,
            author: AppMetadata.author,
            imageName: "Sequoia_15.3.dmg",
            architecture: "x86_64",
            osName: "Sequoia",
            osVersion: "15.3.1",
            osMajor: 15,
            osBuild: "24D70",
            sealedSnapshotUUID: "UUID-1",
            compressionFormat: "ULFO",
            sourceType: "asr-ssv-capture",
            asrScanned: true,
            sizeBytes: 21_000_000_000,
            sha256: "abc",
            createdAt: "2026-01-01T00:00:00Z"
        )
        let tahoeManifest = OSImageManifest(
            app: AppMetadata.appName,
            author: AppMetadata.author,
            imageName: "Tahoe_26.1.dmg",
            architecture: "x86_64",
            osName: "Tahoe",
            osVersion: "26.1",
            osMajor: 26,
            osBuild: "25B50",
            sealedSnapshotUUID: "UUID-2",
            compressionFormat: "ULFO",
            sourceType: "asr-ssv-capture",
            asrScanned: true,
            sizeBytes: 22_000_000_000,
            sha256: "def",
            createdAt: "2026-06-01T00:00:00Z"
        )

        let images = [
            OSImageItem(id: "1", fileURL: URL(fileURLWithPath: "/Volumes/os/imgs/Sequoia_15.3.dmg"), fileName: "Sequoia_15.3.dmg", sizeBytes: 21_000_000_000, modifiedDate: nil, manifest: sequoiaManifest, inferredOSName: "Sequoia", inferredOSMajor: 15, isUnusedByCatalog: false),
            OSImageItem(id: "2", fileURL: URL(fileURLWithPath: "/Volumes/os/imgs/Tahoe_26.1.dmg"), fileName: "Tahoe_26.1.dmg", sizeBytes: 22_000_000_000, modifiedDate: nil, manifest: tahoeManifest, inferredOSName: "Tahoe", inferredOSMajor: 26, isUnusedByCatalog: false)
        ]

        // Automatic selection chooses Tahoe (26) over Sequoia (15)
        let autoChoice = service.resolveBestImage(for: mbp201916, in: images)
        #expect(autoChoice?.fileName == "Tahoe_26.1.dmg")

        // Explicit technician override forces Sequoia
        let overrideChoice = service.resolveBestImage(
            for: mbp201916,
            in: images,
            overrides: ["MacBookPro16,1": "Sequoia_15.3.dmg"]
        )
        #expect(overrideChoice?.fileName == "Sequoia_15.3.dmg")
    }

    @Test func tdmSafetyLocksBlockHostAndImagingDisks() {
        let hostBoot = ConnectedDiskInfo(
            id: "disk0", deviceIdentifier: "disk0", deviceNode: "/dev/disk0",
            mediaName: "APPLE SSD", sizeBytes: 512_000_000_000, busProtocol: "Apple Fabric",
            isInternal: true, isRemovable: false, isDiskImage: false,
            isBootDisk: true, isImagingDrive: false, smartStatus: "Verified", volumes: []
        )
        #expect(hostBoot.isTDMTargetAllowed == false)
        #expect(hostBoot.safetyBlockReason?.contains("Boot Disk") == true)

        let imagingSSD = ConnectedDiskInfo(
            id: "disk4", deviceIdentifier: "disk4", deviceNode: "/dev/disk4",
            mediaName: "Samsung T7", sizeBytes: 1_000_000_000_000, busProtocol: "USB",
            isInternal: false, isRemovable: true, isDiskImage: false,
            isBootDisk: false, isImagingDrive: true, smartStatus: "Not Supported", volumes: []
        )
        #expect(imagingSSD.isTDMTargetAllowed == false)
        #expect(imagingSSD.safetyBlockReason?.contains("Imaging Drive") == true)

        let tdmIntelMac = ConnectedDiskInfo(
            id: "disk5", deviceIdentifier: "disk5", deviceNode: "/dev/disk5",
            mediaName: "APPLE SSD AP0512N", sizeBytes: 512_000_000_000, busProtocol: "Thunderbolt",
            isInternal: false, isRemovable: true, isDiskImage: false,
            isBootDisk: false, isImagingDrive: false, smartStatus: "Verified", volumes: []
        )
        #expect(tdmIntelMac.isTDMTargetAllowed == true)
        #expect(tdmIntelMac.isThunderbolt == true)
        #expect(tdmIntelMac.hasSMARTWarning == false)
    }

    @Test func softwareUpdateFullInstallerParserWorks() {
        let sampleOutput = """
        Finding available software
        Software Update found the following full installers:
        * Title: macOS Sequoia, Version: 15.3.1, Size: 15234567KiB, Build: 24D70, Deferred: NO
        * Title: macOS Sonoma, Version: 14.7.4, Size: 13654321KiB, Build: 23H420, Deferred: NO
        * Title: macOS Monterey, Version: 12.7.6, Size: 12123456KiB, Build: 21H1320, Deferred: NO
        """

        let parsed = ImageLibraryAndDownloaderService.parseSoftwareUpdateFullInstallers(output: sampleOutput)
        #expect(parsed.count == 3)
        #expect(parsed[0].version == "15.3.1")
        #expect(parsed[0].build == "24D70")
        #expect(parsed[0].osMajor == 15)
        #expect(parsed[1].osMajor == 14)
        #expect(parsed[2].osMajor == 12)
    }

    @Test func auditCSVParserHandlesQuotedFields() {
        let csv = """
        Timestamp,Mode,Serial,ModelID,ModelName,CPU,RAM_GB,SSD,SMART,BatteryCycles,Image,OSLabel,DurationSeconds,Status,Notes
        "2026-12-14T10:00:00Z","Recovery","C02TEST1234","MacBookPro16,1","MacBook Pro (16-inch, 2019)","Intel i9","16","APPLE SSD (1 TB)","Verified","142","Tahoe.dmg","Tahoe","245","SUCCESS","T2=1"
        """
        let entries = AuditAndSyncService.parseAuditCSV(csv)
        #expect(entries.count == 1)
        #expect(entries[0].serial == "C02TEST1234")
        #expect(entries[0].modelName == "MacBook Pro (16-inch, 2019)")
        #expect(entries[0].durationSeconds == 245)
        #expect(entries[0].formattedDuration == "4m 5s")
        #expect(entries[0].isSuccess == true)
    }

    @Test func engineStreamEventParserParsesStructuredMarkers() {
        if case .step(let phase, let msg) = EngineStreamEvent.parse(line: "@@STEP|2/4|Restoring image...") {
            #expect(phase == "2/4")
            #expect(msg == "Restoring image...")
        } else {
            Issue.record("Expected .step event")
        }

        if case .progress(let pct, let msg) = EngineStreamEvent.parse(line: "@@PROGRESS|50|Halfway") {
            #expect(pct == 0.5)
            #expect(msg == "Halfway")
        } else {
            Issue.record("Expected .progress event")
        }
    }

    @Test func bundledCLIEngineResourcesExistInsideApp() {
        let appBundle = Bundle(for: AppController.self)
        #expect(appBundle.url(forResource: "macdeploy", withExtension: "sh") != nil)
        #expect(appBundle.url(forResource: "sysprep", withExtension: "sh") != nil)
        #expect(appBundle.url(forResource: "intel_models", withExtension: "json") != nil)
        #expect(appBundle.url(forResource: "intel_models", withExtension: "tsv") != nil)
    }

    @Test func cliSelfTestCompletesWithProgressAndDoneMarkers() async throws {
        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))

        let executor = CommandExecutionService()
        let collected = OSAllocatedUnfairLock(initialState: (sawProgress100: false, sawDone: false, lines: [String]()))

        let exitCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "info", "--drive", "/Volumes/os"]
        ) { event in
            collected.withLock { state in
                switch event {
                case .progress(let pct, let msg):
                    state.lines.append("PROGRESS:\(pct):\(msg)")
                    if pct >= 1.0 { state.sawProgress100 = true }
                case .done(let msg):
                    state.lines.append("DONE:\(msg)")
                    state.sawDone = true
                case .error(let msg):
                    state.lines.append("ERROR:\(msg)")
                case .rawLine(let line):
                    state.lines.append(line)
                default:
                    state.lines.append("\(event)")
                }
            }
        }

        let summary = collected.withLock { $0 }
        #expect(exitCode == 0, "exitCode=\(exitCode), lines=\(summary.lines)")
        #expect(summary.lines.count >= 10, "lines=\(summary.lines)")
        #expect(summary.sawProgress100 == true, "lines=\(summary.lines)")
        #expect(summary.sawDone == true, "lines=\(summary.lines)")
    }

    @Test func autoUpdaterSemanticVersionComparisonWorks() {
        #expect(AppUpdateService.compareVersions("2.1.0", "2.0.0") == .orderedDescending)
        #expect(AppUpdateService.compareVersions("2.0.10", "2.0.2") == .orderedDescending)
        #expect(AppUpdateService.compareVersions("v2.0.0", "2.0") == .orderedSame)
        #expect(AppUpdateService.compareVersions("1.9.9", "2.0.0") == .orderedAscending)
    }

    @Test func autoUpdaterParsesCustomAndGitHubManifests() throws {
        let customJSON = """
        {
          "version": "2.2.0",
          "build": "5",
          "releaseNotes": "Added new Intel Tahoe rules",
          "downloadURL": "https://example.com/YesRestoreBackup-2.2.0.zip",
          "sha256": "0123456789abcdef"
        }
        """.data(using: .utf8)!

        let customRelease = try AppUpdateService.parseUpdateManifestData(customJSON)
        #expect(customRelease.version == "2.2.0")
        #expect(customRelease.build == "5")
        #expect(customRelease.expectedSHA256 == "0123456789abcdef")

        let githubJSON = """
        {
          "tag_name": "v2.3.0",
          "body": "GitHub Release Notes",
          "published_at": "2026-12-20T00:00:00Z",
          "assets": [
            { "name": "checksums.txt", "browser_download_url": "https://example.com/checksums.txt" },
            { "name": "YesRestoreBackup-2.3.0.zip", "browser_download_url": "https://example.com/YesRestoreBackup-2.3.0.zip" }
          ]
        }
        """.data(using: .utf8)!

        let ghRelease = try AppUpdateService.parseUpdateManifestData(githubJSON)
        #expect(ghRelease.version == "2.3.0")
        #expect(ghRelease.sourceLabel == "GitHub Releases")
        #expect(ghRelease.downloadURL.lastPathComponent == "YesRestoreBackup-2.3.0.zip")
    }

    @Test func permissionManagerComputesReadinessSummary() {
        let sample: [ManagedPermissionItem] = [
            ManagedPermissionItem(id: .fullDiskAccess, title: "FDA", subtitle: "", detail: "", state: .granted, systemSettingsURL: nil, canRequestDirectly: false, canAutoFix: false),
            ManagedPermissionItem(id: .removableVolumes, title: "Vols", subtitle: "", detail: "", state: .granted, systemSettingsURL: nil, canRequestDirectly: false, canAutoFix: false),
            ManagedPermissionItem(id: .notifications, title: "Notif", subtitle: "", detail: "", state: .actionRequired, systemSettingsURL: nil, canRequestDirectly: true, canAutoFix: false)
        ]
        let summary = PermissionManagerService.computeReadinessSummary(items: sample)
        #expect(summary.granted == 2)
        #expect(summary.total == 3)
    }

    // MARK: - New Feature Tests (PDF QC, Space Guard, Audit Filters, Model Hints, ETA, Job Logs, Image Ops, New CLI Subcommands)

    @Test func qcPDFGeneratorProducesValidPDFDocument() throws {
        let entry = AuditLogEntry(
            id: UUID(),
            timestamp: "2026-12-14T14:30:00Z",
            mode: "TDM",
            serial: "C02ZK1ABCD12",
            modelID: "MacBookPro16,1",
            modelName: "MacBook Pro (16-inch, 2019)",
            cpu: "Intel Core i9",
            ramGB: "16",
            ssd: "APPLE SSD AP1024N (1 TB)",
            smart: "Verified",
            batteryCycles: "118",
            image: "Tahoe_26.1.dmg",
            osLabel: "Tahoe",
            durationSeconds: 312,
            status: "SUCCESS",
            notes: "T2=1 | Grade A"
        )
        let data = try #require(QCPDFReportGenerator.generatePDFData(for: entry))
        #expect(data.count > 1024)
        let header = String(data: data.prefix(5), encoding: .ascii)
        #expect(header == "%PDF-")
    }

    @Test func driveSpaceGuardEvaluatesMountAndBackupRequirements() {
        let missing = DriveSpaceGuard.evaluate(drivePath: "/Volumes/DefinitelyNotMounted_XYZ", requiredBytes: 1_000_000)
        #expect(missing.isMounted == false)
        #expect(missing.hasEnoughSpace == false)

        let rootCheck = DriveSpaceGuard.evaluate(drivePath: "/", requiredBytes: 1_024)
        #expect(rootCheck.isMounted == true)
        #expect(rootCheck.hasEnoughSpace == true)
        #expect(rootCheck.deficitBytes == 0)

        let backupReq = DriveSpaceGuard.requiredBytesForBackup(sourceUsedBytes: 40 * 1_073_741_824)
        #expect(backupReq >= DriveSpaceGuard.minimumBackupBytes)
    }

    @Test func auditSummaryStatsAndFilteringWorkAccurately() {
        let now = Date()
        let iso = ISO8601DateFormatter()
        let todayStamp = iso.string(from: now)
        let oldDate = Calendar.current.date(byAdding: .day, value: -15, to: now) ?? now
        let oldStamp = iso.string(from: oldDate)

        let entries: [AuditLogEntry] = [
            AuditLogEntry(id: UUID(), timestamp: todayStamp, mode: "TDM", serial: "C02AAA111111", modelID: "MacBookPro16,1", modelName: "MacBook Pro 16", cpu: "i9", ramGB: "16", ssd: "1TB", smart: "Verified", batteryCycles: "90", image: "Tahoe.dmg", osLabel: "Tahoe", durationSeconds: 200, status: "SUCCESS", notes: "Clean"),
            AuditLogEntry(id: UUID(), timestamp: todayStamp, mode: "Recovery", serial: "C02BBB222222", modelID: "MacBookAir9,1", modelName: "MacBook Air 2020", cpu: "i5", ramGB: "8", ssd: "256GB", smart: "Failing", batteryCycles: "410", image: "Sequoia.dmg", osLabel: "Sequoia", durationSeconds: 100, status: "FAILED", notes: "Bad SSD"),
            AuditLogEntry(id: UUID(), timestamp: oldStamp, mode: "TDM", serial: "C02CCC333333", modelID: "iMac20,1", modelName: "iMac 27 2020", cpu: "i7", ramGB: "32", ssd: "512GB", smart: "Verified", batteryCycles: "N/A", image: "Tahoe.dmg", osLabel: "Tahoe", durationSeconds: 300, status: "SUCCESS", notes: "")
        ]

        let stats = AuditAndSyncService.computeSummaryStats(entries: entries, now: now)
        #expect(stats.totalCount == 3)
        #expect(stats.todayCount == 2)
        #expect(stats.successCount == 2)
        #expect(stats.averageDurationSeconds == 200)
        #expect(stats.passRatePercent > 66.0 && stats.passRatePercent < 67.0)

        let failedToday = AuditAndSyncService.filterEntries(entries, searchText: "", statusFilter: .failed, dateFilter: .today, now: now)
        #expect(failedToday.count == 1)
        #expect(failedToday[0].serial == "C02BBB222222")

        let searchNotes = AuditAndSyncService.filterEntries(entries, searchText: "Bad SSD", statusFilter: .all, dateFilter: .allTime, now: now)
        #expect(searchNotes.count == 1)

        let last7 = AuditAndSyncService.filterEntries(entries, searchText: "", statusFilter: .all, dateFilter: .last7Days, now: now)
        #expect(last7.count == 2)
    }

    @Test func intelModelHintExtractorIdentifiesIntelMacs() {
        #expect(DiskDiscoveryService.extractIntelModelIdentifier(from: "Hardware Model: MacBookPro16,1 (2019)") == "MacBookPro16,1")
        #expect(DiskDiscoveryService.extractIntelModelIdentifier(from: "iMac20,2 running macOS Sequoia") == "iMac20,2")
        #expect(DiskDiscoveryService.extractIntelModelIdentifier(from: "MacBookAir9,1") == "MacBookAir9,1")
        #expect(DiskDiscoveryService.extractIntelModelIdentifier(from: "Mac14,2 Apple Silicon") == nil)
    }

    @Test func activeJobElapsedAndETACalculationWorks() {
        let start = Date(timeIntervalSince1970: 1_000)
        let now = Date(timeIntervalSince1970: 1_050)
        let runningJob = ActiveJobState(
            title: "Test TDM",
            currentStep: "Restoring",
            progress: 0.5,
            isRunning: true,
            startedAt: start
        )
        #expect(runningJob.formattedElapsed(now: now) == "50s")
        #expect(runningJob.formattedETA(now: now) == "~50s left")
        #expect(ActiveJobState.formatSeconds(3665) == "1h 01m 05s")
    }

    @Test func savedJobLogsRoundTripInTempDirectory() async throws {
        let fm = FileManager.default
        let tempDrive = fm.temporaryDirectory.appendingPathComponent("YesRestoreTestDrive-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDrive, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDrive) }

        let service = AuditAndSyncService()
        let savedURL = try #require(
            await service.saveJobLog(
                title: "TDM Restore -> disk5",
                lines: ["=== Test ===", "[DONE] OK"],
                toDrive: tempDrive.path
            )
        )
        #expect(fm.fileExists(atPath: savedURL.path))

        let logs = await service.listSavedJobLogs(inDrive: tempDrive.path)
        #expect(logs.contains(where: { $0.fileURL.standardizedFileURL == savedURL.standardizedFileURL }))

        let content = await service.readJobLog(at: savedURL)
        #expect(content.contains("[DONE] OK"))
    }

    @Test func imageLibraryRenameAndDeleteWorkInTempDirectory() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("YesRestoreImgTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let dmgURL = tempDir.appendingPathComponent("Original.dmg")
        let jsonURL = tempDir.appendingPathComponent("Original.json")
        try Data("fake-dmg".utf8).write(to: dmgURL)
        try Data("{}".utf8).write(to: jsonURL)

        let item = OSImageItem(
            id: dmgURL.path,
            fileURL: dmgURL,
            fileName: "Original.dmg",
            sizeBytes: 8,
            modifiedDate: nil,
            manifest: nil,
            inferredOSName: "macOS",
            inferredOSMajor: 0,
            isUnusedByCatalog: true
        )

        let service = ImageLibraryAndDownloaderService()
        let renamedURL = try await service.renameImage(item, to: "Renamed_Sequoia")
        #expect(renamedURL.lastPathComponent == "Renamed_Sequoia.dmg")
        #expect(fm.fileExists(atPath: renamedURL.path))
        #expect(fm.fileExists(atPath: tempDir.appendingPathComponent("Renamed_Sequoia.json").path))

        let renamedItem = OSImageItem(
            id: renamedURL.path,
            fileURL: renamedURL,
            fileName: renamedURL.lastPathComponent,
            sizeBytes: 8,
            modifiedDate: nil,
            manifest: nil,
            inferredOSName: "Sequoia",
            inferredOSMajor: 15,
            isUnusedByCatalog: false
        )
        try await service.deleteImage(renamedItem)
        #expect(!fm.fileExists(atPath: renamedURL.path))
        #expect(!fm.fileExists(atPath: tempDir.appendingPathComponent("Renamed_Sequoia.json").path))
    }

    @Test func cliNewSubcommandsDryRunAndSafetyChecksPass() async throws {
        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let executor = CommandExecutionService()

        // 1. reset-oobe MUST refuse Host root volume (/)
        let rootBlockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "reset-oobe", "--volume", "/", "--dry-run"]
        ) { _ in }
        #expect(rootBlockCode != 0)

        // 2. reset-oobe --dry-run succeeds on a temp volume folder
        let fm = FileManager.default
        let tempVol = fm.temporaryDirectory.appendingPathComponent("YesRestoreOOBETest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempVol.appendingPathComponent("private/var/db"), withIntermediateDirectories: true)
        let marker = tempVol.appendingPathComponent("private/var/db/.AppleSetupDone")
        try Data().write(to: marker)
        defer { try? fm.removeItem(at: tempVol) }

        let oobeCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "reset-oobe", "--volume", tempVol.path, "--dry-run"]
        ) { _ in }
        #expect(oobeCode == 0)
        // Dry-run must NOT delete the actual file
        #expect(fm.fileExists(atPath: marker.path))

        // 3. recompress --dry-run succeeds on a temp DMG
        let fakeDMG = tempVol.appendingPathComponent("Sample.dmg")
        try Data("dmg".utf8).write(to: fakeDMG)
        let recompressCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "recompress", "--image", fakeDMG.path, "--format", "ULFO", "--dry-run"]
        ) { _ in }
        #expect(recompressCode == 0)
    }

    // MARK: - USB-C DFU, Locked TDM Erase & Parallelism Tests

    @Test func fileVaultLockedVolumeDetectionWorks() {
        // Explicit Locked flag
        let lockedFlag = DiskDiscoveryService.detectFileVaultLock(inVolumeInfo: [
            "FileVault": true,
            "Locked": true,
            "MountPoint": ""
        ])
        #expect(lockedFlag.isEncrypted == true)
        #expect(lockedFlag.isLocked == true)

        // Encrypted & unmounted APFS volume (typical locked TDM SSD without password)
        let encryptedUnmounted = DiskDiscoveryService.detectFileVaultLock(inVolumeInfo: [
            "Encryption": true,
            "MountPoint": ""
        ])
        #expect(encryptedUnmounted.isEncrypted == true)
        #expect(encryptedUnmounted.isLocked == true)

        // Encrypted but already unlocked & mounted
        let unlockedMounted = DiskDiscoveryService.detectFileVaultLock(inVolumeInfo: [
            "FileVault": true,
            "Locked": false,
            "MountPoint": "/Volumes/Macintosh HD"
        ])
        #expect(unlockedMounted.isEncrypted == true)
        #expect(unlockedMounted.isLocked == false)

        // Unencrypted standard volume
        let unencrypted = DiskDiscoveryService.detectFileVaultLock(inVolumeInfo: [
            "FileVault": false,
            "Encryption": false,
            "MountPoint": "/Volumes/Macintosh HD"
        ])
        #expect(unencrypted.isEncrypted == false)
        #expect(unencrypted.isLocked == false)
    }

    @Test func usbDFUParserDetectsDFUAndRecoveryDevices() throws {
        // 1. Native ioreg -p IOUSB output: detects 0x1227 (DFU) and 0x1281 (Recovery), ignores host internal 0x12AC
        let sampleIOReg = """
        +-o Apple T2 Controller@80200000  <class IOUSBHostDevice>
          {
            "idVendor" = 1452
            "idProduct" = 4780
            "USB Product Name" = "Apple T2 Controller"
            "locationID" = 2149580800
          }
        +-o Apple Mobile Device (DFU Mode)@01100000  <class IOUSBHostDevice>
          {
            "idVendor" = 1452
            "idProduct" = 4647
            "USB Product Name" = "Apple Mobile Device (DFU Mode)"
            "USB Serial Number" = "CPID:8012 CPRV:10 CPFM:03 SCEP:01 BDID:04 ECID:0011223344556677 IBFL:3D"
            "locationID" = 17825792
          }
        +-o Apple Mobile Device (Recovery Mode)@02100000  <class IOUSBHostDevice>
          {
            "idVendor" = 1452
            "idProduct" = 4737
            "USB Product Name" = "Apple Mobile Device (Recovery Mode)"
            "USB Serial Number" = "SDOM:01 CPID:8012 ECID:AABBCCDDEEFF0011"
            "locationID" = 34603008
          }
        """

        let ioDevices = USBDFUDeviceService.parseIORegUSBOutput(sampleIOReg, cfgutilAvailable: true)
        #expect(ioDevices.count == 2)
        #expect(ioDevices[0].mode == .dfu)
        #expect(ioDevices[0].ecid == "0x0011223344556677")
        #expect(ioDevices[0].productIDHex == "0x1227")
        #expect(ioDevices[0].canUseCfgutil == true)
        #expect(ioDevices[1].mode == .recovery)
        #expect(ioDevices[1].ecid == "0xAABBCCDDEEFF0011")
        #expect(ioDevices[1].productIDHex == "0x1281")

        // 2. Apple Configurator cfgutil JSON output
        let cfgJSON = """
        {
          "Command": "list",
          "Output": {
            "0x123456789ABCDEF": {
              "ECID": "0x123456789ABCDEF",
              "Type": "iBridge2,14 (DFU Mode)",
              "locationID": 17825792
            }
          }
        }
        """.data(using: .utf8)!

        let cfgDevices = try #require(USBDFUDeviceService.parseCfgutilJSON(cfgJSON))
        #expect(cfgDevices.count == 1)
        #expect(cfgDevices[0].ecid == "0x123456789ABCDEF")
        #expect(cfgDevices[0].mode == .dfu)
        #expect(cfgDevices[0].canUseCfgutil == true)
    }

    @Test func cliDFUSignalAndLockedTDMEraseDryRunPass() async throws {
        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let executor = CommandExecutionService()

        // 1. USB-C DFU TDM Signal probe dry-run
        let probeState = OSAllocatedUnfairLock(initialState: (sawDone: false, lines: [String]()))
        let probeExit = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "dfu-signal", "--action", "tdm", "--dry-run"]
        ) { event in
            probeState.withLock { state in
                if case .done(let msg) = event {
                    state.sawDone = true
                    state.lines.append(msg)
                } else if case .rawLine(let line) = event {
                    state.lines.append(line)
                }
            }
        }
        let probeResult = probeState.withLock { $0 }
        #expect(probeExit == 0, "lines=\(probeResult.lines)")
        #expect(probeResult.sawDone == true)

        // 2. SSH Bridge TDM Signal dry-run
        let sshState = OSAllocatedUnfairLock(initialState: (sawDone: false, lines: [String]()))
        let sshExit = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "dfu-signal", "--action", "tdm", "--ssh-host", "tech@192.168.1.50", "--dry-run"]
        ) { event in
            sshState.withLock { state in
                if case .done(let msg) = event {
                    state.sawDone = true
                    state.lines.append(msg)
                } else if case .rawLine(let line) = event {
                    state.lines.append(line)
                }
            }
        }
        let sshResult = sshState.withLock { $0 }
        #expect(sshExit == 0, "lines=\(sshResult.lines)")
        #expect(sshResult.sawDone == true)
    }
}
