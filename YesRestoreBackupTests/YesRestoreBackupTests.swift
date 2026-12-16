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

    // MARK: - PDF QC, Space Guard, Audit Filters, Model Hints, ETA, Job Logs, Image Ops & CLI Tests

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

    @Test func auditSummaryStatsModeFilterAndCSVExportWorkAccurately() {
        let now = Date()
        let iso = ISO8601DateFormatter()
        let todayStamp = iso.string(from: now)
        let oldDate = Calendar.current.date(byAdding: .day, value: -15, to: now) ?? now
        let oldStamp = iso.string(from: oldDate)

        let entries: [AuditLogEntry] = [
            AuditLogEntry(id: UUID(), timestamp: todayStamp, mode: "TDM", serial: "C02AAA111111", modelID: "MacBookPro16,1", modelName: "MacBook Pro 16", cpu: "i9", ramGB: "16", ssd: "1TB", smart: "Verified", batteryCycles: "90", image: "Tahoe.dmg", osLabel: "Tahoe", durationSeconds: 200, status: "SUCCESS", notes: "Clean"),
            AuditLogEntry(id: UUID(), timestamp: todayStamp, mode: "Recovery", serial: "C02BBB222222", modelID: "MacBookAir9,1", modelName: "MacBook Air 2020", cpu: "i5", ramGB: "8", ssd: "256GB", smart: "Failing", batteryCycles: "410", image: "Sequoia.dmg", osLabel: "Sequoia", durationSeconds: 100, status: "FAILED", notes: "Bad SSD"),
            AuditLogEntry(id: UUID(), timestamp: oldStamp, mode: "Backup", serial: "Master-Capture", modelID: "x86_64", modelName: "Intel macOS 15.3", cpu: "Intel", ramGB: "0", ssd: "Macintosh HD", smart: "N/A", batteryCycles: "N/A", image: "Sequoia_Master.dmg", osLabel: "Sequoia", durationSeconds: 300, status: "SUCCESS", notes: "Format=ULFO | CLEAN_OOBE=1")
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

        let backupOnly = AuditAndSyncService.filterEntries(entries, searchText: "", statusFilter: .all, modeFilter: .backup, dateFilter: .allTime, now: now)
        #expect(backupOnly.count == 1)
        #expect(backupOnly[0].image == "Sequoia_Master.dmg")

        let tdmOnly = AuditAndSyncService.filterEntries(entries, searchText: "", statusFilter: .all, modeFilter: .tdm, dateFilter: .allTime, now: now)
        #expect(tdmOnly.count == 1)
        #expect(tdmOnly[0].serial == "C02AAA111111")

        let searchNotes = AuditAndSyncService.filterEntries(entries, searchText: "Bad SSD", statusFilter: .all, dateFilter: .allTime, now: now)
        #expect(searchNotes.count == 1)

        let last7 = AuditAndSyncService.filterEntries(entries, searchText: "", statusFilter: .all, dateFilter: .last7Days, now: now)
        #expect(last7.count == 2)

        // CSV formatting round-trip
        let exportedCSV = AuditAndSyncService.formatAuditCSV(entries: backupOnly)
        let reparsed = AuditAndSyncService.parseAuditCSV(exportedCSV)
        #expect(reparsed.count == 1)
        #expect(reparsed[0].mode == "Backup")
        #expect(reparsed[0].notes.contains("CLEAN_OOBE=1"))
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

    @Test func staleStagingFileDetectionAndCleanupWorks() async throws {
        let fm = FileManager.default
        let tempDrive = fm.temporaryDirectory.appendingPathComponent("YesRestoreStaleTest-\(UUID().uuidString)", isDirectory: true)
        let imgsDir = tempDrive.appendingPathComponent("imgs", isDirectory: true)
        try fm.createDirectory(at: imgsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDrive) }

        let goodDMG = imgsDir.appendingPathComponent("Sequoia.dmg")
        try Data(repeating: 0x41, count: 1024).write(to: goodDMG)

        let staleBundle = imgsDir.appendingPathComponent(".yes_stage_1234.sparsebundle", isDirectory: true)
        try fm.createDirectory(at: staleBundle, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 2048).write(to: staleBundle.appendingPathComponent("band0"))

        let staleInstaller = imgsDir.appendingPathComponent(".yes_installer_stage_5678.dmg")
        try Data(repeating: 0x43, count: 512).write(to: staleInstaller)

        let staleRecompress = imgsDir.appendingPathComponent(".Sequoia_recompress_9999.dmg")
        try Data(repeating: 0x44, count: 256).write(to: staleRecompress)

        let detected = ImageLibraryAndDownloaderService.findStaleStagingItems(inDrive: tempDrive.path)
        #expect(detected.urls.count == 3)
        #expect(detected.totalBytes == 2048 + 512 + 256)

        let breakdown = ImageLibraryAndDownloaderService.analyzeDriveStorageSync(inDrive: tempDrive.path, images: [])
        #expect(breakdown.isMounted == true)
        #expect(breakdown.hasStaleStagingFiles == true)
        #expect(breakdown.staleStagingBytes == 2816)

        let service = ImageLibraryAndDownloaderService()
        let cleaned = try await service.cleanStaleStagingFiles(inDrive: tempDrive.path)
        #expect(cleaned.removedCount == 3)
        #expect(cleaned.reclaimedBytes == 2816)
        #expect(fm.fileExists(atPath: goodDMG.path) == true)
        #expect(ImageLibraryAndDownloaderService.findStaleStagingItems(inDrive: tempDrive.path).urls.isEmpty)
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
        #expect(fm.fileExists(atPath: marker.path))

        // 3. recompress --dry-run succeeds on a temp DMG
        let fakeDMG = tempVol.appendingPathComponent("Sample.dmg")
        try Data("dmg".utf8).write(to: fakeDMG)
        let recompressCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "recompress", "--image", fakeDMG.path, "--format", "ULFO", "--dry-run"]
        ) { _ in }
        #expect(recompressCode == 0)

        // 4. backup --clean-oobe --dry-run succeeds and emits clean-OOBE dry-run notice
        let outDMG = tempVol.appendingPathComponent("Captured.dmg")
        let backupState = OSAllocatedUnfairLock(initialState: (sawCleanOOBE: false, sawDone: false))
        let backupCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "backup", "--drive", tempVol.path, "--source", tempVol.path, "--out", outDMG.path, "--format", "ULFO", "--clean-oobe", "--yes", "--dry-run"]
        ) { event in
            backupState.withLock { st in
                switch event {
                case .info(let msg):
                    if msg.contains(".AppleSetupDone") { st.sawCleanOOBE = true }
                case .done:
                    st.sawDone = true
                default:
                    break
                }
            }
        }
        let backupRes = backupState.withLock { $0 }
        #expect(backupCode == 0)
        #expect(backupRes.sawCleanOOBE == true)
        #expect(backupRes.sawDone == true)

        // 5. Usage text advertises v2.1.0 flags and has zero dfu-signal references
        let helpLines = OSAllocatedUnfairLock(initialState: [String]())
        let helpCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "--help"]
        ) { event in
            if case .rawLine(let line) = event {
                helpLines.withLock { $0.append(line) }
            }
        }
        let helpText = helpLines.withLock { $0.joined(separator: "\n") }
        #expect(helpCode == 0)
        #expect(helpText.contains("--verify"))
        #expect(helpText.contains("--no-eject"))
        #expect(helpText.contains("--no-rename"))
        #expect(helpText.contains("--clean-oobe"))
        #expect(!helpText.contains("dfu-signal"))

        // 6. Removed dfu-signal subcommand exits non-zero
        let removedDFUCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "dfu-signal", "--dry-run"]
        ) { _ in }
        #expect(removedDFUCode != 0)
    }

    // MARK: - Locked FileVault Volume Detection Tests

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

    // MARK: - v2.2.0 Master Downloader & Local Installer Workbench Tests

    @Test func masterImageFeedJSONParseAndGenerationWorks() throws {
        // 1. Sample template export when drive has no images
        let sampleJSON = ImageLibraryAndDownloaderService.generateMasterFeedJSON(
            from: [],
            baseURL: "https://nas.local/masters/"
        )
        let sampleData = try #require(sampleJSON.data(using: .utf8))
        let parsedSample = try ImageLibraryAndDownloaderService.parseMasterImageFeedData(sampleData)
        #expect(parsedSample.count == 3)
        #expect(parsedSample[0].osMajor == 26)
        #expect(parsedSample[0].downloadURL == "https://nas.local/masters/Tahoe_26_Intel_Hello.dmg")
        #expect(parsedSample[1].osMajor == 15)
        #expect(parsedSample[2].osMajor == 12)

        // 2. Drive image catalog export preserves SHA-256 and sorts descending by osMajor
        let manifest = OSImageManifest(
            app: AppMetadata.appName,
            author: AppMetadata.author,
            imageName: "Sequoia_15.4_Hello.dmg",
            architecture: "x86_64",
            osName: "Sequoia",
            osVersion: "15.4",
            osMajor: 15,
            osBuild: "24E248",
            sealedSnapshotUUID: "SNAP-1",
            compressionFormat: "ULFO",
            sourceType: "asr-ssv-capture",
            asrScanned: true,
            sizeBytes: 14_500_000_000,
            sha256: "abcdef1234567890",
            createdAt: "2026-12-15T00:00:00Z"
        )
        let driveImage = OSImageItem(
            id: "/Volumes/os/imgs/Sequoia_15.4_Hello.dmg",
            fileURL: URL(fileURLWithPath: "/Volumes/os/imgs/Sequoia_15.4_Hello.dmg"),
            fileName: "Sequoia_15.4_Hello.dmg",
            sizeBytes: 14_500_000_000,
            modifiedDate: nil,
            manifest: manifest,
            inferredOSName: "Sequoia",
            inferredOSMajor: 15,
            isUnusedByCatalog: false
        )
        let driveJSON = ImageLibraryAndDownloaderService.generateMasterFeedJSON(
            from: [driveImage],
            baseURL: "https://shop.example.com/imgs"
        )
        let driveItems = try ImageLibraryAndDownloaderService.parseMasterImageFeedData(try #require(driveJSON.data(using: .utf8)))
        #expect(driveItems.count == 1)
        #expect(driveItems[0].fileName == "Sequoia_15.4_Hello.dmg")
        #expect(driveItems[0].sha256 == "abcdef1234567890")
        #expect(driveItems[0].downloadURL == "https://shop.example.com/imgs/Sequoia_15.4_Hello.dmg")

        // 3. Raw array JSON also parses cleanly
        let rawArrayJSON = """
        [
          {
            "id": "monterey-12",
            "osName": "Monterey",
            "osVersion": "12.7.6",
            "osMajor": 12,
            "fileName": "Monterey.dmg",
            "downloadURL": "https://cdn.example.com/Monterey.dmg"
          }
        ]
        """.data(using: .utf8)!
        let rawParsed = try ImageLibraryAndDownloaderService.parseMasterImageFeedData(rawArrayJSON)
        #expect(rawParsed.count == 1)
        #expect(rawParsed[0].osName == "Monterey")
    }

    @Test func localInstallerInspectionValidatesAppPkgDMGAndRejectsInvalid() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("YesRestoreLocalInst-\(UUID().uuidString)", isDirectory: true)
        let driveInstallersDir = tempRoot.appendingPathComponent("installers", isDirectory: true)
        try fm.createDirectory(at: driveInstallersDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        // Valid .app installer bundle
        let appURL = tempRoot.appendingPathComponent("Install macOS Sequoia.app", isDirectory: true)
        let appResDir = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        try fm.createDirectory(at: appResDir, withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: appResDir.appendingPathComponent("createinstallmedia"))
        let plistDict: NSDictionary = [
            "CFBundleShortVersionString": "15.4",
            "DTSDKBuild": "24E248"
        ]
        plistDict.write(to: appURL.appendingPathComponent("Contents/Info.plist"), atomically: true)

        let inspectedApp = try #require(ImageLibraryAndDownloaderService.inspectLocalInstaller(at: appURL, isUserAdded: true))
        #expect(inspectedApp.sourceKind == .localApp)
        #expect(inspectedApp.osName == "Sequoia")
        #expect(inspectedApp.osMajor == 15)
        #expect(inspectedApp.version == "15.4")
        #expect(inspectedApp.isUserAddedLocal == true)

        // Invalid .app missing createinstallmedia & startosinstall
        let badAppURL = tempRoot.appendingPathComponent("RandomApp.app", isDirectory: true)
        try fm.createDirectory(at: badAppURL.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        #expect(ImageLibraryAndDownloaderService.inspectLocalInstaller(at: badAppURL) == nil)

        // Valid .pkg installer in <drive>/installers/
        let pkgURL = driveInstallersDir.appendingPathComponent("InstallAssistant_15.4_Sequoia.pkg")
        try Data(repeating: 0x50, count: 1024).write(to: pkgURL)
        let inspectedPkg = try #require(ImageLibraryAndDownloaderService.inspectLocalInstaller(at: pkgURL))
        #expect(inspectedPkg.sourceKind == .localPkg)
        #expect(inspectedPkg.osMajor == 15)
        #expect(inspectedPkg.version == "15.4")

        // Valid .dmg installer in <drive>/installers/
        let dmgURL = driveInstallersDir.appendingPathComponent("macOS_Monterey_12.7.6_Installer.dmg")
        try Data(repeating: 0x44, count: 2048).write(to: dmgURL)
        let inspectedDMG = try #require(ImageLibraryAndDownloaderService.inspectLocalInstaller(at: dmgURL))
        #expect(inspectedDMG.sourceKind == .localDMG)
        #expect(inspectedDMG.osMajor == 12)
        #expect(inspectedDMG.version == "12.7.6")

        // Invalid file type rejected
        let txtURL = tempRoot.appendingPathComponent("readme.txt")
        try Data("hello".utf8).write(to: txtURL)
        #expect(ImageLibraryAndDownloaderService.inspectLocalInstaller(at: txtURL) == nil)

        // scanLocalInstallers combines saved paths + <drive>/installers without duplicates
        let service = ImageLibraryAndDownloaderService()
        let scanned = await service.scanLocalInstallers(
            inDrive: tempRoot.path,
            savedPaths: [appURL.path, pkgURL.path]
        )
        let paths = scanned.compactMap(\.localAppPath)
        #expect(paths.contains(appURL.standardizedFileURL.path))
        #expect(paths.contains(pkgURL.standardizedFileURL.path))
        #expect(paths.contains(dmgURL.standardizedFileURL.path))
        #expect(paths.filter { $0 == pkgURL.standardizedFileURL.path }.count == 1)
    }

    @Test func cliMasterDownloaderAndLocalInstallerDryRunPass() async throws {
        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let executor = CommandExecutionService()
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("YesRestoreV22CLI-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // 1. fetch-master --dry-run completes with @@DONE
        let fetchMasterDone = OSAllocatedUnfairLock(initialState: false)
        let fetchMasterCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: [
                "-f", scriptURL.path, "fetch-master",
                "--url", "https://example.com/Sequoia_15_Hello.dmg",
                "--drive", tempDir.path,
                "--dry-run"
            ]
        ) { event in
            if case .done = event { fetchMasterDone.withLock { $0 = true } }
        }
        #expect(fetchMasterCode == 0)
        #expect(fetchMasterDone.withLock { $0 } == true)

        // 2. fetch-installer --dry-run completes with @@DONE
        let fetchInstDone = OSAllocatedUnfairLock(initialState: false)
        let fetchInstCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "fetch-installer", "--version", "15.4", "--dry-run"]
        ) { event in
            if case .done = event { fetchInstDone.withLock { $0 = true } }
        }
        #expect(fetchInstCode == 0)
        #expect(fetchInstDone.withLock { $0 } == true)

        // 3. install-os & create-usb MUST refuse Host internal/boot disk (/dev/disk0) even in --dry-run
        let fakePkg = tempDir.appendingPathComponent("InstallAssistant.pkg")
        try Data("pkg".utf8).write(to: fakePkg)

        let installBlockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "install-os", "--installer", fakePkg.path, "--disk", "/dev/disk0", "--dry-run"]
        ) { _ in }
        #expect(installBlockCode != 0)

        let usbBlockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "create-usb", "--installer", fakePkg.path, "--disk", "/dev/disk0", "--dry-run"]
        ) { _ in }
        #expect(usbBlockCode != 0)

        // 4. --help documents v2.2.0 commands
        let helpLines = OSAllocatedUnfairLock(initialState: [String]())
        let helpCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "--help"]
        ) { event in
            if case .rawLine(let line) = event {
                helpLines.withLock { $0.append(line) }
            }
        }
        let helpText = helpLines.withLock { $0.joined(separator: "\n") }
        #expect(helpCode == 0)
        #expect(helpText.contains("fetch-master"))
        #expect(helpText.contains("fetch-installer"))
        #expect(helpText.contains("install-os"))
        #expect(helpText.contains("--mode gui|cli"))
        #expect(helpText.contains("--volume-name"))
        #expect(helpText.contains("--volume </Volumes/Part>"))
        #expect(helpText.contains("create-usb --installer"))
    }

    @Test func externalHardDriveInstallModesAndPartitionSafetyPass() async throws {
        // 1. ExternalInstallMode covers all 3 external hard drive install modes with non-empty subtitles
        #expect(ExternalInstallMode.allCases.count == 3)
        for mode in ExternalInstallMode.allCases {
            #expect(!mode.rawValue.isEmpty)
            #expect(!mode.subtitle.isEmpty)
        }

        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let executor = CommandExecutionService()
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("YesRestoreExtDrive-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let fakePkg = tempDir.appendingPathComponent("InstallAssistant.pkg")
        try Data("pkg".utf8).write(to: fakePkg)

        // 2. install-os --mode gui and --mode cli MUST refuse Host boot/internal disk (/dev/disk0)
        let guiBlockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "install-os", "--installer", fakePkg.path, "--disk", "/dev/disk0", "--mode", "gui", "--volume-name", "ExtHD", "--dry-run"]
        ) { _ in }
        #expect(guiBlockCode != 0)

        let cliBlockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "install-os", "--installer", fakePkg.path, "--disk", "/dev/disk0", "--mode", "cli", "--volume-name", "ExtHD", "--dry-run"]
        ) { _ in }
        #expect(cliBlockCode != 0)

        // 3. create-usb --volume MUST refuse Host root volume (/)
        let rootVolBlockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "create-usb", "--installer", fakePkg.path, "--volume", "/", "--dry-run"]
        ) { _ in }
        #expect(rootVolBlockCode != 0)

        // 4. create-usb --volume MUST refuse the active imaging drive itself
        let imagingDriveBlockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "create-usb", "--installer", fakePkg.path, "--volume", tempDir.path, "--drive", tempDir.path, "--dry-run"]
        ) { _ in }
        #expect(imagingDriveBlockCode != 0)
    }

    @Test func engineStreamAuditEventAndPrivilegedStderrFilteringWork() {
        let sampleRow = "\"2026-12-16T10:00:00Z\",\"TDM\",\"C02TEST123\",\"MacBookAir8,1\",\"MacBook Air\",\"Intel\",\"0\",\"SSD\",\"Verified\",\"N/A\",\"Sonoma.dmg\",\"Sonoma\",\"120\",\"SUCCESS\",\"T2=1\""
        let parsed = EngineStreamEvent.parse(line: "@@AUDIT|\(sampleRow)")
        #expect(parsed == .auditCSVRow(sampleRow))

        // User clicking Cancel on macOS Admin prompt -> clean warning
        let cancelEvent = CommandExecutionService.formatPrivilegedStderr(
            "0:112: execution error: User canceled. (-128)",
            hadStreamOutput: false
        )
        #expect(cancelEvent == .warning("Administrator authorization cancelled by user."))

        // Redundant AppleScript execution error wrapper after script already streamed output -> suppressed (nil)
        let dupEvent = CommandExecutionService.formatPrivilegedStderr(
            "0:160: execution error: === giant duplicate dump === (1)",
            hadStreamOutput: true
        )
        #expect(dupEvent == nil)

        // Genuine osascript launch failure with zero stream output -> surfaced as error
        let realErr = CommandExecutionService.formatPrivilegedStderr(
            "osascript: unable to authenticate",
            hadStreamOutput: false
        )
        #expect(realErr == .error("osascript: unable to authenticate"))
    }

    @Test func swiftFallbackAuditCSVRowAppendRoundTripsCleanly() async throws {
        let fm = FileManager.default
        let tempDrive = fm.temporaryDirectory.appendingPathComponent("YesRestoreAuditFallback-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDrive, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDrive) }

        let service = AuditAndSyncService()
        let row1 = "\"2026-12-16T10:00:00Z\",\"TDM\",\"SN001\",\"MacBookAir8,1\",\"MacBook Air 2018\",\"Intel\",\"0\",\"251 GB\",\"Verified\",\"N/A\",\"Sonoma.dmg\",\"macOS Sonoma\",\"185\",\"SUCCESS\",\"T2=1\""
        let row2 = "\"2026-12-16T10:15:00Z\",\"TDM\",\"SN002\",\"MacBookPro16,1\",\"MacBook Pro 16\",\"Intel\",\"0\",\"1 TB\",\"Verified\",\"N/A\",\"Sequoia.dmg\",\"macOS Sequoia\",\"210\",\"FAILED\",\"asr error\""

        let ok1 = await service.appendRawAuditCSVRow(row1, toDrive: tempDrive.path)
        let ok2 = await service.appendRawAuditCSVRow(row2, toDrive: tempDrive.path)
        #expect(ok1 == true)
        #expect(ok2 == true)

        let entries = await service.loadAuditHistory(fromDrive: tempDrive.path)
        #expect(entries.count == 2)
        #expect(entries[0].serial == "SN002")
        #expect(entries[0].status == "FAILED")
        #expect(entries[1].serial == "SN001")
        #expect(entries[1].status == "SUCCESS")
    }

    @Test func tdmRestoreV223HardeningAndSyntaxChecksPass() async throws {
        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let scriptSource = try String(contentsOf: scriptURL, encoding: .utf8)

        #expect(scriptSource.contains("ENGINE_VERSION=\"2.2.5\""))
        #expect(scriptSource.contains("whole_disk_node()"))
        #expect(scriptSource.contains("ensure_fresh_apfs_target()"))
        #expect(scriptSource.contains("detach_existing_dmg_attachments()"))
        #expect(scriptSource.contains("resolve_synthesized_apfs_container()"))
        #expect(scriptSource.contains("inspect_dmg_asr_checksum_support()"))
        #expect(scriptSource.contains("prepare_target_for_asr()"))
        #expect(scriptSource.contains("echo \"@@AUDIT|$csv_row\""))
        #expect(scriptSource.contains("--snapshot-uuid)"))
        #expect(scriptSource.contains("--no-personalization"))
        #expect(scriptSource.contains("Skipping Host Preboot Cryptexes copy on Apple Silicon"))
        // Regression guards: never use broken `${var%s*}` and never erase TDM targets as HFS+/JHFS+
        #expect(!scriptSource.contains("%s*}"))
        if let startRange = scriptSource.range(of: "perform_asr_restore() {"),
           let endRange = scriptSource.range(of: "cmd_info() {", range: startRange.upperBound..<scriptSource.endIndex) {
            let restoreFuncBody = String(scriptSource[startRange.lowerBound..<endRange.lowerBound])
            #expect(!restoreFuncBody.contains("eraseDisk JHFS+"))
        } else {
            Issue.record("Could not locate perform_asr_restore() body in macdeploy.sh")
        }

        let executor = CommandExecutionService()
        let syntaxCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-n", scriptURL.path]
        ) { _ in }
        #expect(syntaxCode == 0)

        // Ensure tdm with --snapshot-uuid still blocks Host internal disk (/dev/disk0)
        let blockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "tdm", "--disk", "/dev/disk0", "--model", "MacBookAir8,1", "--snapshot-uuid", "11111111-2222-3333-4444-555555555555", "--yes", "--dry-run"]
        ) { _ in }
        #expect(blockCode != 0)
    }

    @Test func wholeDiskNodeAndContainerResolverNeverTruncateDiskNames() async throws {
        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let executor = CommandExecutionService()

        // Source all functions from macdeploy.sh (excluding the bottom CLI dispatch block)
        let probe = """
        source <(sed '/^if \\[\\[ \\$# -eq 0 \\]\\]; then$/,$d' "\(scriptURL.path)")
        echo "W1=$(whole_disk_node /dev/disk11)"
        echo "W2=$(whole_disk_node /dev/disk11s2)"
        echo "W3=$(whole_disk_node disk4s2)"
        echo "S_BAD=$(resolve_synthesized_apfs_container /dev/di)"
        """
        let linesLock = OSAllocatedUnfairLock(initialState: [String]())
        let rc = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-fc", probe]
        ) { event in
            if case .rawLine(let line) = event {
                linesLock.withLock { $0.append(line) }
            }
        }
        let lines = linesLock.withLock { $0 }
        #expect(rc == 0)
        #expect(lines.contains("W1=/dev/disk11"))
        #expect(lines.contains("W2=/dev/disk11"))
        #expect(lines.contains("W3=/dev/disk4"))
        // Malformed /dev/di must NEVER match the Host Mac boot container!
        #expect(lines.contains("S_BAD="))
    }

    @Test func bashRecoveryEngineAndDeployedLauncherWorkWithoutZsh() async throws {
        let appBundle = Bundle(for: AppController.self)
        let recoveryURL = try #require(appBundle.url(forResource: "recovery_restore", withExtension: "sh"))
        let recoverySource = try String(contentsOf: recoveryURL, encoding: .utf8)

        #expect(recoverySource.hasPrefix("#!/bin/bash"))
        #expect(recoverySource.contains("ENGINE_VERSION=\"2.2.5\""))
        #expect(!recoverySource.hasPrefix("#!/bin/zsh"))
        #expect(!recoverySource.contains("exec /bin/zsh"))
        #expect(!recoverySource.contains("${0:A"))

        let executor = CommandExecutionService()
        // Syntax check under pure /bin/bash
        let syntaxCode = await executor.runUnprivileged(
            executable: "/bin/bash",
            arguments: ["--noprofile", "--norc", "-n", recoveryURL.path]
        ) { _ in }
        #expect(syntaxCode == 0)

        // Run `info` subcommand under pure /bin/bash
        let infoLines = OSAllocatedUnfairLock(initialState: [String]())
        let infoCode = await executor.runUnprivileged(
            executable: "/bin/bash",
            arguments: ["--noprofile", "--norc", recoveryURL.path, "info"]
        ) { event in
            if case .rawLine(let line) = event {
                infoLines.withLock { $0.append(line) }
            }
        }
        #expect(infoCode == 0)
        #expect(infoLines.withLock { $0 }.contains(where: { $0.contains("Intel Recovery Engine (Bash)") }))

        // Verify deployed launcher uses #!/bin/bash and falls back to recovery_restore.sh
        let fm = FileManager.default
        let tempDrive = fm.temporaryDirectory.appendingPathComponent("YesRestoreDeployBash-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDrive, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDrive) }

        let auditService = AuditAndSyncService()
        _ = try await auditService.deployToDrive(targetDrivePath: tempDrive.path)
        let launcherURL = tempDrive.appendingPathComponent("macdeploy")
        let launcherSource = try String(contentsOf: launcherURL, encoding: .utf8)
        #expect(launcherSource.hasPrefix("#!/bin/bash"))
        #expect(launcherSource.contains("recovery_restore.sh"))
        #expect(!launcherSource.contains("${0:A:h}"))

        let launcherSyntax = await executor.runUnprivileged(
            executable: "/bin/bash",
            arguments: ["--noprofile", "--norc", "-n", launcherURL.path]
        ) { _ in }
        #expect(launcherSyntax == 0)
    }
}
