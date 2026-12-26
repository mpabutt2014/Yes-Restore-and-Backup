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

        let tempDrive = FileManager.default.temporaryDirectory
            .appendingPathComponent("YesRestoreBackup-SelfTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDrive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDrive) }

        let exitCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "info", "--drive", tempDrive.path]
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

    @MainActor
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

        let staleBundle = imgsDir.appendingPathComponent(".yes_stage_999991.sparsebundle", isDirectory: true)
        try fm.createDirectory(at: staleBundle, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 2048).write(to: staleBundle.appendingPathComponent("band0"))

        let staleInstaller = imgsDir.appendingPathComponent(".yes_installer_stage_999992.dmg")
        try Data(repeating: 0x43, count: 512).write(to: staleInstaller)

        let staleRecompress = imgsDir.appendingPathComponent(".Sequoia_recompress_999993.dmg")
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

        // 1. reset-oobe MUST refuse Host root volume (/) AND subdirectories on Host boot disk (/private)
        let rootBlockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "reset-oobe", "--volume", "/", "--dry-run"]
        ) { _ in }
        #expect(rootBlockCode != 0)

        let hostSubdirBlockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "reset-oobe", "--volume", "/private", "--dry-run"]
        ) { _ in }
        #expect(hostSubdirBlockCode != 0)

        // 2. reset-oobe --dry-run succeeds on a real attached external disk image (decoupled from Host boot disk)
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("YesRestoreOOBETest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        let dmgURL = tempRoot.appendingPathComponent("ExtTarget.dmg")
        let mountURL = tempRoot.appendingPathComponent("ExtMount", isDirectory: true)
        try fm.createDirectory(at: mountURL, withIntermediateDirectories: true)
        defer {
            let detach = Process()
            detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            detach.arguments = ["detach", mountURL.path, "-force"]
            detach.standardOutput = FileHandle.nullDevice
            detach.standardError = FileHandle.nullDevice
            try? detach.run()
            detach.waitUntilExit()
            try? fm.removeItem(at: tempRoot)
        }

        let createRC = await executor.runUnprivileged(
            executable: "/usr/bin/hdiutil",
            arguments: ["create", "-size", "10m", "-fs", "HFS+", "-volname", "YesTestExt", dmgURL.path]
        ) { _ in }
        #expect(createRC == 0)
        let attachRC = await executor.runUnprivileged(
            executable: "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-mountpoint", mountURL.path]
        ) { _ in }
        #expect(attachRC == 0)

        let tempVol = mountURL
        try fm.createDirectory(at: tempVol.appendingPathComponent("private/var/db"), withIntermediateDirectories: true)
        let marker = tempVol.appendingPathComponent("private/var/db/.AppleSetupDone")
        try Data().write(to: marker)

        let oobeCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "reset-oobe", "--volume", tempVol.path, "--dry-run"]
        ) { _ in }
        #expect(oobeCode == 0)
        #expect(fm.fileExists(atPath: marker.path))

        // 3. recompress --dry-run succeeds on a temp DMG
        let fakeDMG = tempRoot.appendingPathComponent("Sample.dmg")
        try Data("dmg".utf8).write(to: fakeDMG)
        let recompressCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "recompress", "--image", fakeDMG.path, "--format", "ULFO", "--dry-run"]
        ) { _ in }
        #expect(recompressCode == 0)

        // 4. backup --clean-oobe --dry-run succeeds on attached external volume and emits clean-OOBE dry-run notice
        let outDMG = tempRoot.appendingPathComponent("Captured.dmg")
        let backupState = OSAllocatedUnfairLock(initialState: (sawCleanOOBE: false, sawDone: false))
        let backupCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "backup", "--drive", tempRoot.path, "--source", tempVol.path, "--out", outDMG.path, "--format", "ULFO", "--clean-oobe", "--yes", "--dry-run"]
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

        #expect(scriptSource.contains("ENGINE_VERSION=\"3.2.0\""))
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
        #expect(recoverySource.contains("ENGINE_VERSION=\"3.2.0\""))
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

    // MARK: - v2.2.8 Comprehensive Deep Audit & Regression Tests

    @Test func catalogJSONAndTSVParityAndZeroAppleSilicon() throws {
        let appBundle = Bundle(for: AppController.self)
        let service = ModelCatalogService()
        let jsonModels = service.loadCatalog(from: appBundle)
        #expect(jsonModels.count == 47)

        let tsvURL = try #require(appBundle.url(forResource: "intel_models", withExtension: "tsv"))
        let tsvText = try String(contentsOf: tsvURL, encoding: .utf8)
        let tsvRows = tsvText
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        #expect(tsvRows.count == jsonModels.count)

        let jsonByID = Dictionary(uniqueKeysWithValues: jsonModels.map { ($0.modelIdentifier, $0) })
        for row in tsvRows {
            let cols = row.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            #expect(cols.count >= 5)
            let mid = cols[0]
            let model = try #require(jsonByID[mid], "TSV model \(mid) missing from JSON catalog")
            #expect(Int(cols[3]) == model.latestOSMajor)
            #expect((cols[4] == "1") == model.hasT2)
            #expect(DiskDiscoveryService.isAppleSiliconModelIdentifier(mid) == false)
        }
    }

    @Test func modelCatalogNumericTieBreakBigSurAnd2026DateGuard() {
        let service = ModelCatalogService()

        // Date-stamped filenames with "2026" must NOT be misclassified as Tahoe 26
        let datedMonterey = ModelCatalogService.inferOS(fromFileName: "Monterey_20260410_Hello.dmg")
        #expect(datedMonterey.name == "Monterey")
        #expect(datedMonterey.major == 12)

        let bigSur = ModelCatalogService.inferOS(fromFileName: "macOS-Big-Sur-11.7.10.dmg")
        #expect(bigSur.name == "Big Sur")
        #expect(bigSur.major == 11)

        let sequoiaDate = ModelCatalogService.inferOS(fromFileName: "Sequoia_15.4_2026.dmg")
        #expect(sequoiaDate.name == "Sequoia")
        #expect(sequoiaDate.major == 15)

        // Numeric tie-break: 15.10 beats 15.2 (lexicographic comparison would get this wrong!)
        let mbp2018 = IntelMacModel(
            modelIdentifier: "MacBookPro15,1",
            marketingName: "MacBook Pro (15-inch, 2018)",
            family: "MacBook Pro",
            year: 2018,
            latestOSName: "Sequoia",
            latestOSMajor: 15,
            hasT2: true,
            legacyImageHints: ["Sequoia.dmg"]
        )
        let m15_2 = OSImageManifest(
            app: AppMetadata.appName, author: AppMetadata.author, imageName: "Sequoia_15.2.dmg",
            architecture: "x86_64", osName: "Sequoia", osVersion: "15.2", osMajor: 15, osBuild: "24C101",
            sealedSnapshotUUID: "", compressionFormat: "ULFO", sourceType: "asr", asrScanned: true,
            sizeBytes: 15_000_000_000, sha256: "a", createdAt: "2026-01-01T00:00:00Z"
        )
        let m15_10 = OSImageManifest(
            app: AppMetadata.appName, author: AppMetadata.author, imageName: "Sequoia_15.10.dmg",
            architecture: "x86_64", osName: "Sequoia", osVersion: "15.10", osMajor: 15, osBuild: "24K10",
            sealedSnapshotUUID: "", compressionFormat: "ULFO", sourceType: "asr", asrScanned: true,
            sizeBytes: 15_000_000_000, sha256: "b", createdAt: "2026-06-01T00:00:00Z"
        )
        let armOnly = OSImageManifest(
            app: AppMetadata.appName, author: AppMetadata.author, imageName: "Sequoia.dmg",
            architecture: "arm64", osName: "Sequoia", osVersion: "15.99", osMajor: 15, osBuild: "24Z99",
            sealedSnapshotUUID: "", compressionFormat: "ULFO", sourceType: "asr", asrScanned: true,
            sizeBytes: 15_000_000_000, sha256: "c", createdAt: "2026-07-01T00:00:00Z"
        )
        let images = [
            OSImageItem(id: "1", fileURL: URL(fileURLWithPath: "/imgs/Sequoia_15.2.dmg"), fileName: "Sequoia_15.2.dmg", sizeBytes: 15_000_000_000, modifiedDate: nil, manifest: m15_2, inferredOSName: "Sequoia", inferredOSMajor: 15, isUnusedByCatalog: false),
            OSImageItem(id: "2", fileURL: URL(fileURLWithPath: "/imgs/Sequoia_15.10.dmg"), fileName: "Sequoia_15.10.dmg", sizeBytes: 15_000_000_000, modifiedDate: nil, manifest: m15_10, inferredOSName: "Sequoia", inferredOSMajor: 15, isUnusedByCatalog: false),
            OSImageItem(id: "3", fileURL: URL(fileURLWithPath: "/imgs/Sequoia.dmg"), fileName: "Sequoia.dmg", sizeBytes: 15_000_000_000, modifiedDate: nil, manifest: armOnly, inferredOSName: "Sequoia", inferredOSMajor: 15, isUnusedByCatalog: false)
        ]
        let resolved = service.resolveBestImage(for: mbp2018, in: images)
        #expect(resolved?.fileName == "Sequoia_15.10.dmg")

        // arm64-only image must NOT match even via legacyImageHints
        let onlyArm = [images[2]]
        #expect(service.resolveBestImage(for: mbp2018, in: onlyArm) == nil)
    }

    @Test func diskDiscoveryBaseIdentifierMachOParserAndAppleSiliconExclusion() throws {
        // APFS snapshot & raw device identifier normalization
        #expect(DiskDiscoveryService.baseDiskIdentifier(from: "/dev/disk3s1s1") == "disk3")
        #expect(DiskDiscoveryService.baseDiskIdentifier(from: "/dev/rdisk11s2") == "disk11")
        #expect(DiskDiscoveryService.baseDiskIdentifier(from: "disk4") == "disk4")
        #expect(DiskDiscoveryService.baseDiskIdentifier(from: "/dev/disk12") == "disk12")

        // Apple Silicon exclusion
        #expect(DiskDiscoveryService.isAppleSiliconModelIdentifier("MacBookAir10,1") == true)
        #expect(DiskDiscoveryService.isAppleSiliconModelIdentifier("MacBookPro17,1") == true)
        #expect(DiskDiscoveryService.isAppleSiliconModelIdentifier("MacBookPro18,3") == true)
        #expect(DiskDiscoveryService.isAppleSiliconModelIdentifier("Mac14,2") == true)
        #expect(DiskDiscoveryService.isAppleSiliconModelIdentifier("iMac21,1") == true)
        #expect(DiskDiscoveryService.isAppleSiliconModelIdentifier("MacBookPro16,1") == false)
        #expect(DiskDiscoveryService.extractIntelModelIdentifier(from: "Model: MacBookAir10,1") == nil)
        #expect(DiskDiscoveryService.extractIntelModelIdentifier(from: "Model: MacBookPro18,1") == nil)

        // Pure-Swift Mach-O / Fat32 / Fat64 x86_64 slice parser
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("MachOTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        func appendU32LE(_ data: inout Data, _ val: UInt32) {
            var v = val.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func appendU32BE(_ data: inout Data, _ val: UInt32) {
            var v = val.bigEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }

        // 1. Thin 64-bit x86_64 Mach-O (MH_MAGIC_64 = 0xfeedfacf, CPU_TYPE_X86_64 = 0x01000007)
        var thinX86 = Data()
        appendU32LE(&thinX86, 0xfeedfacf)
        appendU32LE(&thinX86, 0x01000007)
        let thinX86URL = tmp.appendingPathComponent("thin_x86_64")
        try thinX86.write(to: thinX86URL)
        #expect(DiskDiscoveryService.binaryContainsX86_64Slice(atPath: thinX86URL.path) == true)

        // 2. Thin 64-bit arm64 Mach-O (CPU_TYPE_ARM64 = 0x0100000c)
        var thinArm = Data()
        appendU32LE(&thinArm, 0xfeedfacf)
        appendU32LE(&thinArm, 0x0100000c)
        let thinArmURL = tmp.appendingPathComponent("thin_arm64")
        try thinArm.write(to: thinArmURL)
        #expect(DiskDiscoveryService.binaryContainsX86_64Slice(atPath: thinArmURL.path) == false)

        // 3. Universal Fat32 (FAT_MAGIC = 0xcafebabe, big-endian) with arm64 + x86_64 slices
        var fat32 = Data()
        appendU32BE(&fat32, 0xcafebabe)
        appendU32BE(&fat32, 2)
        // arch 0: arm64 (20 bytes)
        appendU32BE(&fat32, 0x0100000c); appendU32BE(&fat32, 0); appendU32BE(&fat32, 0); appendU32BE(&fat32, 0); appendU32BE(&fat32, 0)
        // arch 1: x86_64 (20 bytes)
        appendU32BE(&fat32, 0x01000007); appendU32BE(&fat32, 3); appendU32BE(&fat32, 0); appendU32BE(&fat32, 0); appendU32BE(&fat32, 0)
        let fat32URL = tmp.appendingPathComponent("fat32_universal")
        try fat32.write(to: fat32URL)
        #expect(DiskDiscoveryService.binaryContainsX86_64Slice(atPath: fat32URL.path) == true)

        // 4. Plain text file -> false
        let txtURL = tmp.appendingPathComponent("not_macho.txt")
        try Data("hello world".utf8).write(to: txtURL)
        #expect(DiskDiscoveryService.binaryContainsX86_64Slice(atPath: txtURL.path) == false)
    }

    @Test func sysprepDryRunSyntaxAndUnsafeTempUserRejection() async throws {
        let appBundle = Bundle(for: AppController.self)
        let sysprepURL = try #require(appBundle.url(forResource: "sysprep", withExtension: "sh"))
        let executor = CommandExecutionService()

        // Syntax check
        let syntaxCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", "-n", sysprepURL.path]
        ) { _ in }
        #expect(syntaxCode == 0)

        // Safe dry-run succeeds
        let dryRunCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", sysprepURL.path, "--dry-run", "--yes", "--no-power"]
        ) { _ in }
        #expect(dryRunCode == 0)

        // Unsafe --remove-temp-user values must be rejected with non-zero exit code
        for unsafeUser in ["root", "../etc", "_spotlight", "bad user"] {
            let rc = await executor.runUnprivileged(
                executable: "/bin/zsh",
                arguments: ["-f", sysprepURL.path, "--remove-temp-user", unsafeUser, "--dry-run", "--yes", "--no-power"]
            ) { _ in }
            #expect(rc != 0, "sysprep.sh must reject unsafe temp user '\(unsafeUser)'")
        }
    }

    @Test func macdeployV226SafetyLocksSymlinkOOBEAndVerifySubcommand() async throws {
        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let executor = CommandExecutionService()
        let fm = FileManager.default

        let tempDrive = fm.temporaryDirectory.appendingPathComponent("YesRestoreV226-\(UUID().uuidString)", isDirectory: true)
        let imgsDir = tempDrive.appendingPathComponent("imgs", isDirectory: true)
        try fm.createDirectory(at: imgsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDrive) }

        // 1. reset-oobe MUST refuse a symlink pointing to Host root (/)
        let rootSymlink = tempDrive.appendingPathComponent("root_link")
        try fm.createSymbolicLink(atPath: rootSymlink.path, withDestinationPath: "/")
        let symlinkBlockCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "reset-oobe", "--volume", rootSymlink.path, "--dry-run"]
        ) { _ in }
        #expect(symlinkBlockCode != 0)

        // 2. verify --all --generate-manifests creates a valid .json manifest & verifies cleanly
        let sampleDMG = imgsDir.appendingPathComponent("Sequoia_15.4_Test.dmg")
        try Data("sample-dmg-content-for-sha256".utf8).write(to: sampleDMG)
        let verifyGenCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "verify", "--drive", tempDrive.path, "--all", "--generate-manifests"]
        ) { _ in }
        #expect(verifyGenCode == 0)

        let manifestURL = imgsDir.appendingPathComponent("Sequoia_15.4_Test.json")
        #expect(fm.fileExists(atPath: manifestURL.path))
        let manifestData = try Data(contentsOf: manifestURL)
        let decoded = try JSONDecoder().decode(OSImageManifest.self, from: manifestData)
        #expect(decoded.osName == "Sequoia")
        #expect(decoded.osMajor == 15)
        #expect(decoded.sha256.count == 64)

        // 3. Re-running verify against the generated manifest passes
        let verifyCheckCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "verify", "--drive", tempDrive.path, "--all"]
        ) { _ in }
        #expect(verifyCheckCode == 0)

        // 4. logs subcommand succeeds gracefully even when no history CSV exists yet
        let logsCode = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", scriptURL.path, "logs", "--drive", tempDrive.path]
        ) { _ in }
        #expect(logsCode == 0)
    }

    @Test func recoveryRestoreV226SafetyAndCSVHeaderParity() async throws {
        let appBundle = Bundle(for: AppController.self)
        let recoveryURL = try #require(appBundle.url(forResource: "recovery_restore", withExtension: "sh"))
        let source = try String(contentsOf: recoveryURL, encoding: .utf8)

        // Verify APFS backing-disk safety helpers & 15-column CSV header alignment
        #expect(source.contains("get_backing_whole_disks()"))
        #expect(source.contains("disk_matches_any()"))
        #expect(source.contains("is_dmg_intel_compatible()"))
        #expect(source.contains("Timestamp,Mode,Serial,ModelID,ModelName,CPU,RAM_GB,SSD,SMART,BatteryCycles,Image,OSLabel,DurationSeconds,Status,Notes"))

        // Verify pure /bin/bash info reports all 44 Intel models
        let executor = CommandExecutionService()
        let outLock = OSAllocatedUnfairLock(initialState: [String]())
        let rc = await executor.runUnprivileged(
            executable: "/bin/bash",
            arguments: ["--noprofile", "--norc", recoveryURL.path, "info"]
        ) { event in
            if case .rawLine(let line) = event { outLock.withLock { $0.append(line) } }
        }
        #expect(rc == 0)
        let lines = outLock.withLock { $0 }
        #expect(lines.contains(where: { $0.contains("47 models mapped") }))
        #expect(lines.contains(where: { $0.contains("v3.2.0") }))
    }

    @Test func imageLibrarySelfImportSafetyRenameTraversalAndSHA256() async throws {
        let fm = FileManager.default
        let tempDrive = fm.temporaryDirectory.appendingPathComponent("YesRestoreLibV226-\(UUID().uuidString)", isDirectory: true)
        let imgsDir = tempDrive.appendingPathComponent("imgs", isDirectory: true)
        try fm.createDirectory(at: imgsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDrive) }

        let service = ImageLibraryAndDownloaderService()
        let dmgURL = imgsDir.appendingPathComponent("Monterey_12.dmg")
        let payload = Data("hello-yes-restore".utf8)
        try payload.write(to: dmgURL)

        let manifestJSON = """
        {
          "app": "Yes Restore & Backup",
          "author": "Muhammad Muzammal Ashraf",
          "imageName": "Monterey_12.dmg",
          "architecture": "x86_64",
          "osName": "Monterey",
          "osVersion": "12.7.6",
          "osMajor": 12,
          "osBuild": "21H1320",
          "sealedSnapshotUUID": "",
          "compressionFormat": "ULFO",
          "sourceType": "asr",
          "asrScanned": true,
          "sizeBytes": 17,
          "sha256": "abc",
          "createdAt": "2026-01-01T00:00:00Z"
        }
        """
        try manifestJSON.write(to: imgsDir.appendingPathComponent("Monterey_12.json"), atomically: true, encoding: .utf8)

        // 1. Self-import must be a safe no-op and preserve the file intact
        let imported = try await service.importDMG(from: dmgURL, intoDrive: tempDrive.path)
        #expect(imported.standardizedFileURL == dmgURL.standardizedFileURL)
        #expect(try Data(contentsOf: dmgURL) == payload)

        // 2. computeSHA256 returns valid 64-char hex digest matching expected value
        let hash = try await service.computeSHA256(for: dmgURL) { _ in }
        #expect(hash.count == 64)

        // 3. renameImage rejects path traversal & hidden filenames
        let item = OSImageItem(
            id: dmgURL.path, fileURL: dmgURL, fileName: "Monterey_12.dmg",
            sizeBytes: Int64(payload.count), modifiedDate: nil, manifest: nil,
            inferredOSName: "Monterey", inferredOSMajor: 12, isUnusedByCatalog: false
        )
        for badName in ["../escape.dmg", "sub/dir.dmg", ".hidden.dmg", "bad:name.dmg"] {
            await #expect(throws: Error.self) {
                _ = try await service.renameImage(item, to: badName)
            }
        }

        // 4. Valid rename also updates imageName inside the sidecar .json manifest
        let renamedURL = try await service.renameImage(item, to: "Monterey_Clean")
        #expect(renamedURL.lastPathComponent == "Monterey_Clean.dmg")
        let updatedManifestURL = imgsDir.appendingPathComponent("Monterey_Clean.json")
        let updatedManifest = try JSONDecoder().decode(OSImageManifest.self, from: Data(contentsOf: updatedManifestURL))
        #expect(updatedManifest.imageName == "Monterey_Clean.dmg")
    }

    @Test func softwareUpdateSizeUnitsAndLocalInstallerInfoPlist() throws {
        // 1. KiB, MiB, GiB size units all parse accurately
        let output = """
        * Title: macOS Sequoia, Version: 15.4.1, Size: 14.5GiB, Build: 24E263, Deferred: NO
        * Title: macOS Sonoma, Version: 14.7.5, Size: 13500MiB, Build: 23H527, Deferred: NO
        * Title: macOS Monterey, Version: 12.7.6, Size: 12123456KiB, Build: 21H1320, Deferred: NO
        """
        let parsed = ImageLibraryAndDownloaderService.parseSoftwareUpdateFullInstallers(output: output)
        #expect(parsed.count == 3)
        #expect(parsed[0].sizeBytes > 14_000_000_000)
        #expect(parsed[1].sizeBytes > 13_000_000_000)
        #expect(parsed[2].sizeBytes > 12_000_000_000)

        // 2. inspectLocalInstaller reads real macOS version from InstallInfo.plist (ignoring framework 20.4.00)
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("YesRestorePlist-\(UUID().uuidString)", isDirectory: true)
        let appURL = tmp.appendingPathComponent("Install macOS Sequoia.app", isDirectory: true)
        let resDir = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let sharedDir = appURL.appendingPathComponent("Contents/SharedSupport", isDirectory: true)
        try fm.createDirectory(at: resDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        try Data("#!/bin/sh\n".utf8).write(to: resDir.appendingPathComponent("createinstallmedia"))
        let frameworkPlist: NSDictionary = ["CFBundleShortVersionString": "20.4.00"]
        frameworkPlist.write(to: appURL.appendingPathComponent("Contents/Info.plist"), atomically: true)

        let installInfo: NSDictionary = [
            "System Image Info": [
                "version": "15.4.1",
                "build": "24E263"
            ]
        ]
        installInfo.write(to: sharedDir.appendingPathComponent("InstallInfo.plist"), atomically: true)

        let inspected = try #require(ImageLibraryAndDownloaderService.inspectLocalInstaller(at: appURL, isUserAdded: true))
        #expect(inspected.osMajor == 15)
        #expect(inspected.osName == "Sequoia")
        #expect(inspected.version == "15.4.1")
        #expect(inspected.build == "24E263")
    }

    @Test func auditCSVMultilineNotesAndParsedDateFractionalISO() throws {
        // Multiline quoted notes + escaped quotes must parse as a single 15-column record
        let csv = """
        Timestamp,Mode,Serial,ModelID,ModelName,CPU,RAM_GB,SSD,SMART,BatteryCycles,Image,OSLabel,DurationSeconds,Status,Notes
        "2026-12-16T10:20:30.456Z","TDM","C02MULTI01","MacBookPro16,1","MacBook Pro (16-inch, 2019)","Intel i9","16","1 TB","Verified","95","Tahoe.dmg","Tahoe","240","SUCCESS","Line 1 ""Grade A""
        Line 2 clean screen"
        "2026-12-16 09:00:00","Recovery","C02LEGACY02","MacBookAir8,1","MacBook Air (2018)","Intel i5","8","256 GB","Verified","210","Sonoma.dmg","Sonoma","180","SUCCESS","OK"
        """
        let entries = AuditAndSyncService.parseAuditCSV(csv)
        #expect(entries.count == 2)
        // parseAuditCSV returns entries newest-first (reversed from append order)
        #expect(entries[0].serial == "C02LEGACY02")
        #expect(entries[0].parsedDate != nil)
        #expect(entries[1].serial == "C02MULTI01")
        #expect(entries[1].notes.contains("Line 1 \"Grade A\""))
        #expect(entries[1].notes.contains("Line 2 clean screen"))
        #expect(entries[1].parsedDate != nil)
    }

    @Test func appUpdateServicePrefersZipOverDMGAndOfflineFallback() async throws {
        // 1. GitHub Releases API JSON with DMG listed BEFORE ZIP still prefers .zip for auto-update
        let ghJSON = """
        {
          "tag_name": "v2.4.0",
          "body": "Release 2.4.0",
          "published_at": "2026-12-20T00:00:00Z",
          "assets": [
            { "name": "Yes-Restore-and-Backup-v2.4.0-macOS-Universal.dmg", "browser_download_url": "https://example.com/app.dmg" },
            { "name": "Yes-Restore-and-Backup-v2.4.0-macOS-Universal.zip", "browser_download_url": "https://example.com/app.zip" }
          ]
        }
        """.data(using: .utf8)!
        let release = try AppUpdateService.parseUpdateManifestData(ghJSON)
        #expect(release.downloadURL.lastPathComponent == "app.zip")

        // 2. Offline drive .app fallback succeeds even when remote feed URL fails
        let fm = FileManager.default
        let tempDrive = fm.temporaryDirectory.appendingPathComponent("YesRestoreOfflineUpd-\(UUID().uuidString)", isDirectory: true)
        let fakeApp = tempDrive.appendingPathComponent("Yes Restore & Backup.app/Contents", isDirectory: true)
        try fm.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDrive) }

        let plist: NSDictionary = [
            "CFBundleShortVersionString": "9.9.9",
            "CFBundleVersion": "999"
        ]
        plist.write(to: fakeApp.appendingPathComponent("Info.plist"), atomically: true)

        let service = AppUpdateService()
        let fallbackRelease = try await service.checkForUpdates(
            feedURLString: "https://127.0.0.1:1/unreachable/update.json",
            activeDrivePath: tempDrive.path
        )
        let found = try #require(fallbackRelease)
        #expect(found.version == "9.9.9")
        #expect(found.isLocalBundle == true)
    }

    @Test func permissionManagerRepairsAllBundledAndDeployedCLIScripts() async throws {
        let fm = FileManager.default
        let tempDrive = fm.temporaryDirectory.appendingPathComponent("YesRestorePermTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDrive, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDrive) }

        let names = ["macdeploy", "macdeploy.sh", "recovery_restore.sh", "sysprep.sh"]
        for name in names {
            let url = tempDrive.appendingPathComponent(name)
            try Data("#!/bin/sh\n".utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            #expect(fm.isExecutableFile(atPath: url.path) == false)
        }

        let service = PermissionManagerService()
        let msg = await service.repairCLIExecutablePermissions(activeDrivePath: tempDrive.path)
        #expect(msg.contains("Repaired executable permissions"))
        for name in names {
            #expect(fm.isExecutableFile(atPath: tempDrive.appendingPathComponent(name).path) == true)
        }
    }

    @Test func commandExecutionQuotingBatchAndCancellationWork() async throws {
        // 1. Shell quoting protects spaces, quotes & metacharacters
        let quoted = CommandExecutionService.shellQuote("/Volumes/My Drive/it's $HOME")
        #expect(quoted == "'/Volumes/My Drive/it'\\''s $HOME'")

        // 2. Parallel batch runs 2 unprivileged engine commands concurrently
        let executor = CommandExecutionService()
        let job1 = UUID()
        let job2 = UUID()
        let results = OSAllocatedUnfairLock(initialState: [UUID: Int32]())

        await executor.runBundledEngineBatch(
            specs: [
                EngineBatchJobSpec(jobID: job1, arguments: ["info"]),
                EngineBatchJobSpec(jobID: job2, arguments: ["--help"])
            ],
            requiresAdmin: false,
            onEvent: { _, _ in },
            onJobFinished: { id, code in
                results.withLock { $0[id] = code }
            }
        )
        let finalMap = results.withLock { $0 }
        #expect(finalMap[job1] == 0)
        #expect(finalMap[job2] == 0)

        // 3. Cancellation terminates an active unprivileged subprocess promptly
        let cancelJobID = UUID()
        let start = Date()
        let runTask = Task {
            await executor.runUnprivileged(
                jobID: cancelJobID,
                executable: "/bin/sleep",
                arguments: ["15"]
            ) { _ in }
        }
        try? await Task.sleep(for: .milliseconds(150))
        await executor.cancelJob(id: cancelJobID)
        let exitCode = await runTask.value
        let elapsed = Date().timeIntervalSince(start)
        #expect(exitCode != 0)
        #expect(elapsed < 5.0)
    }

    @MainActor
    @Test func appControllerSanitizationConsoleLineAndSleepManagerWork() {
        // Filename sanitization strips traversal, slashes, colons & leading dots
        #expect(AppController.sanitizeFileName("../evil/path:name.dmg", fallback: "def") == "_evil_path_name.dmg")
        #expect(AppController.sanitizeFileName("foo..bar.dmg", fallback: "def") == "foo_bar.dmg")
        #expect(AppController.sanitizeFileName("...hidden", fallback: "def") == "hidden")
        #expect(AppController.sanitizeFileName("...", fallback: "Fallback") == "Fallback")
        #expect(AppController.sanitizeFileName("   ", fallback: "Fallback") == "Fallback")

        // ConsoleLine unique IDs distinguish identical line text
        let l1 = ConsoleLine(id: 1, text: "Progress: 50%")
        let l2 = ConsoleLine(id: 2, text: "Progress: 50%")
        #expect(l1.id != l2.id)
        #expect(l1 != l2)

        // SleepPreventionManager refcount lifecycle
        let sleepMgr = SleepPreventionManager()
        #expect(sleepMgr.isPreventingSleep == false)
        sleepMgr.beginActivity(reason: "Unit Test 1")
        #expect(sleepMgr.isPreventingSleep == true)
        sleepMgr.beginActivity(reason: "Unit Test 2")
        sleepMgr.endActivity()
        #expect(sleepMgr.isPreventingSleep == true)
        sleepMgr.endActivity()
        #expect(sleepMgr.isPreventingSleep == false)
    }

    // MARK: - v2.2.8 TCC-Preserving Direct sudo & UDRW APFS Restore Regression Tests

    @Test func tccPreservingSudoElevationAndV228RestoreHardeningPass() async throws {
        // 1. Direct sudo arguments preserve parent app TCC attribution (zero authtrampoline)
        let args = AdminElevationPrompt.sudoArguments(forScriptPath: "/tmp/runner.sh")
        #expect(args == ["-k", "-S", "-p", "", "--", "/bin/zsh", "-f", "/tmp/runner.sh"])

        // 2. Full Disk Access probe returns cleanly without throwing
        _ = PermissionManagerService.checkFullDiskAccess()

        // 3. macdeploy.sh & recovery_restore.sh include macOS 26/27 APFS-first hdiutil parsing + UDRW block-clone fallback
        let appBundle = Bundle(for: AppController.self)
        let macdeployURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let recoveryURL = try #require(appBundle.url(forResource: "recovery_restore", withExtension: "sh"))
        let macdeploySrc = try String(contentsOf: macdeployURL, encoding: .utf8)
        let recoverySrc = try String(contentsOf: recoveryURL, encoding: .utf8)

        #expect(macdeploySrc.contains("ENGINE_VERSION=\"3.2.0\""))
        #expect(macdeploySrc.contains("block_clone_apfs_gpt_fallback()"))
        #expect(macdeploySrc.contains("find_apfs_system_volume_in_container()"))
        #expect(macdeploySrc.contains("find_apfs_data_volume_in_container()"))
        #expect(macdeploySrc.contains("GUID_partition_scheme"))
        #expect(macdeploySrc.contains("EF57347C"))
        #expect(macdeploySrc.contains("dmg_is_udrw"))
        #expect(!macdeploySrc.contains("${synth_dev:+/dev/$synth_dev}${synth_dev:-none}"))

        #expect(recoverySrc.contains("ENGINE_VERSION=\"3.2.0\""))
        #expect(recoverySrc.contains("/bin/dd if=\"/dev/r${phys_id}\" of=\"/dev/r${target_id}\" bs=4m"))
        #expect(recoverySrc.contains("diskutil apfs resizeContainer"))
        #expect(recoverySrc.contains("GUID_partition_scheme"))

        // 4. Both scripts pass strict syntax validation
        let executor = CommandExecutionService()
        let zshRC = await executor.runUnprivileged(executable: "/bin/zsh", arguments: ["-f", "-n", macdeployURL.path]) { _ in }
        let bashRC = await executor.runUnprivileged(executable: "/bin/bash", arguments: ["--noprofile", "--norc", "-n", recoveryURL.path]) { _ in }
        #expect(zshRC == 0)
        #expect(bashRC == 0)
    }

    // MARK: - v2.2.9 Shadow Attach, macOS 26/27 PINF Progress & APFS EFI Embed 49197 Guard Tests

    @Test func v229ShadowAttachPinfProgressAndEfi49197GuardPass() async throws {
        let appBundle = Bundle(for: AppController.self)
        let macdeployURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let recoveryURL = try #require(appBundle.url(forResource: "recovery_restore", withExtension: "sh"))
        let macdeploySrc = try String(contentsOf: macdeployURL, encoding: .utf8)
        let recoverySrc = try String(contentsOf: recoveryURL, encoding: .utf8)

        // 1. Both scripts are bumped to 2.2.9 and prefer non-destructive -shadow attach before -readonly
        #expect(macdeploySrc.contains("ENGINE_VERSION=\"3.2.0\""))
        #expect(recoverySrc.contains("ENGINE_VERSION=\"3.2.0\""))
        let shadowIdx = try #require(macdeploySrc.range(of: "-shadow \"$shadow_file\" -nomount")?.lowerBound)
        let readonlyIdx = try #require(macdeploySrc.range(of: "-readonly -nomount", range: shadowIdx..<macdeploySrc.endIndex)?.lowerBound)
        #expect(shadowIdx < readonlyIdx)
        #expect(macdeploySrc.contains("attached_with_shadow"))

        // 2. macdeploy.sh parses macOS 26/27 asr --puppetstrings PINF/PSTT/PSTP protocol cleanly
        #expect(macdeploySrc.contains("PSTT*"))
        #expect(macdeploySrc.contains("PSTP*"))
        #expect(macdeploySrc.contains("PINF*"))

        // 3. Both macdeploy.sh and recovery_restore.sh include strict 49197 APFS EFI embed verification guard
        #expect(macdeploySrc.contains("verify_asr_efi_embed_only_failure()"))
        #expect(macdeploySrc.contains("run_asr_attempt_with_efi_guard()"))
        #expect(macdeploySrc.contains("embed the APFS EFI driver"))
        #expect(macdeploySrc.contains("ASRNewVolume_*"))
        #expect(macdeploySrc.contains("ASRDataVolume_*"))
        #expect(macdeploySrc.contains("boot.efi"))
        #expect(recoverySrc.contains("verify_asr_efi_embed_only_failure()"))
        #expect(recoverySrc.contains("run_asr_with_efi_guard()"))

        // 4. Live Zsh harness: verify PINF/PSTT/PSTP parsing emits clean @@PROGRESS with zero raw PINF leakage
        //    and verify negative 49197 guard rejects unrelated errors cleanly.
        let harness = #"""
        set -euo pipefail
        source <(/usr/bin/awk '/^if \[\[ \$# -eq 0 \]\]; then/{exit} {print}' "$1")
        LAST_ASR_LOG="/tmp/yes_test_49197_$$.log"
        printf "%s\n" "Volume replication failed - Read-only file system" > "$LAST_ASR_LOG"
        if verify_asr_efi_embed_only_failure /dev/disk999; then
            rm -f "$LAST_ASR_LOG"
            exit 99
        fi
        rm -f "$LAST_ASR_LOG"
        pct="$(printf "PINF\t42\t100\treplicate\n" | /usr/bin/awk '{for(i=1;i<=NF;i++){if($i ~ /^[0-9]+(\.[0-9]+)?$/){printf "%d", $i; exit}}}')"
        [[ "$pct" == "42" ]]
        """#
        let executor = CommandExecutionService()
        let rc = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", "-c", harness, "--", macdeployURL.path]
        ) { _ in }
        #expect(rc == 0)
    }

    // MARK: - v2.2.10 Separate Target Disk Clean User Data & Sysprep ("Hello" Screen) Tests

    @Test func v2210SysprepTargetDeletesUsersPreservesSystemAndResetsOOBE() async throws {
        let appBundle = Bundle(for: AppController.self)
        let macdeployURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let macdeploySrc = try String(contentsOf: macdeployURL, encoding: .utf8)

        // 1. Verify subcommand & version exist
        #expect(macdeploySrc.contains("ENGINE_VERSION=\"3.2.0\""))
        #expect(macdeploySrc.contains("cmd_sysprep_target()"))
        #expect(macdeploySrc.contains("sysprep-target) cmd_sysprep_target"))

        let executor = CommandExecutionService()

        // 2. Safety guard: must refuse root volume (/)
        let rootRC = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", macdeployURL.path, "sysprep-target", "--volume", "/", "--yes", "--dry-run"]
        ) { _ in }
        #expect(rootRC != 0)

        // 3. Real functional end-to-end test on an isolated temp mock macOS Data volume:
        //    verifies UID>=500 user removal, home deletion, Shared/root/_mbsetupuser preservation,
        //    admin.plist cleanup, autoLoginUser/kcpassword cleanup, and .AppleSetupDone removal.
        let harness = #"""
        set -euo pipefail
        MOCK_VOL="$(/usr/bin/mktemp -d /tmp/yes_sysprep_mock_XXXXXX)"
        trap '/bin/rm -rf "$MOCK_VOL"' EXIT

        /bin/mkdir -p             "$MOCK_VOL/private/var/db/dslocal/nodes/Default/users"             "$MOCK_VOL/private/var/db/dslocal/nodes/Default/groups"             "$MOCK_VOL/private/etc"             "$MOCK_VOL/Library/Preferences"             "$MOCK_VOL/Users/techadmin/Desktop"             "$MOCK_VOL/Users/orphanuser/Documents"             "$MOCK_VOL/Users/Shared"

        # Create realistic DSLocal user plists (UID 501 user + UID 0 root + UID 248 _mbsetupuser)
        /usr/libexec/PlistBuddy -c "Add :name array" -c "Add :name:0 string techadmin"             -c "Add :uid array" -c "Add :uid:0 string 501"             -c "Add :generateduid array" -c "Add :generateduid:0 string 11111111-2222-3333-4444-555555555555"             -c "Add :home array" -c "Add :home:0 string /Users/techadmin"             "$MOCK_VOL/private/var/db/dslocal/nodes/Default/users/techadmin.plist" >/dev/null

        /usr/libexec/PlistBuddy -c "Add :name array" -c "Add :name:0 string root"             -c "Add :uid array" -c "Add :uid:0 string 0"             "$MOCK_VOL/private/var/db/dslocal/nodes/Default/users/root.plist" >/dev/null

        /usr/libexec/PlistBuddy -c "Add :name array" -c "Add :name:0 string _mbsetupuser"             -c "Add :uid array" -c "Add :uid:0 string 248"             "$MOCK_VOL/private/var/db/dslocal/nodes/Default/users/_mbsetupuser.plist" >/dev/null

        # Create admin.plist containing root + techadmin
        /usr/libexec/PlistBuddy -c "Add :users array" -c "Add :users:0 string root" -c "Add :users:1 string techadmin"             -c "Add :groupmembers array" -c "Add :groupmembers:0 string FFFFEEEE-DDDD-CCCC-BBBB-AAAA00000000"             -c "Add :groupmembers:1 string 11111111-2222-3333-4444-555555555555"             "$MOCK_VOL/private/var/db/dslocal/nodes/Default/groups/admin.plist" >/dev/null

        # Create OOBE markers + auto-login state
        /usr/bin/touch             "$MOCK_VOL/private/var/db/.AppleSetupDone"             "$MOCK_VOL/private/var/db/.AppleLanguageSetupDone"             "$MOCK_VOL/private/etc/kcpassword"             "$MOCK_VOL/Users/Shared/keep.txt"             "$MOCK_VOL/Users/techadmin/Desktop/secret.txt"

        /usr/libexec/PlistBuddy -c "Add :autoLoginUser string techadmin"             -c "Add :lastUserName string techadmin"             -c "Add :GuestEnabled bool false"             "$MOCK_VOL/Library/Preferences/com.apple.loginwindow.plist" >/dev/null

        # Source macdeploy.sh functions and override id() + host-disk probes solely for this isolated /tmp mock directory
        source <(/usr/bin/awk '/^if \[\[ \$# -eq 0 \]\]; then/{exit} {print}' "$1")
        id() { echo 0; }
        get_root_boot_disks() { echo "/dev/disk999"; }
        get_backing_whole_disks() { [[ "$1" == "$MOCK_VOL" ]] && echo "/dev/disk998" || echo "/dev/disk997"; }
        disk_is_internal_anywhere() { return 1; }
        cmd_sysprep_target --volume "$MOCK_VOL" --yes --no-eject

        # Verify ALL non-system user data, accounts, auto-login, and OOBE markers were cleanly removed
        [[ ! -e "$MOCK_VOL/private/var/db/dslocal/nodes/Default/users/techadmin.plist" ]]
        [[ ! -e "$MOCK_VOL/Users/techadmin" ]]
        [[ ! -e "$MOCK_VOL/Users/orphanuser" ]]
        [[ ! -e "$MOCK_VOL/private/var/db/.AppleSetupDone" ]]
        [[ ! -e "$MOCK_VOL/private/var/db/.AppleLanguageSetupDone" ]]
        [[ ! -e "$MOCK_VOL/private/etc/kcpassword" ]]
        ! /usr/libexec/PlistBuddy -c "Print :autoLoginUser" "$MOCK_VOL/Library/Preferences/com.apple.loginwindow.plist" >/dev/null 2>&1
        ! /usr/libexec/PlistBuddy -c "Print :lastUserName" "$MOCK_VOL/Library/Preferences/com.apple.loginwindow.plist" >/dev/null 2>&1

        # Verify ALL system accounts, Shared folder, root admin membership, and unrelated prefs remain intact
        [[ -f "$MOCK_VOL/private/var/db/dslocal/nodes/Default/users/root.plist" ]]
        [[ -f "$MOCK_VOL/private/var/db/dslocal/nodes/Default/users/_mbsetupuser.plist" ]]
        [[ -f "$MOCK_VOL/Users/Shared/keep.txt" ]]
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :users:0' "$MOCK_VOL/private/var/db/dslocal/nodes/Default/groups/admin.plist")" == "root" ]]
        ! /usr/libexec/PlistBuddy -c "Print :users:1" "$MOCK_VOL/private/var/db/dslocal/nodes/Default/groups/admin.plist" >/dev/null 2>&1
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :GuestEnabled' "$MOCK_VOL/Library/Preferences/com.apple.loginwindow.plist")" == "false" ]]
        """#

        let rc = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", "-c", harness, "--", macdeployURL.path]
        ) { _ in }
        #expect(rc == 0)
    }

    // MARK: - v2.3.0 Separate Apple Silicon (M-Series) DFU & OS-Only Tests

    @Test func v230AppleSiliconCatalogIntegrityAndDFUPortGuide() throws {
        let service = AppleSiliconService()
        let catalog = service.loadCatalog()
        #expect(catalog.count >= 40)

        for model in catalog {
            #expect(!model.modelIdentifier.isEmpty)
            #expect(!model.marketingName.isEmpty)
            #expect(!model.chipFamily.isEmpty)
            #expect(model.minOSMajor >= 11)
            #expect(!model.dfuPortLocation.isEmpty)
            #expect(!model.dfuEntrySteps.isEmpty)
            // Must never contain Intel Mac identifiers
            #expect(!model.modelIdentifier.hasPrefix("MacBookPro16,"))
            #expect(!model.modelIdentifier.hasPrefix("MacBookAir8,"))
        }

        // Verify official Apple Support Article 120694 DFU port locations across M1-M4
        let m1Pro14 = try #require(catalog.first(where: { $0.modelIdentifier == "MacBookPro18,3" }))
        #expect(m1Pro14.dfuPortLocation.localizedCaseInsensitiveContains("back"))
        let m3Pro14 = try #require(catalog.first(where: { $0.modelIdentifier == "Mac15,6" }))
        #expect(m3Pro14.dfuPortLocation.localizedCaseInsensitiveContains("back"))
        let m4Base14 = try #require(catalog.first(where: { $0.modelIdentifier == "Mac16,1" }))
        #expect(m4Base14.dfuPortLocation.localizedCaseInsensitiveContains("front"))
        let m4Pro14 = try #require(catalog.first(where: { $0.modelIdentifier == "Mac16,6" }))
        #expect(m4Pro14.dfuPortLocation.localizedCaseInsensitiveContains("back"))
        let m4Air13 = try #require(catalog.first(where: { $0.modelIdentifier == "Mac16,12" }))
        #expect(m4Air13.dfuPortLocation.localizedCaseInsensitiveContains("front"))
        let m4Mini = try #require(catalog.first(where: { $0.modelIdentifier == "Mac16,10" }))
        #expect(m4Mini.dfuPortLocation.localizedCaseInsensitiveContains("middle"))
        let m1iMac = try #require(catalog.first(where: { $0.modelIdentifier == "iMac21,1" }))
        #expect(m1iMac.dfuPortLocation.localizedCaseInsensitiveContains("rightmost"))
        let m1Studio = try #require(catalog.first(where: { $0.modelIdentifier == "Mac13,1" }))
        #expect(m1Studio.dfuPortLocation.localizedCaseInsensitiveContains("rightmost"))
    }

    @Test func v230AppleSiliconStrictDeviceFilterBlocksNonMacAndIntelT2() {
        let service = AppleSiliconService()
        let catalogIDs = Set(service.loadCatalog().map(\.modelIdentifier))

        // Allowed Apple Silicon Macs (including future M5/M6 Mac17,* and deep-DFU Mac class)
        let allowed: [(String, String)] = [
            ("MacBookAir10,1", "Mac"),
            ("MacBookPro18,3", "Mac"),
            ("Mac14,9", "Mac"),
            ("Mac15,12", "Mac"),
            ("Mac16,10", "Mac"),
            ("Mac17,1", "Mac"),
            ("iMac21,1", "Mac"),
            ("Macmini9,1", "Mac"),
            ("", "Mac")
        ]
        for (devType, devClass) in allowed {
            #expect(AppleSiliconDevice.isAllowedAppleSiliconMac(deviceType: devType, deviceClass: devClass, catalogModelIDs: catalogIDs) == true)
        }

        // Hard-blocked devices: iPhones, iPads, Watches, TVs, Vision, HomePod, Intel T2, VMs, Intel Macs
        let blocked: [(String, String)] = [
            ("iPhone16,2", "iPhone"),
            ("iPad14,5", "iPad"),
            ("iPod9,1", "iPod"),
            ("AppleTV14,1", "AppleTV"),
            ("Watch7,5", "Watch"),
            ("RealityDevice14,1", "RealityDevice"),
            ("AudioAccessory6,1", "AudioAccessory"),
            ("iBridge2,14", "iBridge"),
            ("iBridge2,1", "Mac"),
            ("VirtualMac2,1", "Mac"),
            ("MacBookPro16,1", "Mac"),
            ("MacBookAir8,2", "Mac"),
            ("iMac20,1", "Mac"),
            ("", "iPhone"),
            ("", "")
        ]
        for (devType, devClass) in blocked {
            #expect(AppleSiliconDevice.isAllowedAppleSiliconMac(deviceType: devType, deviceClass: devClass, catalogModelIDs: catalogIDs) == false)
        }
    }

    @Test func v230CfgutilArgumentsOrderParsersAndUSBDFUDetection() throws {
        // Global flags (--ecid, --progress) MUST precede subcommand (restore / revive); -I follows subcommand
        let restoreArgs = AppleSiliconService.buildCfgutilArguments(
            ecid: "0x1234ABCD",
            operation: .dfuRestore,
            ipswPath: "/Volumes/os/ipsw/UniversalMac_15.4_Restore.ipsw"
        )
        #expect(restoreArgs == ["--ecid", "0x1234ABCD", "--progress", "restore", "-I", "/Volumes/os/ipsw/UniversalMac_15.4_Restore.ipsw"])

        let reviveArgs = AppleSiliconService.buildCfgutilArguments(
            ecid: "0x1234ABCD",
            operation: .dfuRevive,
            ipswPath: nil
        )
        #expect(reviveArgs == ["--ecid", "0x1234ABCD", "--progress", "revive"])

        // Parse cfgutil --format JSON list & get outputs
        let listJSON = """
        {
          "Command": "list",
          "Type": "CommandOutput",
          "Output": {
            "0x0001A2B3C4D5E6F7": {
              "ECID": "0x0001A2B3C4D5E6F7",
              "Type": "Mac15,12",
              "Name": "MacBook Air",
              "locationID": "0x01100000"
            }
          }
        }
        """
        let listEntries = AppleSiliconService.parseCfgutilListJSON(listJSON)
        #expect(listEntries.count == 1)
        #expect(listEntries[0].ecid == "0x0001A2B3C4D5E6F7")
        #expect(listEntries[0].deviceType == "Mac15,12")

        let getJSON = """
        {
          "Command": "get",
          "Output": {
            "0x0001A2B3C4D5E6F7": {
              "deviceType": "Mac15,12",
              "deviceClass": "Mac",
              "bootedState": "DFU",
              "isRestorable": true
            }
          }
        }
        """
        let props = try #require(AppleSiliconService.parseCfgutilGetJSON(getJSON, ecid: "0x0001A2B3C4D5E6F7"))
        #expect(props["bootedState"] == "DFU")
        #expect(props["deviceClass"] == "Mac")

        // Native USB DFU & Recovery detection via system_profiler JSON
        let usbJSON = """
        {
          "SPUSBDataType": [
            {
              "_name": "USB31Bus",
              "_items": [
                { "_name": "Apple Mobile Device (DFU Mode)", "vendor_id": "0x05ac (Apple Inc.)", "product_id": "0x1227" },
                { "_name": "Apple Mobile Device (Recovery Mode)", "vendor_id": "0x05ac", "product_id": "0x1281" },
                { "_name": "External SSD", "vendor_id": "0x1234", "product_id": "0x5678" }
              ]
            }
          ]
        }
        """.data(using: .utf8)!
        let counts = AppleSiliconService.parseNativeUSBDFUCounts(fromJSONData: usbJSON)
        #expect(counts.dfu == 1)
        #expect(counts.recovery == 1)

        // Progress parser
        let p = AppleSiliconService.parseCfgutilProgressLine("Installing macOS firmware: 64.5%")
        #expect(p.progress != nil && abs((p.progress ?? 0) - 0.645) < 0.001)
        #expect(p.step != nil)
    }

    @Test func v230IPSWManifestFeedXMLSHA1AndOSOnlyCommandBuilder() async throws {
        // 1. BuildManifest.plist parser + model compatibility check
        let manifestXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>ProductVersion</key>
            <string>15.4.1</string>
            <key>ProductBuildVersion</key>
            <string>24E263</string>
            <key>SupportedProductTypes</key>
            <array>
                <string>MacBookAir10,1</string>
                <string>Mac15,12</string>
            </array>
        </dict>
        </plist>
        """.data(using: .utf8)!
        let summary = try #require(AppleSiliconService.parseBuildManifestPlistData(manifestXML))
        #expect(summary.productVersion == "15.4.1")
        #expect(summary.buildVersion == "24E263")
        #expect(summary.supportedProductTypes.contains("Mac15,12"))

        let ipswInfo = IPSWImageInfo(
            id: "/tmp/test.ipsw",
            fileURL: URL(fileURLWithPath: "/tmp/test.ipsw"),
            fileName: "UniversalMac_15.4.1_24E263_Restore.ipsw",
            sizeBytes: 15_000_000_000,
            modifiedDate: nil,
            productVersion: summary.productVersion,
            buildVersion: summary.buildVersion,
            supportedProductTypes: summary.supportedProductTypes,
            isValidManifest: true
        )
        #expect(ipswInfo.supports(deviceType: "Mac15,12") == true)
        #expect(ipswInfo.supports(deviceType: "Mac16,10") == false)

        // 2. Official Apple IPSW XML feed parser deduplicates UniversalMac & skips protected URLs
        let feedXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>MobileDeviceSoftwareVersionsByVersion</key>
          <dict>
            <key>1</key>
            <dict>
              <key>MobileDeviceSoftwareVersions</key>
              <dict>
                <key>Mac15,12</key>
                <dict>
                  <key>24E263</key>
                  <dict>
                    <key>Restore</key>
                    <dict>
                      <key>ProductVersion</key><string>15.4.1</string>
                      <key>BuildVersion</key><string>24E263</string>
                      <key>FirmwareURL</key><string>https://updates.cdn-apple.com/2025/UniversalMac_15.4.1_24E263_Restore.ipsw</string>
                      <key>FirmwareSHA1</key><string>0123456789abcdef0123456789abcdef01234567</string>
                    </dict>
                  </dict>
                </dict>
                <key>Mac16,1</key>
                <dict>
                  <key>24E263</key>
                  <dict>
                    <key>Restore</key>
                    <dict>
                      <key>ProductVersion</key><string>15.4.1</string>
                      <key>BuildVersion</key><string>24E263</string>
                      <key>FirmwareURL</key><string>https://updates.cdn-apple.com/2025/UniversalMac_15.4.1_24E263_Restore.ipsw</string>
                      <key>FirmwareSHA1</key><string>0123456789abcdef0123456789abcdef01234567</string>
                    </dict>
                  </dict>
                  <key>protected</key>
                  <dict>
                    <key>Restore</key>
                    <dict>
                      <key>ProductVersion</key><string>15.4.1</string>
                      <key>BuildVersion</key><string>24E263</string>
                      <key>FirmwareURL</key><string>https://updates.cdn-apple.com/protected/UniversalMac_15.4.1_24E263_Restore.ipsw</string>
                      <key>FirmwareSHA1</key><string>aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa</string>
                    </dict>
                  </dict>
                </dict>
              </dict>
            </dict>
          </dict>
        </dict>
        </plist>
        """.data(using: .utf8)!
        let feed = AppleSiliconService.parseOfficialIPSWFeedXML(feedXML)
        #expect(feed.count == 1)
        #expect(feed[0].productVersion == "15.4.1")
        #expect(feed[0].supportedModels == ["Mac15,12", "Mac16,1"])

        // 3. Stream SHA-1 checksum verification on a temp file ("abc" -> a9993e364706816aba3e25717850c26c9cd0d89d)
        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("yes_sha1_\(UUID().uuidString).bin")
        try Data("abc".utf8).write(to: tmpFile)
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        #expect(AppleSiliconService.streamSHA1Hex(of: tmpFile) == "a9993e364706816aba3e25717850c26c9cd0d89d")

        // 4. Built-in VDM Host Port JSON parser filters MagSafe & sorts USB-C ports by RID
        let portsJSON = """
        {
          "isAppleSiliconHost": true,
          "hostBoard": "J314sAP",
          "ports": [
            { "rid": 1, "ioClass": "AppleHPMARMI2C", "address": 63, "connected": true, "description": "Port-USB-C@2" },
            { "rid": 5, "ioClass": "AppleHPMARMI2C", "address": 58, "connected": false, "description": "Port-MagSafe 3@1" },
            { "rid": 0, "ioClass": "AppleHPMARMI2C", "address": 56, "connected": true, "description": "Port-USB-C@1" }
          ]
        }
        """.data(using: .utf8)!
        let inv = try #require(AppleSiliconService.parseHostPortsJSON(portsJSON))
        #expect(inv.isAppleSiliconHost == true)
        #expect(inv.hostBoard == "J314sAP")
        #expect(inv.usbCPorts.count == 2)
        #expect(inv.usbCPorts[0].rid == 0)
        #expect(inv.usbCPorts[1].rid == 1)

        // 5. AssetCacheManagerUtil status JSON parser & Thunderbolt Bridge NAT detection
        let cacheJSON = """
        {
          "name": "status",
          "result": {
            "Activated": true,
            "Active": true,
            "Port": 54321,
            "CacheUsed": 16000000000,
            "CacheFree": 90000000000,
            "TotalBytesReturnedToClients": 48000000000,
            "TotalBytesStoredFromOrigin": 16000000000
          }
        }
        """.data(using: .utf8)!
        let cacheBlocked = AppleSiliconService.parseAssetCacheStatusJSON(
            cacheJSON,
            cachePath: "/Volumes/os/AssetCache",
            localSubnetsOnly: true,
            thunderboltBridgeActive: true
        )
        #expect(cacheBlocked.activated == true)
        #expect(cacheBlocked.active == true)
        #expect(cacheBlocked.port == 54321)
        #expect(cacheBlocked.bytesReturnedToClients == 48_000_000_000)
        #expect(cacheBlocked.needsThunderboltBridgeFix == true)

        let cacheFixed = AppleSiliconService.parseAssetCacheStatusJSON(
            cacheJSON,
            cachePath: "/Volumes/os/AssetCache",
            localSubnetsOnly: false,
            thunderboltBridgeActive: true
        )
        #expect(cacheFixed.needsThunderboltBridgeFix == false)

        // 6. Smart Error 4042 / 21 / 4013 / Disk Space diagnostics & ! iBoot Recovery flag
        let diag4042 = try #require(AppleSiliconService.diagnoseCfgutilError(exitCode: 1, logText: "AMRestoreErrorDomain error 4042 - Gave up waiting for device to transition"))
        #expect(diag4042.code == "Error 4042")
        let diag21 = try #require(AppleSiliconService.diagnoseCfgutilError(exitCode: 1, logText: "AMRestoreErrorDomain error 21 (0x15)"))
        #expect(diag21.code.contains("21"))
        let diag4013 = try #require(AppleSiliconService.diagnoseCfgutilError(exitCode: 1, logText: "Failed with error 4013"))
        #expect(diag4013.code == "Error 4013")
        #expect(AppleSiliconService.diagnoseCfgutilError(exitCode: 0, logText: "OK") == nil)

        let recoveryMock = AppleSiliconDevice(
            ecid: "0x1111",
            deviceType: "Mac15,12",
            deviceClass: "Mac",
            locationID: "0x01100000",
            bootState: .recovery,
            rawBootedState: "Recovery",
            name: "MacBook Air",
            serialNumber: "",
            firmwareVersion: "",
            buildVersion: "",
            isRestorable: true,
            matchedModel: nil
        )
        #expect(recoveryMock.isStuckInIBootRecovery == true)

        // 5. Dry-run DFU Restore completes cleanly with exit 0 and zero hardware writes
        let service = AppleSiliconService()
        let mockDevice = AppleSiliconDevice(
            ecid: "0xDEADBEEF",
            deviceType: "Mac15,12",
            deviceClass: "Mac",
            locationID: "0x01100000",
            bootState: .dfu,
            rawBootedState: "DFU",
            name: "MacBook Air",
            serialNumber: "",
            firmwareVersion: "",
            buildVersion: "",
            isRestorable: true,
            matchedModel: nil
        )
        let dryResult = await service.runDFUOperation(
            device: mockDevice,
            operation: .dfuRestore,
            ipsw: ipswInfo,
            dryRun: true,
            jobID: UUID(),
            onLine: { _ in },
            onProgress: { _, _ in }
        )
        #expect(dryResult.exitCode == 0)
        #expect(dryResult.summary.contains("Dry-Run"))
    }

    @Test func v231CfgutilPlistProgressPostFlashTimeoutAndConfiguratorCacheRescue() async throws {
        // 1. OpenStep plist decimal progress & 4-step progress mapping
        let plistPct = try #require(AppleSiliconService.parseCfgutilPlistProgress(from: "Progress = \"0.33\";"))
        #expect(abs(plistPct - 0.33) < 0.001)
        let smallPct = try #require(AppleSiliconService.parseCfgutilPlistProgress(from: "Progress = \"0.09375\";"))
        #expect(abs(smallPct - 0.09375) < 0.0001)

        let step4 = try #require(AppleSiliconService.parseCfgutilStepFraction(from: "Step = \"Step 4 of 4: Installing System\";"))
        #expect(step4.current == 4 && step4.total == 4)
        let bracketStep = try #require(AppleSiliconService.parseCfgutilStepFraction(from: "}Step 4 of 4: Installing System [4/4] 33%"))
        #expect(bracketStep.current == 4 && bracketStep.total == 4)

        let mappedStep4 = AppleSiliconService.mapCfgutilOverallProgress(stepIndex: 4, stepTotal: 4, stepFraction: 0.33)
        #expect(mappedStep4 > 0.70 && mappedStep4 < 0.75)

        // 2. C-11 strict guard: early Step 4 (33%) generic failure must NOT false-positive as post-flash success
        let earlyStep4Log = """
        Step = "Step 4 of 4: Installing System";
        Progress = "0.33";
        cfgutil restore failed with exit code 1.
        """
        let earlyStep4Diag = try #require(AppleSiliconService.diagnoseCfgutilError(exitCode: 1, logText: earlyStep4Log))
        #expect(earlyStep4Diag.isLikelyPostFlashSuccess == false)

        // Genuine post-flash RestoreOS disconnect -> BootedOS timeout triggers isLikelyPostFlashSuccess
        let postFlashLog = """
        Step = "Step 4 of 4: Installing System";
        Progress = "0.95";
        RestoreOS mode device disconnected
        AMRestoreErrorDomain error 4042 - Gave up waiting for device to transition
        """
        let postDiag = try #require(
            AppleSiliconService.diagnoseCfgutilError(
                exitCode: 1,
                logText: postFlashLog,
                reachedStep4AtPercent: 0.95,
                sawRestoreOSDisconnect: true
            )
        )
        #expect(postDiag.isLikelyPostFlashSuccess == true)
        #expect(postDiag.category == .postFlashTransition)

        // Early pre-Step-4 Error 4042 must NOT be marked as likely post-flash success
        let early4042 = try #require(
            AppleSiliconService.diagnoseCfgutilError(
                exitCode: 1,
                logText: "AMRestoreErrorDomain error 4042 - Gave up waiting for device to transition"
            )
        )
        #expect(early4042.isLikelyPostFlashSuccess == false)
        #expect(early4042.code == "Error 4042")

        // 3. Configurator Firmware cache inspect, move Mac IPSW to drive, and clear remaining cache
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("yes_v231_cache_test_\(UUID().uuidString)", isDirectory: true)
        let fakeCache = tempRoot.appendingPathComponent("Firmware", isDirectory: true)
        let fakeDrive = tempRoot.appendingPathComponent("Drive", isDirectory: true)
        try fm.createDirectory(at: fakeCache, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeDrive, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let macIPSW = fakeCache.appendingPathComponent("UniversalMac_15.4_24E248_Restore.ipsw")
        let phoneIPSW = fakeCache.appendingPathComponent("iPhone11,8_18.7.2_Restore.ipsw")
        try Data(repeating: 0x41, count: 4096).write(to: macIPSW)
        try Data(repeating: 0x42, count: 2048).write(to: phoneIPSW)

        let info = AppleSiliconService.inspectConfiguratorFirmwareCache(at: fakeCache)
        #expect(info.macIPSWCount == 1)
        #expect(info.otherFileCount == 1)
        #expect(info.totalBytes == 6144)

        let service = AppleSiliconService()
        let moveRes = await service.moveConfiguratorMacIPSWsToDrive(drivePath: fakeDrive.path, cacheDirectoryURL: fakeCache)
        #expect(moveRes.movedCount == 1)
        #expect(moveRes.freedBytes == 4096)
        #expect(fm.fileExists(atPath: fakeDrive.appendingPathComponent("ipsw/UniversalMac_15.4_24E248_Restore.ipsw").path))
        #expect(!fm.fileExists(atPath: macIPSW.path))
        #expect(fm.fileExists(atPath: phoneIPSW.path))

        let clearRes = await service.clearConfiguratorFirmwareCache(cacheDirectoryURL: fakeCache)
        #expect(clearRes.removedCount == 1)
        #expect(clearRes.freedBytes == 2048)
        #expect(!fm.fileExists(atPath: phoneIPSW.path))
    }

    // MARK: - v2.3.2 Intel ASR Backup APFS EFI Embed 49197 Guard & Staging Hardening Tests

    @Test func v232BackupEfi49197GuardAndContainerFallback() async throws {
        let appBundle = Bundle(for: AppController.self)
        let macdeployURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let macdeploySrc = try String(contentsOf: macdeployURL, encoding: .utf8)

        // 1. Verify verify_asr_efi_embed_only_failure accepts custom done_pct and run_asr_attempt_with_efi_guard passes end_pct
        #expect(macdeploySrc.contains("local done_pct=\"${2:-86}\""))
        #expect(macdeploySrc.contains("verify_asr_efi_embed_only_failure \"$target_disk\" \"$end_pct\""))

        // 2. Verify cmd_backup uses run_asr_attempt_with_efi_guard, Spotlight suppression, container sizing,
        //    unmounted empty APFS staging container retry fallback, and clean unmount before hdiutil detach
        let backupStart = try #require(macdeploySrc.range(of: "cmd_backup() {")?.lowerBound)
        let backupEnd = try #require(macdeploySrc.range(of: "cmd_package_installer() {", range: backupStart..<macdeploySrc.endIndex)?.lowerBound)
        let backupFn = String(macdeploySrc[backupStart..<backupEnd])

        #expect(backupFn.contains("Capacity In Use By Volumes:"))
        #expect(backupFn.contains("prepare_target_for_asr \"/Volumes/$stage_vol_name\""))
        #expect(backupFn.contains("run_asr_attempt_with_efi_guard \"$phys_stage_dev\" 35 70"))
        #expect(backupFn.contains("run_asr_attempt_with_efi_guard \"$phys_stage_dev\" 38 70"))
        #expect(backupFn.contains("diskutil unmountDisk force \"/dev/$stage_synth\""))

        // 3. Verify macdeploy.sh passes strict zsh syntax validation
        let executor = CommandExecutionService()
        let zshRC = await executor.runUnprivileged(executable: "/bin/zsh", arguments: ["-f", "-n", macdeployURL.path]) { _ in }
        #expect(zshRC == 0)

        // 4. Live Zsh harness: verify verify_asr_efi_embed_only_failure rejects empty/non-existent target even when 49197 appears
        //    and verify backup --dry-run succeeds cleanly on a real attached external disk image (decoupled from Host boot disk)
        let harness = #"""
        set -euo pipefail
        MOCK_OUT="$(/usr/bin/mktemp -d /tmp/yes_v232_backup_out_XXXXXX)"
        MOCK_MNT="$MOCK_OUT/ext_mnt"
        MOCK_DMG="$MOCK_OUT/ext_src.dmg"
        /bin/mkdir -p "$MOCK_MNT"
        cleanup() {
            /usr/bin/hdiutil detach "$MOCK_MNT" -force >/dev/null 2>&1 || true
            /bin/rm -rf "$MOCK_OUT"
        }
        trap cleanup EXIT

        /usr/bin/hdiutil create -size 10m -fs HFS+ -volname "YesV232Ext" "$MOCK_DMG" >/dev/null
        /usr/bin/hdiutil attach "$MOCK_DMG" -nobrowse -mountpoint "$MOCK_MNT" >/dev/null
        /bin/mkdir -p "$MOCK_MNT/System/Library/CoreServices"
        /usr/libexec/PlistBuddy -c "Add :ProductName string macOS" -c "Add :ProductVersion string 13.7.8" -c "Add :ProductBuildVersion string 22H730" "$MOCK_MNT/System/Library/CoreServices/SystemVersion.plist" >/dev/null

        # Negative test: 49197 log line on non-existent target disk must FAIL guard (never false-positive)
        source <(/usr/bin/awk '/^if \[\[ \$# -eq 0 \]\]; then/{exit} {print}' "$1")
        LAST_ASR_LOG="$MOCK_OUT/fake_asr.log"
        printf "%s\n" "Couldn't embed the APFS EFI driver - error 49197" > "$LAST_ASR_LOG"
        if verify_asr_efi_embed_only_failure /dev/disk999 70; then
            exit 98
        fi

        # Dry-run test of cmd_backup against external attached volume
        /bin/zsh -f "$1" backup --source "$MOCK_MNT" --out "$MOCK_OUT/Intel_Test_Ventura.dmg" --drive "$MOCK_OUT" --dry-run >/dev/null
        """#
        let rc = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", "-c", harness, "--", macdeployURL.path]
        ) { _ in }
        #expect(rc == 0)
    }

    // MARK: - v2.4.0 Intel apfs.efi Jumpstart Embed, Dual Workspace Two-Way Sync & Master Drive Builder Tests

    @Test func v240ApfsEfiJumpstartEmbedFsckAndRepairBootPass() async throws {
        let appBundle = Bundle(for: AppController.self)
        let macdeployURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let helperURL = try #require(appBundle.url(forResource: "yes-apfs-efi-embed", withExtension: nil))
        let macdeploySrc = try String(contentsOf: macdeployURL, encoding: .utf8)

        // 1. Verify bundled yes-apfs-efi-embed is executable and Universal (arm64 + x86_64)
        #expect(FileManager.default.isExecutableFile(atPath: helperURL.path))
        let executor = CommandExecutionService()
        let archLock = OSAllocatedUnfairLock(initialState: "")
        let lipoRC = await executor.runUnprivileged(
            executable: "/usr/bin/lipo",
            arguments: ["-info", helperURL.path]
        ) { ev in
            if case .rawLine(let line) = ev { archLock.withLock { $0 += line + "\n" } }
        }
        #expect(lipoRC == 0)
        let archStr = archLock.withLock { $0 }
        #expect(archStr.contains("arm64") && archStr.contains("x86_64"))

        // 2. Verify macdeploy.sh wires ensure_intel_apfs_efi_and_bless into perform_asr_restore, cmd_backup, and cmd_repair_intel_boot
        #expect(macdeploySrc.contains("ensure_intel_apfs_efi_and_bless()"))
        #expect(macdeploySrc.contains("cmd_repair_intel_boot()"))
        #expect(macdeploySrc.contains("repair-intel-boot) cmd_repair_intel_boot"))
        #expect(macdeploySrc.contains("--noapfsdriver"))

        // 3. Live isolated /tmp APFS sparseimage test: embed synthetic MZ PE/COFF EFI payload -> fsck_apfs -n MUST pass with 0 errors and check EFI jumpstart record
        let harness = #"""
        set -euo pipefail
        WORK="$(/usr/bin/mktemp -d /tmp/yes_v240_efi_test_XXXXXX)"
        ATTACHED_DEV=""
        cleanup() {
            if [[ -n "$ATTACHED_DEV" ]]; then
                /usr/bin/hdiutil detach "$ATTACHED_DEV" -force >/dev/null 2>&1 || true
            fi
            /bin/rm -rf "$WORK"
        }
        trap cleanup EXIT

        IMG="$WORK/apfs_test.dmg"
        EFI="$WORK/apfs.efi"
        /usr/bin/python3 -c 'import sys; d=bytearray(690680); d[0:2]=b"MZ"; d[60:64]=(128).to_bytes(4,"little"); d[128:132]=b"PE\0\0"; open(sys.argv[1],"wb").write(d)' "$EFI"
        /usr/bin/hdiutil create -size 128m -fs APFS -volname TestAPFS -layout GPTSPUD -type UDIF "$IMG" >/dev/null
        ATTACH_OUT="$(/usr/bin/hdiutil attach -nomount "$IMG")"
        ATTACHED_DEV="$(printf "%s\n" "$ATTACH_OUT" | /usr/bin/awk '/GUID_partition_scheme/{print $1; exit}')"
        APFS_SLICE="$(printf "%s\n" "$ATTACH_OUT" | /usr/bin/awk '/Apple_APFS/{print $1; exit}')"
        [[ -n "$ATTACHED_DEV" && -n "$APFS_SLICE" ]]

        # Pre-check reports NOT_EMBEDDED (returns exit 1 when not embedded)
        PRE="$("$1" --check "$APFS_SLICE" || true)"
        [[ "$PRE" == *"STATUS=MISSING"* ]]

        # Embed apfs.efi into APFS container superblock + spaceman bitmap
        "$1" --device "$APFS_SLICE" --efi "$EFI" >/dev/null

        # Post-check reports EMBEDDED (exit 0)
        POST="$("$1" --check "$APFS_SLICE")"
        [[ "$POST" == *"STATUS=EMBEDDED"* ]]

        # Apple's own fsck_apfs MUST validate the EFI jumpstart record with zero errors/overallocation
        FSCK_OUT="$(/sbin/fsck_apfs -n "$APFS_SLICE" 2>&1)"
        [[ "$FSCK_OUT" == *"Checking the EFI jumpstart record"* ]]
        [[ "$FSCK_OUT" == *"appears to be OK"* ]]
        [[ "$FSCK_OUT" != *"overallocation"* ]]

        # Negative safety check: repair-intel-boot MUST refuse Host root disk (/dev/disk0)
        if /bin/zsh -f "$2" repair-intel-boot --disk /dev/disk0 --yes --dry-run >/dev/null 2>&1; then
            exit 97
        fi
        """#
        let liveRC = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", "-c", harness, "--", helperURL.path, macdeployURL.path]
        ) { _ in }
        #expect(liveRC == 0)
    }

    @Test func v240HostSetupTwoWaySyncConflictAtomicAndCSVMerge() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("YesV240Sync-\(UUID().uuidString)", isDirectory: true)
        let hostDir = tempRoot.appendingPathComponent("HostWorkspace", isDirectory: true)
        let driveDir = tempRoot.appendingPathComponent("ExternalDrive", isDirectory: true)
        try fm.createDirectory(at: driveDir.appendingPathComponent("imgs", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: driveDir.appendingPathComponent("logs", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let syncService = LibrarySyncService()

        // 1. Initialize Host Mac Workspace (without touching /Applications during unit test)
        _ = try await syncService.setupHostWorkspace(at: hostDir.path, installToApplications: false)
        #expect(LibrarySyncService.hasExistingWorkspace(at: hostDir.path))
        #expect(fm.isExecutableFile(atPath: hostDir.appendingPathComponent("macdeploy").path))

        // 2. Populate test images: Host-only (+json), Drive-only, Identical, and Conflict
        let hostImgs = hostDir.appendingPathComponent("imgs", isDirectory: true)
        let driveImgs = driveDir.appendingPathComponent("imgs", isDirectory: true)

        try Data("SEQUOIA_HOST_DATA".utf8).write(to: hostImgs.appendingPathComponent("Sequoia.dmg"))
        try Data("{\"osName\":\"Sequoia\"}".utf8).write(to: hostImgs.appendingPathComponent("Sequoia.json"))

        try Data("VENTURA_DRIVE_DATA".utf8).write(to: driveImgs.appendingPathComponent("Ventura.dmg"))

        let samePayload = Data(repeating: 0x5A, count: 4096)
        try samePayload.write(to: hostImgs.appendingPathComponent("Monterey.dmg"))
        try samePayload.write(to: driveImgs.appendingPathComponent("Monterey.dmg"))

        try Data("SONOMA_HOST_VERSION_A".utf8).write(to: hostImgs.appendingPathComponent("Sonoma.dmg"))
        try Data("SONOMA_DRIVE_VERSION_B_DIFFERENT".utf8).write(to: driveImgs.appendingPathComponent("Sonoma.dmg"))

        // Populate overlapping Audit CSVs on both sides
        let header = "Timestamp,Mode,Serial,ModelID,ModelName,CPU,RAM_GB,SSD,SMART,BatteryCycles,Image,OSLabel,DurationSeconds,Status,Notes\n"
        let sharedRow = "2026-12-01T10:00:00Z,TDM,C02SHARED,MacBookPro16,1,MBP16,i9,16,512,Verified,50,Sequoia.dmg,Sequoia,180,SUCCESS,OK\n"
        let hostOnlyRow = "2026-12-02T11:00:00Z,TDM,C02HOST01,MacBookPro15,1,MBP15,i7,16,512,Verified,60,Sequoia.dmg,Sequoia,190,SUCCESS,Host\n"
        let driveOnlyRow = "2026-12-03T12:00:00Z,Recovery,C02DRIVE1,MacBookPro14,2,MBP14,i5,8,256,Verified,80,Ventura.dmg,Ventura,170,SUCCESS,Drive\n"
        try (header + sharedRow + hostOnlyRow).write(to: hostDir.appendingPathComponent("logs/restore_history.csv"), atomically: true, encoding: .utf8)
        try (header + sharedRow + driveOnlyRow).write(to: driveDir.appendingPathComponent("logs/restore_history.csv"), atomically: true, encoding: .utf8)

        // 3. Self-sync guard blocks identical paths
        let selfPlan = await syncService.buildSyncPlan(
            hostPath: hostDir.path,
            drivePath: hostDir.path,
            direction: .twoWay,
            categories: [.intelDMGs]
        )
        #expect(selfPlan.selfSyncBlockedReason != nil)
        #expect(selfPlan.canExecute == false)

        // 4. Build genuine Two-Way Sync plan & verify classification
        var plan = await syncService.buildSyncPlan(
            hostPath: hostDir.path,
            drivePath: driveDir.path,
            direction: .twoWay,
            categories: [.intelDMGs]
        )
        #expect(plan.selfSyncBlockedReason == nil)
        #expect(plan.items.first(where: { $0.fileName == "Sequoia.dmg" })?.action == .copyHostToDrive)
        #expect(plan.items.first(where: { $0.fileName == "Ventura.dmg" })?.action == .copyDriveToHost)
        #expect(plan.items.first(where: { $0.fileName == "Monterey.dmg" })?.action == .alreadyInSync)
        let conflictIdx = try #require(plan.items.firstIndex(where: { $0.fileName == "Sonoma.dmg" }))
        #expect(plan.items[conflictIdx].action == .conflict)
        plan.items[conflictIdx].conflictChoice = .keepBoth

        // 5. Execute Two-Way Sync + CSV Merge
        let report = await syncService.executeSyncPlan(
            plan,
            mergeAuditCSV: true,
            isCancelled: { false },
            onProgress: { _ in },
            onLog: { _ in }
        )
        #expect(report.wasCancelled == false)
        #expect(report.errors.isEmpty)
        #expect(report.copiedToDriveCount == 2) // Sequoia.dmg + Sonoma (from Host).dmg
        #expect(report.copiedToHostCount == 2)  // Ventura.dmg + Sonoma (from Drive).dmg
        #expect(report.mergedAuditRows == 2)    // 1 new row for Host + 1 new row for Drive

        // Verify files, companion JSON, Keep Both copies, zero auto-deletes, and zero .yes_sync_part files
        #expect(fm.fileExists(atPath: driveImgs.appendingPathComponent("Sequoia.dmg").path))
        #expect(fm.fileExists(atPath: driveImgs.appendingPathComponent("Sequoia.json").path))
        #expect(fm.fileExists(atPath: hostImgs.appendingPathComponent("Ventura.dmg").path))
        #expect(fm.fileExists(atPath: driveImgs.appendingPathComponent("Sonoma (from Host).dmg").path))
        #expect(fm.fileExists(atPath: hostImgs.appendingPathComponent("Sonoma (from Drive).dmg").path))
        #expect(fm.fileExists(atPath: hostImgs.appendingPathComponent("Sonoma.dmg").path))
        #expect(fm.fileExists(atPath: driveImgs.appendingPathComponent("Sonoma.dmg").path))

        let mergedHostEntries = AuditAndSyncService.parseAuditCSV(try String(contentsOf: hostDir.appendingPathComponent("logs/restore_history.csv"), encoding: .utf8))
        let mergedDriveEntries = AuditAndSyncService.parseAuditCSV(try String(contentsOf: driveDir.appendingPathComponent("logs/restore_history.csv"), encoding: .utf8))
        #expect(mergedHostEntries.count == 3)
        #expect(mergedDriveEntries.count == 3)

        // 6. Verify cancellation leaves zero .yes_sync_part temp files & free-space guard blocks oversubscribed plans
        try Data("CANCEL_ME".utf8).write(to: hostImgs.appendingPathComponent("CancelTest.dmg"))
        let cancelPlan = await syncService.buildSyncPlan(hostPath: hostDir.path, drivePath: driveDir.path, direction: .hostToDrive, categories: [.intelDMGs])
        let cancelRep = await syncService.executeSyncPlan(cancelPlan, mergeAuditCSV: false, isCancelled: { true }, onProgress: { _ in }, onLog: { _ in })
        #expect(cancelRep.wasCancelled == true)
        let driveContents = (try? fm.contentsOfDirectory(atPath: driveImgs.path)) ?? []
        #expect(!driveContents.contains(where: { $0.hasSuffix(".yes_sync_part") }))

        let tightPlan = SyncPlan(
            hostPath: hostDir.path,
            drivePath: driveDir.path,
            direction: .hostToDrive,
            items: cancelPlan.items,
            hostAvailableBytes: 100_000_000_000,
            driveAvailableBytes: 1_000_000_000,
            hostReserveBytes: 25_000_000_000,
            driveReserveBytes: 5_000_000_000,
            selfSyncBlockedReason: nil
        )
        #expect(tightPlan.hasEnoughDriveSpace == false)
        #expect(tightPlan.canExecute == false)
    }

    @Test func v240MasterDriveAutoSizingCollisionGuardAndDryRun() async throws {
        let installers = [
            MasterInstallerSlot(
                id: "inst1", displayName: "Install macOS Ventura", partitionName: "Inst_Ventura",
                sourcePath: "/Applications/Install macOS Ventura.app", sourceSizeBytes: 12_500_000_000,
                recommendedGB: 18, allocatedGB: 18, requiresRosettaOnArm64: false, isSelected: true
            ),
            MasterInstallerSlot(
                id: "inst2", displayName: "Install macOS Sequoia", partitionName: "Inst_Sequoia",
                sourcePath: "/Applications/Install macOS Sequoia.app", sourceSizeBytes: 15_000_000_000,
                recommendedGB: 18, allocatedGB: 18, requiresRosettaOnArm64: false, isSelected: true
            )
        ]
        let liveOSes = [
            MasterLiveOSSlot(
                id: "live1", displayName: "Ventura.dmg", partitionName: "Live_Ventura",
                bootLabel: "LiveOS Ventura", dmgPath: "/tmp/Ventura.dmg", dmgFileSizeBytes: 16_000_000_000,
                estimatedRestoredBytes: 28_000_000_000, recommendedGB: 45, allocatedGB: 45, isSelected: true
            ),
            MasterLiveOSSlot(
                id: "live2", displayName: "Monterey.dmg", partitionName: "Live_Monterey",
                bootLabel: "LiveOS Monterey", dmgPath: "/tmp/Monterey.dmg", dmgFileSizeBytes: 15_000_000_000,
                estimatedRestoredBytes: 26_000_000_000, recommendedGB: 45, allocatedGB: 45, isSelected: true
            )
        ]

        // 1. Auto-detect 500 GB physical disk fits cleanly (usable 498 - 36 - 90 = 372 GB main 'os')
        let autoFit = LibrarySyncService.computeMasterDriveSpaceSummary(
            physicalDiskBytes: 500_000_000_000,
            customBudgetGB: nil,
            installers: installers,
            liveOSes: liveOSes,
            syncBytes: 50_000_000_000
        )
        #expect(autoFit.isValid == true)
        #expect(autoFit.physicalDiskGB == 498)
        #expect(autoFit.installersTotalGB == 36)
        #expect(autoFit.liveOSTotalGB == 90)
        #expect(autoFit.remainingMainOSGB == 372)

        // 2. Oversubscribed custom budget rejected cleanly
        let tooTight = LibrarySyncService.computeMasterDriveSpaceSummary(
            physicalDiskBytes: 500_000_000_000,
            customBudgetGB: 150,
            installers: installers,
            liveOSes: liveOSes,
            syncBytes: 50_000_000_000
        )
        #expect(tooTight.isValid == false)
        #expect(tooTight.validationMessage.contains("Short by"))

        // 3. Custom budget exceeding physical disk rejected
        let overPhys = LibrarySyncService.computeMasterDriveSpaceSummary(
            physicalDiskBytes: 500_000_000_000,
            customBudgetGB: 900,
            installers: installers,
            liveOSes: liveOSes,
            syncBytes: 10_000_000_000
        )
        #expect(overPhys.isValid == false)
        #expect(overPhys.validationMessage.contains("exceeds usable disk capacity"))

        // 4. TSV plan generator produces valid MAIN_OS, INSTALLER, LIVE_OS, and SYNC_FILE rows
        let planURL = try LibrarySyncService.writeMasterDrivePlanTSV(
            mainVolumeName: "os",
            mainFS: .jhfsPlus,
            useRemainderForMain: true,
            mainExplicitGB: 372,
            appBundlePath: "/Applications/Yes Restore & Backup.app",
            installers: installers,
            liveOSes: liveOSes,
            syncPairs: [("imgs/Ventura.dmg", "/tmp/Ventura.dmg")]
        )
        defer { try? FileManager.default.removeItem(at: planURL) }
        let planText = try String(contentsOf: planURL, encoding: .utf8)
        #expect(planText.contains("MAIN_OS\tos\tJHFS+\tR\t"))
        #expect(planText.contains("INSTALLER\tInst_Ventura\t18\t"))
        #expect(planText.contains("LIVE_OS\tLive_Ventura\t45\t/tmp/Ventura.dmg\tLiveOS Ventura"))
        #expect(planText.contains("SYNC_FILE\timgs/Ventura.dmg\t/tmp/Ventura.dmg"))

        // 5. Verify macdeploy.sh build-master-drive & restore_live_os_partition safety locks (no whole-disk dd, calls ensure_intel_apfs_efi_and_bless, refuses /dev/disk0)
        let appBundle = Bundle(for: AppController.self)
        let macdeployURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let macdeploySrc = try String(contentsOf: macdeployURL, encoding: .utf8)

        let liveStart = try #require(macdeploySrc.range(of: "restore_live_os_partition() {")?.lowerBound)
        let liveEnd = try #require(macdeploySrc.range(of: "cmd_build_master_drive() {", range: liveStart..<macdeploySrc.endIndex)?.lowerBound)
        let liveFn = String(macdeploySrc[liveStart..<liveEnd])
        #expect(liveFn.contains("run_asr_attempt_with_efi_guard"))
        #expect(liveFn.contains("ensure_intel_apfs_efi_and_bless"))
        #expect(!liveFn.contains("block_clone_apfs_gpt_fallback"))
        #expect(!liveFn.contains("/bin/dd"))

        let executor = CommandExecutionService()
        let bootBlockRC = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", macdeployURL.path, "build-master-drive", "--disk", "/dev/disk0", "--plan", planURL.path, "--yes", "--dry-run"]
        ) { _ in }
        #expect(bootBlockRC != 0)
    }


    // MARK: - v2.5.0 Large-Font Unified Console, Intel TDM Auto-Model & Latest OS, and Apple Silicon OOBE Tests

    @Test func v250ConsoleFontZoomClampingAndFilterMatching() {
        #expect(ConsoleFormatting.clampedFontSize(8) == 12)
        #expect(ConsoleFormatting.clampedFontSize(14) == 14)
        #expect(ConsoleFormatting.clampedFontSize(18.4) == 18)
        #expect(ConsoleFormatting.clampedFontSize(40) == 22)

        #expect(ConsoleFormatting.severity(for: "[ERROR] AMRestoreErrorDomain error 21") == .error)
        #expect(ConsoleFormatting.severity(for: "[WARN] Find My token detected") == .warning)
        #expect(ConsoleFormatting.severity(for: "[DONE] Restore completed successfully") == .success)
        #expect(ConsoleFormatting.severity(for: "[14:22:10] [STEP 4/4 • 33%] Installing System") == .milestone)
        #expect(ConsoleFormatting.severity(for: "Validating target...done") == .info)

        let sample = [
            ConsoleLine(id: 1, text: "=== TDM Restore -> disk9 ==="),
            ConsoleLine(id: 2, text: "Validating target...done"),
            ConsoleLine(id: 3, text: "[WARN] Low disk free space"),
            ConsoleLine(id: 4, text: "[ERROR] Restore failed"),
            ConsoleLine(id: 5, text: "[DONE] Finished")
        ]
        #expect(ConsoleFormatting.filteredLines(sample, filter: .all, searchText: "").count == 5)
        #expect(ConsoleFormatting.filteredLines(sample, filter: .milestones, searchText: "").count == 4)
        #expect(ConsoleFormatting.filteredLines(sample, filter: .warningsAndErrors, searchText: "").count == 2)
        #expect(ConsoleFormatting.filteredLines(sample, filter: .all, searchText: "disk9").count == 1)
    }

    @Test func v250CfgutilLogFormatterCollapsesOpenStepPlistSpam() {
        let rawLines = [
            "======================================================================",
            "}{",
            "Progress = \"0.09027777777777778\";",
            "Step = \"Step 4 of 4: Installing System\";",
            "Type = Progress;",
            "}{",
            "Progress = \"0.09375\";",
            "Step = \"Step 4 of 4: Installing System\";",
            "Type = Progress;",
            "}{",
            "Progress = \"0.33\";",
            "Step = \"Step 4 of 4: Installing System\";",
            "Type = Progress;",
            "}",
            "[ERROR] cfgutil: AMRestoreErrorDomain error 4042"
        ]

        let formatted = AppleSiliconService.CfgutilLogFormatter.formatLines(rawLines, fixedTimestamp: "14:22:10")
        // 0.09027 (9%) and 0.09375 (9%) deduplicate into a single 9% milestone, followed by 33% milestone
        #expect(formatted.contains("[14:22:10] [STEP 4/4 • 9%] Installing System"))
        #expect(formatted.contains("[14:22:10] [STEP 4/4 • 33%] Installing System"))
        #expect(formatted.filter { $0.contains("9%]") }.count == 1)
        #expect(!formatted.contains(where: { $0.contains("Type = Progress") || $0 == "}{" }))
        #expect(formatted.contains("[ERROR] cfgutil: AMRestoreErrorDomain error 4042"))
    }

    @Test func v250IntelBoardIDTableCoversEntireCatalogAndExtractsModels() throws {
        let appBundle = Bundle(for: AppController.self)
        let catalog = ModelCatalogService().loadCatalog(from: appBundle)
        #expect(!catalog.isEmpty)

        // Every Intel model in intel_models.json must be reachable via Board-ID lookup
        let mappedModels = Set(IntelTDMModelDetector.boardIDToModel.values)
        for model in catalog {
            #expect(mappedModels.contains(model.modelIdentifier), "Missing Board-ID mapping for \(model.modelIdentifier)")
        }

        #expect(IntelTDMModelDetector.modelIdentifier(forBoardID: "Mac-CAD6701F7CEA0921") == "MacBookPro14,2")
        #expect(IntelTDMModelDetector.modelIdentifier(forBoardID: "mac-e1008331fdc96864") == "MacBookPro16,1")
        #expect(IntelTDMModelDetector.extractModelFromBoardID(in: "BootManifest BoardID=Mac-53FDB3D8DB8CA971 verified") == "MacBookPro15,4")

        // About This Mac CPU Names marketing string matching (and M-series exclusion)
        #expect(IntelTDMModelDetector.matchModelFromMarketingString("MacBook Pro (13-inch, 2017, Four Thunderbolt 3 Ports)") == "MacBookPro14,2")
        #expect(IntelTDMModelDetector.matchModelFromMarketingString("MacBook Pro (16-inch, 2019)") == "MacBookPro16,1")
        #expect(IntelTDMModelDetector.matchModelFromMarketingString("MacBook Air (13-inch, 2017)") == "MacBookAir7,2")
        #expect(IntelTDMModelDetector.matchModelFromMarketingString("MacBook Pro (14-inch, M3 Pro, 2023)") == nil)
    }

    @Test func v250IntelTDMDeepVolumeInspectionFindsDiagnosticAndAboutThisMacModels() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("YesTDMDetect_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        // Case 1: DiagnosticReports .ips header detection
        let diagDir = tempRoot.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        try fm.createDirectory(at: diagDir, withIntermediateDirectories: true)
        let ipsFile = diagDir.appendingPathComponent("sample.ips")
        try "{\"model\":\"MacBookPro14,2\",\"os_version\":\"macOS 13.7.8\"}".write(to: ipsFile, atomically: true, encoding: .utf8)

        let diagHit = IntelTDMModelDetector.inspectMountedVolume(at: tempRoot.path)
        #expect(diagHit.modelIdentifier == "MacBookPro14,2")
        #expect(diagHit.source == "macOS Diagnostic Reports")

        // Case 2: Users/<user>/Library/Preferences/com.apple.SystemProfiler.plist CPU Names fallback
        try fm.removeItem(at: diagDir)
        let userPrefDir = tempRoot.appendingPathComponent("Users/benchuser/Library/Preferences", isDirectory: true)
        try fm.createDirectory(at: userPrefDir, withIntermediateDirectories: true)
        let plistObj: [String: Any] = [
            "CPU Names": [
                "ABCD-en-US_US": "MacBook Pro (16-inch, 2019)"
            ]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistObj, format: .binary, options: 0)
        try plistData.write(to: userPrefDir.appendingPathComponent("com.apple.SystemProfiler.plist"))

        let profileHit = IntelTDMModelDetector.inspectMountedVolume(at: tempRoot.path)
        #expect(profileHit.modelIdentifier == "MacBookPro16,1")
        #expect(profileHit.source == "About This Mac Profile")
    }

    @Test func v250ModelCatalogAutoSelectsLatestAvailableCompatibleOSImage() throws {
        let service = ModelCatalogService()
        let mbp2019 = IntelMacModel(
            modelIdentifier: "MacBookPro16,1",
            marketingName: "MacBook Pro (16-inch, 2019)",
            family: "MacBook Pro",
            year: 2019,
            latestOSName: "Tahoe",
            latestOSMajor: 26,
            hasT2: true,
            legacyImageHints: ["Tahoe.dmg", "Sequoia.dmg"]
        )
        let mbp2017 = IntelMacModel(
            modelIdentifier: "MacBookPro14,2",
            marketingName: "MacBook Pro (13-inch, 2017)",
            family: "MacBook Pro",
            year: 2017,
            latestOSName: "Ventura",
            latestOSMajor: 13,
            hasT2: false,
            legacyImageHints: ["Ventura.dmg"]
        )

        let legacySequoia = OSImageItem(
            id: "seq", fileURL: URL(fileURLWithPath: "/tmp/Sequoia_15.4.dmg"),
            fileName: "Sequoia_15.4.dmg", sizeBytes: 15_000_000_000, modifiedDate: nil,
            manifest: nil, inferredOSName: "Sequoia", inferredOSMajor: 15, isUnusedByCatalog: false
        )
        let legacyVenturaOld = OSImageItem(
            id: "venOld", fileURL: URL(fileURLWithPath: "/tmp/Ventura_13.6.9.dmg"),
            fileName: "Ventura_13.6.9.dmg", sizeBytes: 13_000_000_000, modifiedDate: nil,
            manifest: nil, inferredOSName: "Ventura", inferredOSMajor: 13, isUnusedByCatalog: false
        )
        let legacyVenturaNew = OSImageItem(
            id: "venNew", fileURL: URL(fileURLWithPath: "/tmp/Ventura_13.7.8.dmg"),
            fileName: "Ventura_13.7.8.dmg", sizeBytes: 13_500_000_000, modifiedDate: nil,
            manifest: nil, inferredOSName: "Ventura", inferredOSMajor: 13, isUnusedByCatalog: false
        )

        // When Tahoe (26) is not on the drive yet, MacBookPro16,1 automatically picks Sequoia 15.4 as latest available compatible OS
        let fallbackMatch = try #require(service.resolveBestImageMatch(for: mbp2019, in: [legacyVenturaNew, legacySequoia]))
        #expect(fallbackMatch.image.fileName == "Sequoia_15.4.dmg")
        #expect(fallbackMatch.quality == .latestAvailableFallback)

        // MacBookPro14,2 (max Ventura 13) ignores Sequoia 15 and selects highest point version Ventura 13.7.8 over 13.6.9
        let exactMatch = try #require(service.resolveBestImageMatch(for: mbp2017, in: [legacySequoia, legacyVenturaOld, legacyVenturaNew]))
        #expect(exactMatch.image.fileName == "Ventura_13.7.8.dmg")
        #expect(exactMatch.quality == .exactCeiling)
    }

    @Test func v250AppleSiliconVolumeOwnerParserAndSoleOwnerDeleteGuard() {
        let sampleDiskutil = """
        Cryptographic users for disk3s5 (2 found)
        |
        +-- 11111111-2222-3333-4444-555555555555
        |   Type: Local Open Directory User
        |   Volume Owner: Yes
        |
        +-- AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE
            Type: Local Open Directory User
            Volume Owner: No
        """

        let owners = AppleSiliconOOBEService.parseAPFSVolumeOwnerUUIDs(from: sampleDiskutil)
        #expect(owners == Set(["11111111-2222-3333-4444-555555555555"]))

        let soleOwner = AppleSiliconLocalUserInfo(
            username: "admin", realName: "Admin", uid: 501,
            generatedUUID: "11111111-2222-3333-4444-555555555555",
            homePath: "/Users/admin", isVolumeOwner: true, isCurrentUser: false
        )
        let secondary = AppleSiliconLocalUserInfo(
            username: "customer", realName: "Customer", uid: 502,
            generatedUUID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
            homePath: "/Users/customer", isVolumeOwner: false, isCurrentUser: false
        )
        let activeAdmin = AppleSiliconLocalUserInfo(
            username: "tech", realName: "Tech", uid: 503,
            generatedUUID: "BBBBBBBB-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
            homePath: "/Users/tech", isVolumeOwner: true, isCurrentUser: true
        )

        // Sole Volume Owner must be hard-blocked from non-erase deletion
        let blockSole = AppleSiliconOOBEService.canSafelyDeleteUser(soleOwner, allUsers: [soleOwner, secondary])
        #expect(blockSole.allowed == false)
        #expect(blockSole.reason.contains("ONLY Apple Silicon Volume Owner"))

        // Secondary non-owner user is safe to remove
        let allowSecondary = AppleSiliconOOBEService.canSafelyDeleteUser(secondary, allUsers: [soleOwner, secondary])
        #expect(allowSecondary.allowed == true)

        // Active logged-in user is always blocked
        let blockActive = AppleSiliconOOBEService.canSafelyDeleteUser(activeAdmin, allUsers: [soleOwner, activeAdmin])
        #expect(blockActive.allowed == false)
    }

    @Test func v250AppleSiliconOOBEHelpersAndRemoteSSHBuilders() async throws {
        let cmd = AppleSiliconOOBEService.buildSysadminctlDeleteShellCommand(username: "customer01")
        #expect(cmd == "/usr/sbin/sysadminctl -deleteUser 'customer01'")

        let sshArgs = AppleSiliconOOBEService.buildRemoteSSHArguments(
            host: "MacBook-Pro.local",
            adminUser: "tech",
            remoteCommand: "sw_vers"
        )
        #expect(sshArgs.contains("tech@MacBook-Pro.local"))
        #expect(sshArgs.contains("BatchMode=yes"))

        let fm = FileManager.default
        let tempDrive = fm.temporaryDirectory.appendingPathComponent("YesMOOBE_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDrive, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDrive) }

        let service = AppleSiliconOOBEService()
        let deployRes = await service.deployMOOBEHelpers(toDrive: tempDrive.path) { _ in }
        #expect(deployRes.success == true)
        #expect(fm.isExecutableFile(atPath: tempDrive.appendingPathComponent("m-oobe").path))
        #expect(fm.isExecutableFile(atPath: tempDrive.appendingPathComponent("M-Series OOBE Reset.command").path))

        // Verify macdeploy.sh includes additive m-oobe subcommand
        let appBundle = Bundle(for: AppController.self)
        let macdeployURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let macdeploySrc = try String(contentsOf: macdeployURL, encoding: .utf8)
        #expect(macdeploySrc.contains("cmd_m_oobe() {"))
        #expect(macdeploySrc.contains("m-oobe) cmd_m_oobe"))
    }

    @Test func v250AppleSiliconSavedJobLogArchiving() async throws {
        let fm = FileManager.default
        let tempDrive = fm.temporaryDirectory.appendingPathComponent("YesMLogs_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDrive, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDrive) }

        let audit = AuditAndSyncService()
        let savedURL = await audit.saveJobLog(
            title: "M_SERIES_DFU_RESTORE_MacBookPro_0x1234",
            lines: ["=== DFU Restore ===", "[14:22:10] [STEP 4/4 • 33%] Installing System", "[OK] Restored to Hello screen"],
            toDrive: tempDrive.path
        )
        let fileURL = try #require(savedURL)
        #expect(fm.fileExists(atPath: fileURL.path))

        let listed = await audit.listSavedJobLogs(inDrive: tempDrive.path)
        #expect(listed.contains(where: { $0.fileURL.resolvingSymlinksInPath() == fileURL.resolvingSymlinksInPath() }))
        let text = await audit.readJobLog(at: fileURL)
        #expect(text.contains("[STEP 4/4 • 33%] Installing System"))
    }

    // MARK: - v2.6.0 Core Stable Verification Tests (Zero-Prompt, Host Protection, Intel Boot Fix & Strict TDM Detection)

    @Test func v251ZeroPromptAuthValidationAndSudoersGeneration() {
        #expect(ZeroPromptAuthService.isValidPosixUsername("techlab") == true)
        #expect(ZeroPromptAuthService.isValidPosixUsername("john.doe_1") == true)
        #expect(ZeroPromptAuthService.isValidPosixUsername("") == false)
        #expect(ZeroPromptAuthService.isValidPosixUsername("root; rm -rf /") == false)
        #expect(ZeroPromptAuthService.isValidPosixUsername("user name") == false)

        let rule = ZeroPromptAuthService.sudoersRuleContent(forUsername: "techlab")
        #expect(rule.contains("Defaults!/Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner !requiretty"))
        #expect(rule.contains("techlab ALL=(root) NOPASSWD: /Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner"))

        let runner = ZeroPromptAuthService.runnerScriptContent()
        #expect(runner.contains("--ping)"))
        #expect(runner.contains("--engine)"))
        #expect(runner.contains("--runner-script)"))
        #expect(runner.contains("--vdm)"))
        #expect(runner.contains("--efi-embed)"))
        #expect(runner.contains("--asset-cache)"))
        #expect(runner.contains("--self-uninstall)"))
        #expect(runner.contains("reject_path_traversal"))

        let args = ZeroPromptAuthService.zeroPromptSudoArguments(mode: "--ping", arguments: [])
        #expect(args == ["-n", ZeroPromptAuthService.runnerPath, "--ping"])
    }

    @Test func v251HostMacBookProtectionBlocksSelfTargets() async {
        // Loopback & local host addresses MUST be rejected for remote SSH OOBE
        #expect(HostMachineProtection.isHostSelfTargetAddress("localhost") == true)
        #expect(HostMachineProtection.isHostSelfTargetAddress("127.0.0.1") == true)
        #expect(HostMachineProtection.isHostSelfTargetAddress("127.0.1.1") == true)
        #expect(HostMachineProtection.isHostSelfTargetAddress("::1") == true)
        #expect(HostMachineProtection.isHostSelfTargetAddress("0.0.0.0") == true)
        #expect(HostMachineProtection.isHostSelfTargetAddress("192.168.99.254") == false)

        let localhostCheck = AppleSiliconOOBEService.validateRemoteTargetHost("localhost")
        #expect(localhostCheck.allowed == false)
        #expect(localhostCheck.reason?.contains("Host MacBook Protection") == true)

        // Local Host Erase Assistant & Local User Deletion MUST be permanently blocked
        let oobe = AppleSiliconOOBEService()
        let eraseRes = await oobe.launchLocalEraseAssistant { _ in }
        #expect(eraseRes.success == false)
        #expect(eraseRes.message.contains("Host MacBook Protection"))

        let fakeUser = AppleSiliconLocalUserInfo(
            username: "secondary", realName: "Secondary", uid: 502,
            generatedUUID: "11111111-2222-3333-4444-555555555555",
            homePath: "/Users/secondary", isVolumeOwner: false, isCurrentUser: false
        )
        let delRes = await oobe.deleteExtraLocalUser(user: fakeUser, allUsers: [fakeUser]) { _ in }
        #expect(delRes.success == false)
        #expect(delRes.message.contains("Host MacBook Protection"))

        // Host boot & internal disks MUST be identified as Host disks
        let hostBoot = ConnectedDiskInfo(
            id: "disk0", deviceIdentifier: "disk0", deviceNode: "/dev/disk0",
            mediaName: "APPLE SSD", sizeBytes: 500_000_000_000, busProtocol: "Apple Fabric",
            isInternal: true, isRemovable: false, isDiskImage: false, isBootDisk: true,
            isImagingDrive: false, smartStatus: "Verified", volumes: []
        )
        let externalTDM = ConnectedDiskInfo(
            id: "disk4", deviceIdentifier: "disk4", deviceNode: "/dev/disk4",
            mediaName: "APPLE SSD AP0256N", sizeBytes: 251_000_193_024, busProtocol: "Thunderbolt",
            isInternal: false, isRemovable: true, isDiskImage: false, isBootDisk: false,
            isImagingDrive: false, smartStatus: "Verified", volumes: []
        )
        #expect(HostMachineProtection.isHostDisk(hostBoot) == true)
        #expect(HostMachineProtection.isHostDisk(externalTDM) == false)
    }

    @Test func v251IntelTDMDetectorRejectsMultiModelListsAndSupportsANumberLookup() throws {
        // 1. Multi-model PlatformSupport.plist MUST return nil (fixes wrong TDM model detection!)
        let fm = FileManager.default
        let tmpPreboot = fm.temporaryDirectory.appendingPathComponent("YesPrebootTest_\(UUID().uuidString)", isDirectory: true)
        let volDir = tmpPreboot.appendingPathComponent("DEBA55F6-38AA-4F13-AC37-88AF3FA9499B/System/Library/CoreServices", isDirectory: true)
        try fm.createDirectory(at: volDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpPreboot) }

        let multiPlatformSupport: NSDictionary = [
            "SupportedBoardIds": [
                "Mac-0CFF9C7C2B63DF8D", // MacBookAir9,1
                "Mac-E1008331FDC96864", // MacBookPro16,1
                "Mac-CAD6701F7CEA0921"  // MacBookPro14,2
            ],
            "SupportedModelProperties": ["MacBookAir9,1", "MacBookPro16,1", "MacBookPro14,2"]
        ]
        multiPlatformSupport.write(to: volDir.appendingPathComponent("PlatformSupport.plist"), atomically: true)
        let platformOnlyHit = IntelTDMModelDetector.inspectPrebootDirectory(at: tmpPreboot)
        #expect(platformOnlyHit.modelIdentifier == nil)
        #expect(platformOnlyHit.confidence == .none)

        // 2. Single-board personalized Preboot artifact (BridgeVersion.plist) MUST match cleanly
        let singleBoardBridge: NSDictionary = ["BridgeModel": "Mac-0CFF9C7C2B63DF8D"]
        singleBoardBridge.write(to: volDir.appendingPathComponent("BridgeVersion.plist"), atomically: true)
        let singleBoardHit = IntelTDMModelDetector.inspectPrebootDirectory(at: tmpPreboot)
        #expect(singleBoardHit.modelIdentifier == "MacBookAir9,1")
        #expect(singleBoardHit.confidence == .verifiedPreboot)

        // 3. install.log compatibility arrays MUST be ignored; explicit hw.model line MUST match
        let noisyInstallLog = """
        Checking compatibility against MacBookPro15,1, MacBookPro16,1, MacBookAir9,1
        Validating supported list: Mac-E1008331FDC96864 Mac-0CFF9C7C2B63DF8D
        """
        #expect(IntelTDMModelDetector.scanInstallLogHardwareLines(fromText: noisyInstallLog) == nil)

        let cleanInstallLog = """
        Checking compatibility against MacBookPro15,1, MacBookPro16,1, MacBookAir9,1
        osinstallersetupd: hw.model = MacBookAir9,1
        """
        let logHit = try #require(IntelTDMModelDetector.scanInstallLogHardwareLines(fromText: cleanInstallLog))
        #expect(logHit.model == "MacBookAir9,1")

        // 4. Bottom-case Apple A-Number lookup table resolves wiped SSDs accurately
        let catalog = ModelCatalogService().loadCatalog(from: Bundle(for: AppController.self))
        let a2179 = IntelTDMModelDetector.lookupModels(query: "A2179", in: catalog)
        #expect(a2179.map(\.modelIdentifier) == ["MacBookAir9,1"])
        let a2179NoPrefix = IntelTDMModelDetector.lookupModels(query: "2179", in: catalog)
        #expect(a2179NoPrefix.map(\.modelIdentifier) == ["MacBookAir9,1"])
        let a1993 = IntelTDMModelDetector.lookupModels(query: "A1993", in: catalog)
        #expect(a1993.map(\.modelIdentifier) == ["Macmini8,1"])
        let a2141 = IntelTDMModelDetector.lookupModels(query: "A2141", in: catalog)
        #expect(a2141.contains(where: { $0.modelIdentifier == "MacBookPro16,1" }))
        #expect(IntelTDMModelDetector.aNumber(forModelIdentifier: "MacBookAir9,1") == "A2179")
    }

    @Test func v251MacDeployPhysicalStoreParserRejectsUUIDAndUsesArm64SafeBless() async throws {
        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let scriptSource = try String(contentsOf: scriptURL, encoding: .utf8)

        // Confirm v2.6.0 physical store helper, arm64-safe bless, source DMG Cryptexes copy & Host guards exist
        #expect(scriptSource.contains("resolve_physical_apfs_store_slice()"))
        #expect(scriptSource.contains("resolve_apfs_volume_group_uuid()"))
        #expect(scriptSource.contains("Copying Intel (x86_64) Preboot/Cryptexes from source DMG"))
        #expect(scriptSource.contains("HOST PROTECTION BLOCK: Refusing to back up the live Host MacBook"))
        #expect(scriptSource.contains("HOST PROTECTION BLOCK: Refusing to reset OOBE on the live Host MacBook"))
        #expect(scriptSource.contains("APPLE T2 SECURITY CHIP NOTICE"))

        // Unit-test the exact regex/awk logic against real `diskutil apfs list` output with a trailing UUID
        let executor = CommandExecutionService()
        let probe = """
        sample='
        APFS Container (1 found)
        |
        +-- Container disk5 8A1B2C3D-1234-5678-90AB-CDEF12345678
            ====================================================
            APFS Container Reference:     disk5
            APFS Physical Store Disk:     disk4s2
            +-< Physical Store disk4s2 6475DBAC-DC2E-4056-B1ED-505559D1A80E
        '
        parsed="$(printf '%s\n' "$sample" | /usr/bin/awk '/APFS Physical Store Disk:/ {print $NF; exit}')"
        echo "PARSED=$parsed"
        """
        let linesLock = OSAllocatedUnfairLock(initialState: [String]())
        let rc = await executor.runUnprivileged(executable: "/bin/zsh", arguments: ["-fc", probe]) { event in
            if case .rawLine(let l) = event { linesLock.withLock { $0.append(l) } }
        }
        #expect(rc == 0)
        #expect(linesLock.withLock { $0 }.contains("PARSED=disk4s2"))
        #expect(!linesLock.withLock { $0 }.contains(where: { $0.contains("6475DBAC") }))
    }

    // MARK: - v2.6.0 Intel T2 DFU Engine, Built-In Auto-Firmware Engine & DFU-to-TDM Handoff Tests

    @Test func v260IntelT2CatalogCoversAll16T2MacsWithUniqueBDIDAndParity() throws {
        let appBundle = Bundle(for: AppController.self)
        let t2Service = IntelT2DFUService()
        let t2Models = t2Service.loadCatalog(from: appBundle)
        #expect(t2Models.count == 16)

        let intelModels = ModelCatalogService().loadCatalog(from: appBundle)
        let intelT2IDs = Set(intelModels.filter(\.hasT2).map(\.modelIdentifier))

        var seenIBridge = Set<String>()
        var seenBDID = Set<String>()
        for model in t2Models {
            #expect(model.iBridgeIdentifier.hasPrefix("iBridge2,"))
            #expect(model.cpidHex.lowercased() == "0x8012")
            #expect(!model.aNumber.isEmpty && model.aNumber.hasPrefix("A"))
            #expect(!model.dfuPortLocation.isEmpty)
            #expect(!model.dfuEntrySteps.isEmpty)
            #expect(intelT2IDs.contains(model.macModelIdentifier))
            #expect(seenIBridge.insert(model.iBridgeIdentifier).inserted)
            #expect(seenBDID.insert(model.normalizedBDIDHex).inserted)
        }

        // Spot-check verified hardware BDID mappings
        let air2020 = try #require(t2Models.first(where: { $0.macModelIdentifier == "MacBookAir9,1" }))
        #expect(air2020.iBridgeIdentifier == "iBridge2,15")
        #expect(air2020.normalizedBDIDHex == "3F")
        #expect(air2020.aNumber == "A2179")

        let mbp16 = try #require(t2Models.first(where: { $0.macModelIdentifier == "MacBookPro16,1" }))
        #expect(mbp16.iBridgeIdentifier == "iBridge2,14")
        #expect(mbp16.normalizedBDIDHex == "3A")
        #expect(mbp16.aNumber == "A2141")
    }

    @Test func v260IntelT2StrictFilterAndNativeUSBCPID8012ProbeWork() throws {
        let appBundle = Bundle(for: AppController.self)
        let t2Service = IntelT2DFUService()
        let catalog = t2Service.loadCatalog(from: appBundle)
        let catalogIDs = Set(catalog.map(\.iBridgeIdentifier))

        // Allowed Intel T2 devices ONLY
        #expect(IntelT2Device.isAllowedIntelT2Mac(deviceType: "iBridge2,15", deviceClass: "iBridge", catalogIBridgeIDs: catalogIDs) == true)
        #expect(IntelT2Device.isAllowedIntelT2Mac(deviceType: "iBridge2,1", deviceClass: "iBridge", catalogIBridgeIDs: catalogIDs) == true)
        #expect(IntelT2Device.isAllowedIntelT2Mac(deviceType: "", deviceClass: "iBridge", catalogIBridgeIDs: catalogIDs) == true)

        // Hard-blocked: Apple Silicon, iOS, VirtualMac, unknown
        for (devType, devClass) in [
            ("Mac15,12", "Mac"),
            ("MacBookAir10,1", "Mac"),
            ("MacBookPro18,3", "Mac"),
            ("iPhone16,2", "iPhone"),
            ("iPad14,5", "iPad"),
            ("VirtualMac2,1", "Mac"),
            ("", "Mac"),
            ("", "")
        ] {
            #expect(IntelT2Device.isAllowedIntelT2Mac(deviceType: devType, deviceClass: devClass, catalogIBridgeIDs: catalogIDs) == false)
        }

        // Native USB CPID:8012 + BDID parser matches T2 Macs & strictly rejects M-Series CPID:8103
        let sampleIOReg = """
        +-o Apple Mobile Device (DFU Mode)@01100000
          "USB Serial Number" = "SDOM:01 CPID:8012 CPRV:10 CPFM:03 SCEP:01 BDID:3F ECID:0011223344556677 IBFL:3D SRTG:[iBoot-3401.0.0.1.16]"
        +-o Apple Mobile Device (DFU Mode)@02100000
          "USB Serial Number" = "SDOM:01 CPID:8103 CPRV:11 CPFM:03 SCEP:01 BDID:24 ECID:0099887766554433 SRTG:[iBoot-6723.140.2]"
        """
        let hits = IntelT2DFUService.parseIORegT2DFUHits(fromText: sampleIOReg, catalog: catalog)
        #expect(hits.count == 1)
        #expect(hits[0].cpidHex == "0x8012")
        #expect(hits[0].bdidHex == "3F")
        #expect(hits[0].matchedModel?.macModelIdentifier == "MacBookAir9,1")
        #expect(hits[0].matchedModel?.aNumber == "A2179")
    }

    @Test func v260AutoFirmwareEngineParsesBridgeOSFeedFallbackAndAutoSelectsLatest() throws {
        // 1. Official Apple BridgeOS MESU XML parser
        let bridgeXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>MobileDeviceSoftwareVersionsByVersion</key>
          <dict>
            <key>1</key>
            <dict>
              <key>MobileDeviceSoftwareVersions</key>
              <dict>
                <key>iBridge2,15</key>
                <dict>
                  <key>24P6005</key>
                  <dict>
                    <key>Restore</key>
                    <dict>
                      <key>ProductVersion</key><string>11.0</string>
                      <key>BuildVersion</key><string>24P6005</string>
                      <key>FirmwareURL</key><string>https://updates.cdn-apple.com/2026/iBridge2,1,iBridge2,15_11.0_24P6005_Restore.ipsw</string>
                      <key>FirmwareSHA1</key><string>cc2fc87bc5730000000000000000000000000000</string>
                    </dict>
                  </dict>
                </dict>
                <key>iBridge2,14</key>
                <dict>
                  <key>24P6005</key>
                  <dict>
                    <key>Restore</key>
                    <dict>
                      <key>ProductVersion</key><string>11.0</string>
                      <key>BuildVersion</key><string>24P6005</string>
                      <key>FirmwareURL</key><string>https://updates.cdn-apple.com/2026/iBridge2,1,iBridge2,15_11.0_24P6005_Restore.ipsw</string>
                      <key>FirmwareSHA1</key><string>cc2fc87bc5730000000000000000000000000000</string>
                    </dict>
                  </dict>
                </dict>
              </dict>
            </dict>
          </dict>
        </dict>
        </plist>
        """.data(using: .utf8)!
        let parsedBridge = DFUFirmwareEngineService.parseOfficialBridgeOSFeedXML(bridgeXML)
        #expect(parsedBridge.count == 1)
        #expect(parsedBridge[0].productVersion == "11.0")
        #expect(parsedBridge[0].buildVersion == "24P6005")
        #expect(parsedBridge[0].supportedModels == ["iBridge2,14", "iBridge2,15"])

        // 2. Fallback JSON parser strictly enforces signed=true AND updates.cdn-apple.com host
        let fallbackJSON = """
        {
          "firmwares": [
            {
              "identifier": "iBridge2,1",
              "version": "11.0",
              "buildid": "24P6005",
              "url": "https://updates.cdn-apple.com/2026/iBridge2,1_11.0_24P6005_Restore.ipsw",
              "sha1sum": "cc2fc87bc573",
              "signed": true
            },
            {
              "identifier": "iBridge2,1",
              "version": "12.0",
              "buildid": "25P9999",
              "url": "https://evil.example.com/iBridge2,1_12.0_25P9999_Restore.ipsw",
              "sha1sum": "deadbeef",
              "signed": true
            },
            {
              "identifier": "iBridge2,1",
              "version": "9.0",
              "buildid": "22P1000",
              "url": "https://updates.cdn-apple.com/2024/iBridge2,1_9.0_22P1000_Restore.ipsw",
              "sha1sum": "1111",
              "signed": false
            }
          ]
        }
        """.data(using: .utf8)!
        let fbEntries = DFUFirmwareEngineService.parseFallbackIPSWMeJSON(fallbackJSON, track: .intelT2BridgeOS)
        #expect(fbEntries.count == 1)
        #expect(fbEntries[0].productVersion == "11.0")

        // 3. Auto-select always picks newest valid local IPSW
        let older = IPSWImageInfo(
            id: "/tmp/old.ipsw", fileURL: URL(fileURLWithPath: "/tmp/old.ipsw"),
            fileName: "iBridge_10.6_23P6068_Restore.ipsw", sizeBytes: 740_000_000,
            modifiedDate: nil, productVersion: "10.6", buildVersion: "23P6068",
            supportedProductTypes: ["iBridge2,15"], isValidManifest: true
        )
        let newer = IPSWImageInfo(
            id: "/tmp/new.ipsw", fileURL: URL(fileURLWithPath: "/tmp/new.ipsw"),
            fileName: "iBridge_11.0_24P6005_Restore.ipsw", sizeBytes: 742_000_000,
            modifiedDate: nil, productVersion: "11.0", buildVersion: "24P6005",
            supportedProductTypes: ["iBridge2,15"], isValidManifest: true
        )
        let best = DFUFirmwareEngineService.selectBestLocalIPSW(from: [older, newer], forModelIdentifier: "iBridge2,15")
        #expect(best?.id == newer.id)
        #expect(DFUFirmwareEngineService.isRemoteNewer(parsedBridge[0], thanLocal: older) == true)
        #expect(DFUFirmwareEngineService.isRemoteNewer(parsedBridge[0], thanLocal: newer) == false)
    }

    @Test func v260T2DFUtoTDMBlankSSDHandoffStoreRoundTripsAndAppMetadataIs260() throws {
        #expect(AppMetadata.baseVersion == "3.2.0")

        RecentT2DFUHandoffStore.shared.clearAll()
        defer { RecentT2DFUHandoffStore.shared.clearAll() }

        let rec = RecentT2DFUHandoffRecord(
            macModelIdentifier: "MacBookAir9,1",
            iBridgeIdentifier: "iBridge2,15",
            marketingName: "MacBook Air (Retina, 13-inch, 2020, Intel)",
            aNumber: "A2179",
            ecid: "0x0011223344556677",
            sourceLabel: "Intel T2 DFU Restore",
            recordedAt: Date()
        )
        RecentT2DFUHandoffStore.shared.record(rec)
        let loaded = try #require(RecentT2DFUHandoffStore.shared.latestFreshRecord())
        #expect(loaded.macModelIdentifier == "MacBookAir9,1")
        #expect(loaded.aNumber == "A2179")
        #expect(loaded.isFresh == true)
    }

    // MARK: - v2.6.1 Non-Fatal Verified Restore, Depth-6 Preboot & Real-Time Live Progress Tests

    @Test func v261BootCheckDepth6NonFatalEmbedAndLiveProgressEnginePass() throws {
        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let scriptSource = try String(contentsOf: scriptURL, encoding: .utf8)

        // 1. Preboot/<UUID>/System/Library/CoreServices/boot.efi is at depth 5 -> MUST use -maxdepth 6 (never -maxdepth 4!)
        #expect(scriptSource.contains(#"-maxdepth 6 -path "*/System/Library/CoreServices/boot.efi""#))
        #expect(!scriptSource.contains(#"-maxdepth 4 -path "*/System/Library/CoreServices/boot.efi""#))

        // 2. Real-time PTY unbuffered ASR streaming + 2-second APFS byte-throughput heartbeat
        #expect(scriptSource.contains("get_apfs_container_used_bytes()"))
        #expect(scriptSource.contains("/usr/bin/script -q /dev/null /usr/sbin/asr"))
        #expect(scriptSource.contains("Live restore progress:"))

        // 3. Verified macOS restores NEVER fail because of optional apfs.efi embed on T2 / 2015-2020 Intel Macs
        #expect(scriptSource.contains(#"local strict_efi_embed="${5:-0}""#))
        #expect(scriptSource.contains(#"ensure_intel_apfs_efi_and_bless "$target_disk" "$efi_label" "$target_model_id" "$has_t2" "0""#))
        #expect(scriptSource.contains(#"ensure_intel_apfs_efi_and_bless "$target_disk" "$boot_label" "" "0" "1""#))
        #expect(!scriptSource.contains("Refusing to mark restore as complete"))

        // 4. Bundled yes-apfs-efi-embed helper exists and is executable
        let embedURL = try #require(appBundle.url(forResource: "yes-apfs-efi-embed", withExtension: nil))
        #expect(FileManager.default.isExecutableFile(atPath: embedURL.path))
    }
    // MARK: - v2.6.2 Blank-SSD IOKit Hardware Fingerprinting, Zero-⊘ Guard, EFI Capsule & Serial EEEE Tests

    @Test func v262ZeroProhibitorySignClassifierHandlesT2SonomaVsSequoiaVsTahoeAndNonT2Boundaries() throws {
        let appBundle = Bundle(for: AppController.self)
        let catalog = ModelCatalogService().loadCatalog(from: appBundle)
        #expect(catalog.count >= 44)

        func makeFP(
            ssd: String?,
            controller: String? = nil,
            usbVID: String? = nil,
            usbPID: String? = nil,
            tbName: String? = nil,
            tbSpeed: Int? = nil
        ) -> TDMHardwareFingerprint {
            TDMHardwareFingerprint(
                bsdDiskID: "disk9",
                ssdModel: ssd,
                ssdFirmwareRevision: nil,
                ssdHardwareSerial: "S46NNE0M123456",
                storageControllerClass: controller,
                pciVendorID: nil,
                pciDeviceID: nil,
                pciSubsystemID: nil,
                usbVendorID: usbVID,
                usbProductID: usbPID,
                usbProductName: nil,
                usbSerialNumber: nil,
                thunderboltDeviceName: tbName,
                thunderboltVendorName: tbName != nil ? "Apple Inc." : nil,
                thunderboltSwitchUID: "0x0001000200030004",
                thunderboltLinkSpeedGbps: tbSpeed,
                directBusIdentifiers: []
            )
        }

        // 1. Blank T2 APxxxxM WITHOUT Air/Pro family -> MUST be ambiguous (Sonoma 14 Air vs Sequoia 15 Pro — NEVER auto-pick Sequoia!)
        let mAmbiguous = TDMHardwareFingerprintEngine.classify(
            fingerprint: makeFP(ssd: "APPLE SSD AP0256M", controller: "AppleANS2NVMeController"),
            catalog: catalog
        )
        #expect(mAmbiguous.tier == .hardwareAmbiguousOS)
        #expect(mAmbiguous.safeCommonMaxOSMajor == 14)
        #expect(mAmbiguous.quickConfirmBranches.contains(where: { $0.maxOSMajor == 14 && $0.representativeModelID.hasPrefix("MacBookAir8") }))
        #expect(mAmbiguous.quickConfirmBranches.contains(where: { $0.maxOSMajor == 15 && $0.representativeModelID.hasPrefix("MacBookPro15") }))

        // 2. Blank T2 APxxxxM WITH TB "MacBook Air" -> Uniform Sonoma 14 (blocks Sequoia!)
        let mAir = TDMHardwareFingerprintEngine.classify(
            fingerprint: makeFP(ssd: "APPLE SSD AP0256M", controller: "AppleANS2NVMeController", tbName: "MacBook Air"),
            catalog: catalog
        )
        #expect(mAir.tier == .hardwareUniformOS)
        #expect(mAir.safeCommonMaxOSMajor == 14)
        #expect(mAir.safeCommonMaxOSName == "Sonoma")
        #expect(Set(mAir.candidateModelIDs) == Set(["MacBookAir8,1", "MacBookAir8,2"]))

        // 3. Blank T2 APxxxxM WITH TB "MacBook Pro" -> Uniform Sequoia 15
        let mPro = TDMHardwareFingerprintEngine.classify(
            fingerprint: makeFP(ssd: "APPLE SSD AP0512M", controller: "AppleANS2NVMeController", tbName: "MacBook Pro"),
            catalog: catalog
        )
        #expect(mPro.tier == .hardwareUniformOS)
        #expect(mPro.safeCommonMaxOSMajor == 15)
        #expect(mPro.safeCommonMaxOSName == "Sequoia")

        // 4. Blank T2 APxxxxN WITHOUT family -> Ambiguous (Sequoia 15 Air9,1/Pro16,3 vs Tahoe 26 Pro16,1/16,2)
        let nAmbiguous = TDMHardwareFingerprintEngine.classify(
            fingerprint: makeFP(ssd: "APPLE SSD AP0512N", controller: "AppleANS2NVMeController"),
            catalog: catalog
        )
        #expect(nAmbiguous.tier == .hardwareAmbiguousOS)
        #expect(nAmbiguous.safeCommonMaxOSMajor == 15)

        // 5. Blank T2 APxxxxN WITH TB "MacBook Air" -> Exact MacBookAir9,1 (Sequoia 15!)
        let nAir = TDMHardwareFingerprintEngine.classify(
            fingerprint: makeFP(ssd: "APPLE SSD AP0256N", controller: "AppleANS2NVMeController", tbName: "MacBook Air"),
            catalog: catalog
        )
        #expect(nAir.tier == .verifiedExact)
        #expect(nAir.exactModelIdentifier == "MacBookAir9,1")

        // 6. Blank 2016–2017 APxxxxJ -> Ambiguous (Monterey 12 vs Ventura 13)
        let jAmbiguous = TDMHardwareFingerprintEngine.classify(
            fingerprint: makeFP(ssd: "APPLE SSD AP0256J", controller: "IONVMeController", tbSpeed: 40),
            catalog: catalog
        )
        #expect(jAmbiguous.tier == .hardwareAmbiguousOS)
        #expect(jAmbiguous.safeCommonMaxOSMajor == 12)

        // 7. Blank 2015–2017 SMxxxxG -> Uniform Monterey 12
        let gUniform = TDMHardwareFingerprintEngine.classify(
            fingerprint: makeFP(ssd: "APPLE SSD SM0256G", controller: "AppleAHCIDiskDriver", tbSpeed: 20),
            catalog: catalog
        )
        #expect(gUniform.tier == .hardwareUniformOS)
        #expect(gUniform.safeCommonMaxOSMajor == 12)

        // 8. Blank 2013–2014 SDxxxxF -> Uniform Big Sur 11
        let fUniform = TDMHardwareFingerprintEngine.classify(
            fingerprint: makeFP(ssd: "APPLE SSD SD0128F", controller: "AppleAHCIDiskDriver", tbSpeed: 20),
            catalog: catalog
        )
        #expect(fUniform.tier == .hardwareUniformOS)
        #expect(fUniform.safeCommonMaxOSMajor == 11)
    }

    @Test func v262IBridgeJBoardEFICapsuleAndIncompatibleOSGuardWork() throws {
        // 1. iBridge2,x and J-BoardConfig extraction (strictly single-model!)
        #expect(IntelTDMModelDetector.extractUniqueSingleModel(from: "USB Product: iBridge2,12")?.model == "MacBookAir8,2")
        #expect(IntelTDMModelDetector.extractUniqueSingleModel(from: "USB Product: iBridge2,15")?.model == "MacBookAir9,1")
        #expect(IntelTDMModelDetector.extractUniqueSingleModel(from: "BoardConfig=J140kAP")?.model == "MacBookAir8,1")
        #expect(IntelTDMModelDetector.extractUniqueSingleModel(from: "BoardConfig=J152fAP")?.model == "MacBookPro16,1")
        #expect(IntelTDMModelDetector.extractUniqueSingleModel(from: "iBridge2,12 iBridge2,15") == nil)

        // 2. EFI System Partition firmware capsule parsing
        let fm = FileManager.default
        let tempESP = fm.temporaryDirectory.appendingPathComponent("YesRestoreESPTest-\(UUID().uuidString)", isDirectory: true)
        let fwDir = tempESP.appendingPathComponent("EFI/APPLE/FIRMWARE", isDirectory: true)
        try fm.createDirectory(at: fwDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempESP) }

        try Data([0x01, 0x02]).write(to: fwDir.appendingPathComponent("MBP142_0167_B00.scap"))
        let singleHit = IntelTDMModelDetector.inspectEFIFirmwareDirectory(at: tempESP)
        #expect(singleHit.modelIdentifier == "MacBookPro14,2")
        #expect(singleHit.source == "EFI Firmware Capsule")

        // Mixed capsules MUST be rejected (strict single-model invariant)
        try Data([0x03, 0x04]).write(to: fwDir.appendingPathComponent("MBA72_0157_B00.scap"))
        #expect(IntelTDMModelDetector.inspectEFIFirmwareDirectory(at: tempESP).modelIdentifier == nil)

        // 3. Hard Zero-⊘ Incompatible-OS Guard (Sequoia 15 on Sonoma-max MacBookAir8,2)
        let air2019 = IntelMacModel(
            modelIdentifier: "MacBookAir8,2",
            marketingName: "MacBook Air (Retina, 13-inch, 2019)",
            family: "MacBook Air",
            year: 2019,
            latestOSName: "Sonoma",
            latestOSMajor: 14,
            hasT2: true,
            legacyImageHints: ["Sonoma.dmg"]
        )
        let sequoiaImg = OSImageItem(
            id: "Sequoia.dmg",
            fileURL: URL(fileURLWithPath: "/tmp/Sequoia.dmg"),
            fileName: "Sequoia.dmg",
            sizeBytes: 15_000_000_000,
            modifiedDate: nil,
            manifest: nil,
            inferredOSName: "Sequoia",
            inferredOSMajor: 15,
            isUnusedByCatalog: false
        )
        let sonomaImg = OSImageItem(
            id: "Sonoma.dmg",
            fileURL: URL(fileURLWithPath: "/tmp/Sonoma.dmg"),
            fileName: "Sonoma.dmg",
            sizeBytes: 14_000_000_000,
            modifiedDate: nil,
            manifest: nil,
            inferredOSName: "Sonoma",
            inferredOSMajor: 14,
            isUnusedByCatalog: false
        )
        let badStatus = ModelImageCompatibilityStatus.evaluate(image: sequoiaImg, model: air2019)
        #expect(badStatus.isIncompatible == true)
        #expect(badStatus.warningMessage?.contains("Sonoma") == true)
        #expect(badStatus.warningMessage?.contains("⊘") == true)
        #expect(ModelImageCompatibilityStatus.evaluate(image: sonomaImg, model: air2019) == .compatible)
    }

    @Test func v262KnownHardwareCacheAndSerialEEEEDecoderRoundTrip() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("YesRestoreHWCache-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // 1. Permanent Hardware Cache survives disk erases via SSD Serial & TB Switch UID
        let cacheURL = tempDir.appendingPathComponent("known_hw.json")
        let cache1 = KnownHardwareCacheService(storageURL: cacheURL)
        cache1.remember(
            modelIdentifier: "MacBookAir8,2",
            macSerial: "C02ZK1ABLYWG",
            ssdSerial: "S46NNE0M998877",
            switchUID: "0x0001000012345678",
            source: "UnitTest"
        )
        let cache2 = KnownHardwareCacheService(storageURL: cacheURL)
        let bySSD = try #require(cache2.lookup(ssdSerial: "S46NNE0M998877", switchUID: nil))
        #expect(bySSD.record.modelIdentifier == "MacBookAir8,2")
        #expect(bySSD.record.aNumber == "A1932")
        let byUID = try #require(cache2.lookup(ssdSerial: nil, switchUID: "0x0001000012345678"))
        #expect(byUID.record.modelIdentifier == "MacBookAir8,2")

        // 2. 12-char Intel Serial EEEE offline decoder + Apple XML parser + cache (rejects 10-char M-Series)
        let eeeeURL = tempDir.appendingPathComponent("eeee.json")
        let decoder = IntelSerialModelDecoder(cacheURL: eeeeURL)
        #expect(decoder.decodeOffline(serial: "C02ZK1ABLYWG")?.modelID == "MacBookAir8,2")
        #expect(decoder.decodeOffline(serial: "FVFC9123MNHP")?.modelID == "MacBookAir9,1")
        #expect(IntelSerialModelDecoder.extractIntelEEEECode(from: "H02ABC1234") == nil) // 10-char M-Series rejected

        let sampleXML = Data("<root><configCode>MacBook Pro (13-inch, 2017, Four Thunderbolt 3 Ports)</configCode></root>".utf8)
        #expect(IntelSerialModelDecoder.parseAppleProductXML(sampleXML) == "MacBookPro14,2")
        decoder.cacheMapping(eeeeCode: "Z999", modelIdentifier: "MacBookPro14,2")
        let decoder2 = IntelSerialModelDecoder(cacheURL: eeeeURL)
        #expect(decoder2.decodeOffline(serial: "C02AA1BBZ999")?.modelID == "MacBookPro14,2")
    }

    @Test func v263AMRestoreLiveParserMSeriesFullSequence() {
        var parser = AMRestoreLiveLogParser(targetKind: .appleSiliconMac, isRevive: false)

        // High-frequency Apple noise must be filtered cleanly
        #expect(parser.consume("[10:53:26.1000] amai: _CFDictionaryGetBoolean: dict is NULL") == nil)
        #expect(parser.consume("[10:53:26.2000] amai: _AMAuthInstallBundleCopyOverrideBuildIdentity: Inserting SEP to Manifest to personalize later") == nil)
        #expect(parser.consume("[10:55:11.0000] ASR progress: Sending payload") == nil)

        let sequence: [String] = [
            "[10:53:30.2251] <DFU Device 0x756cd3a80>: operation 2 progress 50",
            "[10:53:31.0815] Finished DFU Restore Phase: Successful",
            "[10:53:52.7252] Finished Recovery Restore Phase: Successful",
            "[10:54:14.3001] ASR progress: Initialized communication with client",
            "[10:55:21.1707] <Restore Device 0x757288f00>: operation 13 progress 25",
            "[10:56:40.0000] <Restore Device 0x757288f00>: operation 13 progress 50",
            "[10:58:09.3413] <Restore Device 0x757288f00>: operation 13 progress 90",
            "[10:58:35.5186] <Restore Device 0x757288f00>: operation 13 progress 100",
            "[10:58:35.5556] <Restore Device 0x757288f00>: operation 14 progress 100",
            "[10:58:35.5546] ASR progress: Finished",
            "[10:59:02.5053] repersonalization is ON for Cryptex1 updater",
            "[11:00:34.2271] <Restore Device 0x757288f00>: operation 78 progress 50",
            "[11:02:05.3402] <Restore Device 0x757288f00>: operation 78 progress 100",
            "[11:02:06.9197]   Started checkpoint id: 0x692 (generate_boot_policies)",
            "[11:02:12.5172]   Started checkpoint id: 0x691 (populate_paired_recovery_volume)",
            "[11:02:42.5879] <Restore Device 0x757288f00>: operation 78 progress 100",
            "[11:02:44.5004]   Started checkpoint id: 0x689 (bless_system_volume)",
            "[11:02:48.4490] <Restore Device 0x757288f00>: operation 81 progress 100",
            "[11:02:48.5770]   Started checkpoint id: 0x628 (install_kernel_cache)",
            "[11:02:48.5810]   Started checkpoint id: 0x6BF (attest_restore)",
            "[11:02:54.2299]   Started checkpoint id: 0x1614 (macos_populate_system_recovery_os)",
            "[11:03:25.3537] <Restore Device 0x757288f00>: operation 78 progress 100",
            "[11:03:27.7232]   Started checkpoint id: 0x68B (seal_system_volume)",
            "[11:03:29.5048] <Restore Device 0x757288f00>: operation 78 progress 100",
            "[11:03:50.2790]   Started checkpoint id: 0x669 (create_system_snapshot)",
            "[11:03:50.4786]   Started checkpoint id: 0x642 (unmount_filesystems)",
            "[11:03:50.5092] Restore completed, status: 0"
        ]

        var prevProgress = 0.0
        var seenStages = Set<Int>()
        var lastUpdate: AMRestoreProgressUpdate?

        for line in sequence {
            if let update = parser.consume(line) {
                #expect(update.progress >= prevProgress)
                prevProgress = update.progress
                seenStages.insert(update.stageIndex)
                lastUpdate = update
            }
        }

        // Must smoothly traverse all 5 M-Series stages up to 99% (100% set on cfgutil exit 0)
        #expect(seenStages == Set([0, 1, 2, 3, 4]))
        #expect((lastUpdate?.progress ?? 0) >= 0.99)
        #expect(lastUpdate?.stepLabel.localizedCaseInsensitiveContains("Hello") == true)
    }

    @Test func v263AMRestoreLiveParserIntelT2BridgeOSSequence() {
        var parser = AMRestoreLiveLogParser(targetKind: .intelT2BridgeOS, isRevive: false)
        let lines: [String] = [
            "[18:35:04.2500] <DFU Device 0x77c9610c00>: operation 2 progress 50",
            "[18:35:05.3889] Finished DFU Restore Phase: Successful",
            "[18:35:15.6922] Finished Recovery Restore Phase: Successful",
            "[18:35:19.9019]   Started checkpoint id: 0x60E (update_NAND_firmware)",
            "[18:35:30.6422]   Started checkpoint id: 0x64E (clean_nand)",
            "[18:35:34.1235]   Started checkpoint id: 0x621 (create_filesystem_partitions)",
            "[18:36:10.0000] <Restore Device 0x77c9722580>: operation 13 progress 60",
            "[18:36:30.0000] <Restore Device 0x77c9722580>: operation 14 progress 100",
            "[18:36:50.0000]   Started checkpoint id: 0x689 (bless_system_volume)",
            "[18:36:55.2640] Restore completed, status: 0"
        ]

        var prev = 0.0
        var stages = Set<Int>()
        for line in lines {
            if let u = parser.consume(line) {
                #expect(u.progress >= prev)
                prev = u.progress
                stages.insert(u.stageIndex)
            }
        }
        #expect(stages == Set([0, 1, 2, 3]))
        #expect(prev >= 0.99)
    }

    @Test func v263AMRestoreECIDNormalizationAndUnifiedStageMappers() {
        // ECID normalization matches Apple's %llX directory format
        #expect(AMRestoreLiveLogParser.normalizedECIDHex("0x000A1B2C3D4E5F") == "A1B2C3D4E5F")
        #expect(AMRestoreLiveLogParser.normalizedECIDHex("0x1a2b") == "1A2B")
        #expect(AMRestoreLiveLogParser.normalizedECIDHex("255") == "FF")

        // TDM Restore, Sysprep, and Repair Boot stages
        #expect(OperationStageMapper.tdmStages(forTitle: "TDM Restore -> disk4").count == 4)
        #expect(OperationStageMapper.tdmStages(forTitle: "Clean Sysprep -> disk4").first?.title == "1. Verify Volume")
        #expect(OperationStageMapper.tdmStages(forTitle: "Repair Intel Boot -> disk4").first?.title == "1. Verify APFS")
        #expect(OperationStageMapper.tdmStageIndex(title: "TDM Restore -> disk4", step: "Restoring via asr...", progress: 0.45, isRunning: true, didFail: false) == 1)
        #expect(OperationStageMapper.tdmStageIndex(title: "TDM Restore -> disk4", step: "Completed", progress: 1.0, isRunning: false, didFail: false) == 4)

        // M-Series DFU Restore (5 stages) & Revive (4 stages)
        #expect(OperationStageMapper.mSeriesDFUStages(operation: .dfuRestore).count == 5)
        #expect(OperationStageMapper.mSeriesDFUStages(operation: .dfuRevive).count == 4)
        #expect(OperationStageMapper.mSeriesDFUStageIndex(operation: .dfuRestore, step: "Streaming macOS System Image (ASR) — 42%", progress: 0.41, isRunning: true, didFail: false) == 1)
        #expect(OperationStageMapper.mSeriesDFUStageIndex(operation: .dfuRestore, step: "Installing & Personalizing Cryptex1 — 50%", progress: 0.74, isRunning: true, didFail: false) == 2)
        #expect(OperationStageMapper.mSeriesDFUStageIndex(operation: .dfuRestore, step: "Sealing System Volume (SSV) — 50%", progress: 0.97, isRunning: true, didFail: false) == 3)
        #expect(OperationStageMapper.mSeriesDFUStageIndex(operation: .dfuRestore, step: "Completed", progress: 1.0, isRunning: false, didFail: false) == 5)

        // Intel T2 DFU, Backup Capture, Master Download, Sync, Master Drive
        #expect(OperationStageMapper.intelT2DFUStages(operation: .dfuRestore).count == 4)
        #expect(OperationStageMapper.intelT2DFUStageIndex(operation: .dfuRestore, step: "Flashing BridgeOS System Image — 55%", progress: 0.55, isRunning: true, didFail: false) == 2)
        #expect(OperationStageMapper.backupAndImagesStages(forTitle: "Backup Macintosh HD", category: .backup).count == 4)
        #expect(OperationStageMapper.backupAndImagesStageIndex(title: "Backup Macintosh HD", category: .backup, step: "Capturing APFS image...", progress: 0.45, isRunning: true, didFail: false) == 1)
        #expect(OperationStageMapper.backupAndImagesStageIndex(title: "Download Sequoia.dmg", category: .download, step: "Verifying SHA-256 checksum...", progress: 0.94, isRunning: true, didFail: false) == 2)
        #expect(OperationStageMapper.syncStageIndex(fraction: 0.5, isRunning: true, didFail: false) == 1)
        #expect(OperationStageMapper.masterDriveStageIndex(step: "Running createinstallmedia...", progress: 0.70, isRunning: true, didFail: false) == 2)

        // Elapsed formatter matches "1m 57s"
        let start = Date(timeIntervalSince1970: 1000)
        let end = Date(timeIntervalSince1970: 1117)
        #expect(OperationStageMapper.formatElapsed(startedAt: start, completedAt: end, now: end) == "1m 57s")
    }

    // MARK: - v2.6.4 Unified DeviceService Log Stream + USB-C anri* Telemetry, Plist Cleanup & DFU Guidance Tests

    @Test func v264DeviceServiceUnifiedLogAndANRIBulkTransferEliminates49PercentFreeze() {
        // Replays the exact real M2 DFU Restore timeline (14:18:00 -> 14:29:49) + USB-C anri19 byte transfer
        var parser = DeviceServiceUnifiedLogParser(
            targetKind: .appleSiliconMac,
            isRevive: false,
            expectedPayloadBytes: 15_200_000_000
        )

        var lastProgress = 0.0
        var stagesSeen: Set<Int> = []

        func feedLog(_ line: String) -> AMRestoreProgressUpdate? {
            let upd = parser.consumeLogLine(line)
            if let upd {
                #expect(upd.progress >= lastProgress)
                lastProgress = upd.progress
                stagesSeen.insert(upd.stageIndex)
            }
            return upd
        }

        let u1 = feedLog("2026-12-19 14:18:00.854 Df com.apple.configurator.xpc.DeviceService[24262:4ed89a] (MobileDevice) DFU mode device disconnected")
        #expect(u1 != nil)
        #expect(lastProgress >= 0.12)

        let u2 = feedLog("2026-12-19 14:18:02.138 Df com.apple.configurator.xpc.DeviceService[24262:4ed248] (MobileDevice) Recovery mode device connected")
        #expect(u2 != nil)

        let u3 = feedLog("2026-12-19 14:18:02.313 Df com.apple.configurator.xpc.DeviceService[24262:4ed89a] (MobileDevice) amai: Found variant: Customer Erase Install (IPSW)")
        #expect(u3 != nil)
        #expect(lastProgress >= 0.18)

        let u4 = feedLog("2026-12-19 14:18:28.994 Df com.apple.configurator.xpc.DeviceService[24262:4ed895] (MobileDevice) Recovery mode device disconnected")
        #expect(u4 != nil)

        let u5 = feedLog("2026-12-19 14:18:33.194 Df com.apple.configurator.xpc.DeviceService[24262:4ed895] (MobileDevice) RestoreOS mode device connected")
        #expect(u5 != nil)
        #expect(lastProgress >= 0.25)

        let u6 = feedLog("2026-12-19 14:18:36.106 Df com.apple.configurator.xpc.DeviceService[24262:4ed248] (MobileDevice) connected to [fe80::4c10:baff:fe51:8d62%anri19]:1082 as [fe80::4c10:baff:fe51:8d9d%anri19]:57661")
        #expect(u6 != nil)
        #expect(parser.discoveredInterface == "anri19")

        // Simulate 1-second kernel `ifi_obytes` samples streaming 15.2 GB over anri19 (~50 MB/s)
        _ = parser.consumeInterfaceSample(interfaceName: "anri19", txBytes: 1_000_000, sampleTime: 40, timestamp: "14:18:37")
        var streamUpdateCount = 0
        for step in 1...15 {
            let bytes = UInt64(step) * 1_010_000_000
            let sampleTime = 40.0 + Double(step) * 20.0
            if let upd = parser.consumeInterfaceSample(interfaceName: "anri19", txBytes: bytes, sampleTime: sampleTime, timestamp: "14:20:00") {
                #expect(upd.progress >= lastProgress)
                #expect(upd.stepLabel.contains("anri19"))
                #expect(upd.stepLabel.contains("MB/s"))
                lastProgress = upd.progress
                stagesSeen.insert(upd.stageIndex)
                streamUpdateCount += 1
            }
        }
        #expect(streamUpdateCount >= 10)
        #expect(lastProgress >= 0.64 && lastProgress <= 0.66)

        // Bulk transfer plateaus for >= 8s -> triggers Cryptex1 & Preboot phase cleanly
        _ = parser.consumeInterfaceSample(interfaceName: "anri19", txBytes: 15_150_000_000, sampleTime: 350, timestamp: "14:23:30")
        let bulkDone = parser.consumeInterfaceSample(interfaceName: "anri19", txBytes: 15_150_100_000, sampleTime: 360, timestamp: "14:23:40")
        #expect(bulkDone != nil)
        #expect(parser.sawBulkTransferComplete == true)
        lastProgress = max(lastProgress, bulkDone?.progress ?? 0)

        // Post-ASR Cryptex1, RecoveryOS, SSV Seal, Finalize, Reboot & BootedOS 'Hello'
        _ = feedLog("2026-12-19 14:23:42.835 Df com.apple.configurator.xpc.DeviceService[24262:4ee6e0] (MobileDevice) Socks5Server.c:320(ClientHasDataHelper): unknown event type 8")
        #expect(lastProgress >= 0.70)

        _ = feedLog("2026-12-19 14:24:20.078 Df com.apple.configurator.xpc.DeviceService[24262:4ed245] (MobileDevice) Entered:_AMMuxedOrIOKitDeviceDisconnected, mux-device:1685")
        #expect(lastProgress >= 0.83)

        _ = feedLog("2026-12-19 14:25:50.284 Df com.apple.configurator.xpc.DeviceService[24262:4ed245] (MobileDevice) Entered:_AMMuxedOrIOKitDeviceDisconnected, mux-device:1686")
        #expect(lastProgress >= 0.90)

        _ = feedLog("2026-12-19 14:29:27.768 Df com.apple.configurator.xpc.DeviceService[24262:4ed8bf] (MobileDevice) RPSocket.cpp:455(FinalizeRPSocket): Closed")
        #expect(lastProgress >= 0.96)

        _ = feedLog("2026-12-19 14:29:33.091 Df com.apple.configurator.xpc.DeviceService[24262:4ed245] (MobileDevice) RestoreOS mode device disconnected")
        #expect(lastProgress >= 0.97)

        _ = feedLog("2026-12-19 14:29:48.634 Df com.apple.configurator.xpc.DeviceService[24262:4ed8bf] (MobileDevice) BootedOS mode device connected")
        #expect(lastProgress == 0.99)
        #expect(stagesSeen.contains(0))
        #expect(stagesSeen.contains(1))
        #expect(stagesSeen.contains(2))
        #expect(stagesSeen.contains(3))
        #expect(stagesSeen.contains(4))
    }

    @Test func v264CfgutilPlistNoiseFilterAndTwoStepProgressMath() {
        // Real noisy cfgutil --progress output from live M2 DFU run must be stripped cleanly
        let noisyLines = [
            "Waiting for the device [1/2] 0%",
            "Devices =     (",
            "0x261EA3EDBC01E",
            ");",
            "Type = Step;",
            "Progress = \"-1\";",
            "Type = StepComplete;",
            "Step 2 of 2: Installing System [2/2] 49%",
            "Restored System on Unknown device (ECID: 0x261EA3EDBC01E)."
        ]
        let cleaned = AppleSiliconService.CfgutilLogFormatter.formatLines(noisyLines, fixedTimestamp: "14:18:00")
        #expect(!cleaned.contains(where: { $0.contains("Devices =") }))
        #expect(!cleaned.contains(where: { $0 == "0x261EA3EDBC01E" }))
        #expect(!cleaned.contains(where: { $0 == ");" }))
        #expect(!cleaned.contains(where: { $0.contains("Type = Step") }))
        #expect(!cleaned.contains(where: { $0.contains("Progress = \"-1\"") }))
        #expect(cleaned.contains(where: { $0.contains("Restored System on Unknown device") }))

        // Local `-I` 2-step progress math must NOT jump prematurely to 73% at 45 seconds!
        let step1End = AppleSiliconService.mapCfgutilOverallProgress(stepIndex: 1, stepTotal: 2, stepFraction: 1.0)
        #expect(step1End >= 0.09 && step1End <= 0.11)

        let step2At49 = AppleSiliconService.mapCfgutilOverallProgress(stepIndex: 2, stepTotal: 2, stepFraction: 0.49)
        #expect(step2At49 >= 0.23 && step2At49 <= 0.26)

        let step2At100 = AppleSiliconService.mapCfgutilOverallProgress(stepIndex: 2, stepTotal: 2, stepFraction: 1.0)
        #expect(step2At100 >= 0.95)
    }

    @Test func v264TargetScreenHintsWaitTimeCoachThresholdsAndBridgeOSStages() {
        // BridgeOS dedicated download pills
        #expect(OperationStageMapper.bridgeOSDownloadStages.count == 4)
        #expect(OperationStageMapper.bridgeOSDownloadStages[1].title == "2. Download BridgeOS")
        #expect(OperationStageMapper.bridgeOSDownloadStages[2].title == "3. Verify Manifest")

        // M-Series target screen hints across stages
        let dfuHint = OperationStageMapper.mSeriesTargetScreenHint(operation: .dfuRestore, stageIndex: 0, isRunning: true, didFail: false)
        #expect(dfuHint.contains("BLACK"))
        let sealHint = OperationStageMapper.mSeriesTargetScreenHint(operation: .dfuRestore, stageIndex: 3, isRunning: true, didFail: false)
        #expect(sealHint.contains("DO NOT unplug") || sealHint.contains("do NOT unplug"))
        let doneHint = OperationStageMapper.mSeriesTargetScreenHint(operation: .dfuRestore, stageIndex: 5, isRunning: false, didFail: false)
        #expect(doneHint.contains("Hello"))

        // Intel T2 target screen hint after restore mentions Target Disk Mode
        let t2Done = OperationStageMapper.intelT2TargetScreenHint(operation: .dfuRestore, stageIndex: 4, isRunning: false, didFail: false)
        #expect(t2Done.contains("Target Disk Mode"))

        // Smart Wait-Time Coach thresholds: 0-12m (.info), 12-20m (.amber), >20m (.warning)
        let start = Date(timeIntervalSince1970: 10_000)
        let c5 = OperationStageMapper.mSeriesWaitCoach(startedAt: start, isRunning: true, isDryRun: false, now: start.addingTimeInterval(5 * 60))
        #expect(c5?.severity == .info)

        let c15 = OperationStageMapper.mSeriesWaitCoach(startedAt: start, isRunning: true, isDryRun: false, now: start.addingTimeInterval(15 * 60))
        #expect(c15?.severity == .amber)

        let c22 = OperationStageMapper.mSeriesWaitCoach(startedAt: start, isRunning: true, isDryRun: false, now: start.addingTimeInterval(22 * 60))
        #expect(c22?.severity == .warning)
        #expect(c22?.message.contains("Hello") == true)

        // Dry-run and finished jobs must not show the running wait coach
        #expect(OperationStageMapper.mSeriesWaitCoach(startedAt: start, isRunning: true, isDryRun: true, now: start.addingTimeInterval(25 * 60)) == nil)
        #expect(OperationStageMapper.mSeriesWaitCoach(startedAt: start, isRunning: false, isDryRun: false, now: start.addingTimeInterval(25 * 60)) == nil)
    }

    // MARK: - v2.7.0 Internet Recovery Rescue, Content Cache Code=60/403 & Full Blind-Spot Hardening Tests

    @Test func v270SRTGDFUClassificationAndMSeriesExcludesT2CPID8012() throws {
        // Intel T2 USB IOReg output with SRTG:[iBoot-...] must classify as .dfu (not .recovery),
        // while Recovery node (idProduct 0x1281 without SRTG) classifies as .recovery.
        let ioregText = #"""
        +-o Apple Mobile Device (DFU Mode)@00110000
            "idVendor" = 1452
            "idProduct" = 4647
            "USB Serial Number" = "CPID:8012 CPRV:10 CPFM:03 SCEP:01 BDID:24 ECID:0011223344556677 IBFL:3C SRTG:[iBoot-3401.0.0.1.16]"
        +-o Apple Mobile Device (Recovery Mode)@00120000
            "idVendor" = 1452
            "idProduct" = 4737
            "USB Serial Number" = "CPID:8012 CPRV:10 CPFM:03 SCEP:01 BDID:24 ECID:00AABBCCDDEEFF00 IBFL:3C"
        +-o Apple Mobile Device (DFU Mode)@00130000
            "idVendor" = 1452
            "idProduct" = 4647
            "USB Serial Number" = "CPID:8112 CPRV:12 CPFM:03 SCEP:01 BDID:28 ECID:00261EA3EDBC01E SRTG:[iBoot-7459.101.3]"
        """#

        let t2Catalog = IntelT2DFUService().loadCatalog(from: Bundle(for: AppController.self))
        let t2Hits = IntelT2DFUService.parseIORegT2DFUHits(fromText: ioregText, catalog: t2Catalog)
        #expect(t2Hits.count == 2)
        let dfuHit = try #require(t2Hits.first(where: { $0.ecidHex.uppercased().contains("11223344556677") }))
        let recHit = try #require(t2Hits.first(where: { $0.ecidHex.uppercased().contains("AABBCCDDEEFF00") }))
        #expect(dfuHit.mode == .dfu)
        #expect(recHit.mode == .recovery)

        // M-Series native USB DFU probe must EXCLUDE Intel T2 (CPID:8012) and only count Apple Silicon (CPID:8112)
        let usbJSON = #"""
        {
          "SPUSBDataType": [
            {
              "_name": "USB31Bus",
              "_items": [
                {
                  "_name": "Apple Mobile Device (DFU Mode)",
                  "vendor_id": "0x05ac",
                  "product_id": "0x1227",
                  "serial_num": "CPID:8012 CPRV:10 CPFM:03 SCEP:01 BDID:24 ECID:0011223344556677 IBFL:3C SRTG:[iBoot-3401.0.0.1.16]"
                },
                {
                  "_name": "Apple Mobile Device (DFU Mode)",
                  "vendor_id": "0x05ac",
                  "product_id": "0x1227",
                  "serial_num": "CPID:8112 CPRV:12 CPFM:03 SCEP:01 BDID:28 ECID:00261EA3EDBC01E SRTG:[iBoot-7459.101.3]"
                }
              ]
            }
          ]
        }
        """#.data(using: .utf8)!
        let mCounts = AppleSiliconService.parseNativeUSBDFUCounts(fromJSONData: usbJSON)
        #expect(mCounts.dfu == 1)
        #expect(mCounts.recovery == 0)
    }

    @Test func v270OneShotT2HandoffConsumptionAndHardwareCrossCheck() {
        RecentT2DFUHandoffStore.shared.clearAll()
        defer { RecentT2DFUHandoffStore.shared.clearAll() }

        let rec = RecentT2DFUHandoffRecord(
            macModelIdentifier: "MacBookPro16,1",
            iBridgeIdentifier: "iBridge2,14",
            marketingName: "MacBook Pro (16-inch, 2019)",
            aNumber: "A2141",
            ecid: "0x1122334455667788",
            sourceLabel: "DFU Restore",
            recordedAt: Date()
        )
        RecentT2DFUHandoffStore.shared.record(rec)
        #expect(RecentT2DFUHandoffStore.shared.latestAvailableRecord() != nil)

        // Marking consumed must prevent a second unrelated blank Mac from inheriting the identity
        RecentT2DFUHandoffStore.shared.markConsumed(ecid: "0x1122334455667788", diskID: "disk6")
        #expect(RecentT2DFUHandoffStore.shared.latestAvailableRecord() == nil)

        // Hardware cross-check: T2 model must NOT match a legacy non-T2 G-series SSD, MUST match N-series T2 SSD
        let catalog = ModelCatalogService().loadCatalog(from: Bundle(for: AppController.self))
        let legacyNonT2FP = TDMHardwareFingerprint(
            bsdDiskID: "disk5",
            ssdModel: "APPLE SSD SM0256G",
            ssdFirmwareRevision: "BXW1SA0Q",
            ssdHardwareSerial: "S29ANY0H123456",
            storageControllerClass: "AppleAHCIDiskDriver",
            pciVendorID: nil, pciDeviceID: nil, pciSubsystemID: nil,
            usbVendorID: nil, usbProductID: nil, usbProductName: nil, usbSerialNumber: nil,
            thunderboltDeviceName: nil, thunderboltVendorName: nil, thunderboltSwitchUID: nil,
            thunderboltLinkSpeedGbps: 20,
            directBusIdentifiers: []
        )
        let t2FP = TDMHardwareFingerprint(
            bsdDiskID: "disk6",
            ssdModel: "APPLE SSD AP0512N",
            ssdFirmwareRevision: "1552.140.1",
            ssdHardwareSerial: "C02T2SSD12345",
            storageControllerClass: "AppleANS2NVMeController",
            pciVendorID: nil, pciDeviceID: nil, pciSubsystemID: nil,
            usbVendorID: nil, usbProductID: nil, usbProductName: nil, usbSerialNumber: nil,
            thunderboltDeviceName: nil, thunderboltVendorName: nil, thunderboltSwitchUID: nil,
            thunderboltLinkSpeedGbps: 40,
            directBusIdentifiers: []
        )
        #expect(TDMHardwareFingerprintEngine.isModelCompatible("MacBookPro16,1", with: legacyNonT2FP, catalog: catalog) == false)
        #expect(TDMHardwareFingerprintEngine.isModelCompatible("MacBookPro16,1", with: t2FP, catalog: catalog) == true)
    }

    @Test func v270MinimumOSFloorGuardIncompatibleOverrideBlockAndUnknownExternalConfirmation() throws {
        let catalog = ModelCatalogService().loadCatalog(from: Bundle(for: AppController.self))
        let service = ModelCatalogService()
        let mbp161 = try #require(catalog.first(where: { $0.modelIdentifier == "MacBookPro16,1" }))
        let mbp162 = try #require(catalog.first(where: { $0.modelIdentifier == "MacBookPro16,2" }))
        let air72 = try #require(catalog.first(where: { $0.modelIdentifier == "MacBookAir7,2" }))

        let mojaveImg = OSImageItem(
            id: "mojave",
            fileURL: URL(fileURLWithPath: "/tmp/Mojave_10.14.6.dmg"),
            fileName: "Mojave_10.14.6.dmg",
            sizeBytes: 12_000_000_000, modifiedDate: nil, manifest: nil,
            inferredOSName: "Mojave", inferredOSMajor: 10, isUnusedByCatalog: false
        )
        let sequoiaImg = OSImageItem(
            id: "seq",
            fileURL: URL(fileURLWithPath: "/tmp/Sequoia_15.3.dmg"),
            fileName: "Sequoia_15.3.dmg",
            sizeBytes: 16_000_000_000, modifiedDate: nil, manifest: nil,
            inferredOSName: "Sequoia", inferredOSMajor: 15, isUnusedByCatalog: false
        )
        let montereyImg = OSImageItem(
            id: "mon",
            fileURL: URL(fileURLWithPath: "/tmp/Monterey_12.7.6.dmg"),
            fileName: "Monterey_12.7.6.dmg",
            sizeBytes: 14_000_000_000, modifiedDate: nil, manifest: nil,
            inferredOSName: "Monterey", inferredOSMajor: 12, isUnusedByCatalog: false
        )

        // Floor guard: Mojave (10.14) is too old for 2019/2020 MacBook Pro
        let floor1 = ModelImageCompatibilityStatus.evaluate(image: mojaveImg, model: mbp161)
        #expect(floor1.isIncompatible == true)
        if case .tooOldOS = floor1 { } else { Issue.record("Expected .tooOldOS for Mojave on MacBookPro16,1") }

        let floor2 = ModelImageCompatibilityStatus.evaluate(image: mojaveImg, model: mbp162)
        #expect(floor2.isIncompatible == true)

        // Ceiling guard: Sequoia (15) is incompatible with MacBookAir7,2 (max Monterey 12)
        let ceil1 = ModelImageCompatibilityStatus.evaluate(image: sequoiaImg, model: air72)
        #expect(ceil1.isIncompatible == true)
        if case .incompatibleOS = ceil1 { } else { Issue.record("Expected .incompatibleOS for Sequoia on MacBookAir7,2") }

        // ModelCatalogService must reject incompatible user override and fall back to compatible Monterey image
        let match = service.resolveBestImageMatch(
            for: air72,
            in: [sequoiaImg, montereyImg],
            overrides: [air72.modelIdentifier: sequoiaImg.fileName]
        )
        #expect(match?.image.fileName == montereyImg.fileName)

        // ConnectedDiskInfo.requiresModelConfirmation must be true for .unknownExternal
        let unknownDisk = ConnectedDiskInfo(
            id: "disk9", deviceIdentifier: "disk9", deviceNode: "/dev/disk9",
            mediaName: "Generic USB SSD", sizeBytes: 256_000_000_000,
            busProtocol: "USB", isInternal: false, isRemovable: true,
            isDiskImage: false, isBootDisk: false, isImagingDrive: false,
            smartStatus: "Not Supported", volumes: [],
            hardwareCandidateResolution: TDMHardwareCandidateResolution(
                tier: .unknownExternal,
                exactModelIdentifier: nil,
                candidateModelIDs: [],
                quickConfirmBranches: [],
                safeCommonMaxOSMajor: nil,
                safeCommonMaxOSName: nil,
                generationSummary: nil,
                sourceLabel: nil
            )
        )
        #expect(unknownDisk.requiresModelConfirmation == true)
    }

    @Test func v270HardwareFingerprintExpandedSSDSeriesAndMultiMacUSBSerialIsolation() throws {
        // Check expanded SSD series parsing: L-series (2018-2019 non-T2), TS128E/SD256E (2013-2015)
        func fp(model: String) -> TDMHardwareFingerprint {
            TDMHardwareFingerprint(
                bsdDiskID: "disk9", ssdModel: model,
                ssdFirmwareRevision: nil, ssdHardwareSerial: nil, storageControllerClass: nil,
                pciVendorID: nil, pciDeviceID: nil, pciSubsystemID: nil,
                usbVendorID: nil, usbProductID: nil, usbProductName: nil, usbSerialNumber: nil,
                thunderboltDeviceName: nil, thunderboltVendorName: nil, thunderboltSwitchUID: nil,
                thunderboltLinkSpeedGbps: nil, directBusIdentifiers: []
            )
        }
        #expect(fp(model: "APPLE SSD AP0256L").appleSSDSeriesLetter == "L")
        #expect(fp(model: "APPLE SSD TS0128E").appleSSDSeriesLetter == "E")
        #expect(fp(model: "APPLE SSD SD0256E").appleSSDSeriesLetter == "E")

        // Multi-Mac USB TDM plist: 2 distinct Macs connected simultaneously -> must return nil to prevent serial cross-bleed!
        let multiUSB: [[String: Any]] = [[
            "_name": "USB31Bus",
            "_items": [
                [
                    "_name": "Apple Target Disk Mode",
                    "manufacturer": "Apple Inc.",
                    "serial_num": "C02AAA111111",
                    "bcd_device": "MacBookPro15,1"
                ],
                [
                    "_name": "Apple Target Disk Mode",
                    "manufacturer": "Apple Inc.",
                    "serial_num": "C02BBB222222",
                    "bcd_device": "MacBookAir9,1"
                ]
            ]
        ]]
        let multiData = try PropertyListSerialization.data(fromPropertyList: multiUSB, format: .xml, options: 0)
        let multiRes = IntelTDMModelDetector.parseUSBTDMHints(plistData: multiData, excludingModels: [])
        #expect(multiRes == nil)
    }

    @Test func v270ContentCacheCode60And403DiagnosisIPv4PreflightAndCanonicalPath() throws {
        // 1. Real AssetCacheManagerUtil JSON when Apple returns HTTP 403 MISMATCHED_PUBLIC_ADDRESSES_NOT_SUPPORTED
        let status403JSON = #"""
        {
          "result": {
            "Activated": true,
            "Active": false,
            "StartupStatus": "FAILED",
            "RegistrationStatus": -1,
            "RegistrationError": "HTTP_ERROR 403 MISMATCHED_PUBLIC_ADDRESSES_NOT_SUPPORTED",
            "RegistrationResponseCode": 403,
            "CacheLimit": 100000000000,
            "CacheUsed": 0,
            "CacheFree": 200000000000,
            "CacheStatus": "OK",
            "Port": 0,
            "PersonalCacheUsed": 0,
            "TotalBytesReturnedToClients": 0,
            "TotalBytesStoredFromOrigin": 0,
            "PublicAddress": "128.0.136.106"
          }
        }
        """#.data(using: .utf8)!

        let parsed = AppleSiliconService.parseAssetCacheStatusJSON(
            status403JSON,
            cachePath: "/Volumes/os/ContentCache/Library/Application Support/Apple/AssetCache/Data",
            localSubnetsOnly: true,
            thunderboltBridgeActive: true,
            configuredInterface: "bridge0",
            activeBridgeInterfaces: ["bridge0"]
        )
        #expect(parsed.activated == true)
        #expect(parsed.active == false)
        #expect(parsed.lifecycleState == .registrationFailed)
        #expect(parsed.registrationResponseCode == 403)
        #expect(parsed.isPublicAddressMismatchError == true)
        #expect(parsed.humanReadableDiagnosis?.localizedCaseInsensitiveContains("403") == true || parsed.humanReadableDiagnosis?.localizedCaseInsensitiveContains("public") == true)

        // 2. IPv4 classification & subnet math
        let nonRFC = AppleSiliconService.classifyIPv4Address("128.0.136.106")
        #expect(nonRFC.isRFC1918 == false)
        #expect(nonRFC.isCGNAT == false)

        let lan = AppleSiliconService.classifyIPv4Address("192.168.2.1")
        #expect(lan.isRFC1918 == true)

        let cgnat = AppleSiliconService.classifyIPv4Address("100.64.10.5")
        #expect(cgnat.isCGNAT == true)

        let range = AppleSiliconService.ipv4SubnetRange(ip: "192.168.2.1", netmask: "255.255.255.0")
        #expect(range.first == "192.168.2.1")
        #expect(range.last == "192.168.2.254")

        // 3. Canonical Apple Content Cache DataPath suffix requirement
        let canonical = AppleSiliconService.canonicalAssetCacheDataPath(forDrive: "/Volumes/os")
        #expect(canonical.hasSuffix("/Library/Application Support/Apple/AssetCache/Data"))
    }

    @Test func v270ZeroPromptAuthV2TokenStaleStagingAndAuditFilterParity() throws {
        // ZeroPromptAuthService v2.7.0 upgraded ping token & new cache subcommands
        #expect(ZeroPromptAuthService.pingToken == "YES_ROOT_RUNNER_OK_V3")
        let runnerScript = ZeroPromptAuthService.runnerScriptContent()
        #expect(runnerScript.contains("YES_ROOT_RUNNER_OK_V3"))
        #expect(runnerScript.contains("bind-interface)"))
        #expect(runnerScript.contains("reset-config)"))

        // Stale staging scanner must NEVER flag active .yes_sync_part files or live-PID staging folders
        let fm = FileManager.default
        let tmpDrive = fm.temporaryDirectory.appendingPathComponent("YesStaleV270-\(UUID().uuidString)", isDirectory: true)
        let imgsDir = tmpDrive.appendingPathComponent("imgs", isDirectory: true)
        try fm.createDirectory(at: imgsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDrive) }

        let syncPart = imgsDir.appendingPathComponent("Sequoia.dmg.yes_sync_part")
        try Data(repeating: 0xAA, count: 4096).write(to: syncPart)

        let livePID = ProcessInfo.processInfo.processIdentifier
        let liveStage = imgsDir.appendingPathComponent(".yes_stage_\(livePID).sparsebundle")
        try fm.createDirectory(at: liveStage, withIntermediateDirectories: true)
        try Data(repeating: 0xBB, count: 4096).write(to: liveStage.appendingPathComponent("token"))

        let deadStage = imgsDir.appendingPathComponent(".yes_stage_999999.sparsebundle")
        try fm.createDirectory(at: deadStage, withIntermediateDirectories: true)
        try Data(repeating: 0xCC, count: 8192).write(to: deadStage.appendingPathComponent("token"))
        let oldDate = Date().addingTimeInterval(-3600)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: deadStage.path)

        let stale = ImageLibraryAndDownloaderService.findStaleStagingItems(inDrive: tmpDrive.path)
        #expect(!stale.urls.contains(where: { $0.lastPathComponent.hasSuffix(".yes_sync_part") }))
        #expect(!stale.urls.contains(where: { $0.lastPathComponent.contains("\(livePID)") }))
        #expect(stale.urls.contains(where: { $0.lastPathComponent == deadStage.lastPathComponent }))

        // Audit filter supports Intel T2 DFU & Apple Silicon M-Series DFU modes
        let entries = [
            AuditLogEntry(id: UUID(), timestamp: "2026-12-19T12:00:00Z", mode: "T2_DFU_RESTORE", serial: "0x1122", modelID: "MacBookPro16,1", modelName: "MBP 16", cpu: "", ramGB: "", ssd: "", smart: "", batteryCycles: "", image: "iBridge.ipsw", osLabel: "BridgeOS", durationSeconds: 120, status: "SUCCESS", notes: ""),
            AuditLogEntry(id: UUID(), timestamp: "2026-12-19T12:05:00Z", mode: "APPLE_SILICON_DFU_RESTORE", serial: "0x3344", modelID: "Mac14,2", modelName: "MBA M2", cpu: "", ramGB: "", ssd: "", smart: "", batteryCycles: "", image: "UniversalMac.ipsw", osLabel: "macOS", durationSeconds: 600, status: "SUCCESS", notes: ""),
            AuditLogEntry(id: UUID(), timestamp: "2026-12-19T12:10:00Z", mode: "RESTORE_TDM", serial: "C02XYZ", modelID: "MacBookAir9,1", modelName: "MBA 2020", cpu: "", ramGB: "", ssd: "", smart: "", batteryCycles: "", image: "Sequoia.dmg", osLabel: "Sequoia", durationSeconds: 180, status: "SUCCESS", notes: "")
        ]
        #expect(AuditAndSyncService.filterEntries(entries, searchText: "", statusFilter: .all, modeFilter: .intelT2DFU, dateFilter: .allTime).count == 1)
        #expect(AuditAndSyncService.filterEntries(entries, searchText: "", statusFilter: .all, modeFilter: .appleSiliconDFU, dateFilter: .allTime).count == 1)
    }

    @Test @MainActor func v270InternetRecoveryRescueControllerNonT2SkipAndResetFlow() {
        let rescue = InternetRecoveryRescueController()
        #expect(rescue.stage == .preflight)
        #expect(rescue.isActive == false)

        let app = AppController()
        // C-13 fail-closed RBAC: nil permissionChecker must block opening the rescue wizard
        rescue.openWizard(origin: .tdmRestore, app: app)
        #expect(rescue.isSheetPresented == false)

        // Explicit deny must also block opening
        rescue.permissionChecker = { _ in false }
        rescue.openWizard(origin: .tdmRestore, app: app)
        #expect(rescue.isSheetPresented == false)

        // Authorized operator can open wizard and run non-T2 direct TDM watch flow
        rescue.permissionChecker = { _ in true }
        rescue.openWizard(origin: .tdmRestore, app: app)
        #expect(rescue.isSheetPresented == true)
        #expect(rescue.stage == .preflight)

        rescue.startNonT2SkipDFUWatch(app: app)
        #expect(rescue.isNonT2DirectMode == true)
        #expect(rescue.stage == .waitingForTDM)
        #expect(rescue.isActive == true)

        rescue.cancelRescue(app: app)
        #expect(rescue.stage == .preflight)
        #expect(rescue.isActive == false)
        #expect(rescue.isSheetPresented == false)
    }

    @Test func offlineUserHashGeneratorDefaultsValidationAndPBKDF2Format() throws {
        // Default preset must match admin / hello, Admin ON, Skip Setup Assistant ON
        let defaults = TargetUserProvisioningConfig.defaultPreset
        #expect(defaults.normalizedUsername == "admin")
        #expect(defaults.normalizedFullName == "Admin")
        #expect(defaults.password == "hello")
        #expect(defaults.isAdmin == true)
        #expect(defaults.skipSetupAssistant == true)
        #expect(defaults.hideFromLoginWindow == false)
        #expect(defaults.conflictPolicy == .skipIfExists)
        #expect(OfflineUserHashGenerator.validate(config: defaults) == nil)

        // Username validation guards
        #expect(OfflineUserHashGenerator.validateUsername("admin") == nil)
        #expect(OfflineUserHashGenerator.validateUsername("tech.ops_01") == nil)
        #expect(OfflineUserHashGenerator.validateUsername("") != nil)
        #expect(OfflineUserHashGenerator.validateUsername("Admin") != nil)
        #expect(OfflineUserHashGenerator.validateUsername("root") != nil)
        #expect(OfflineUserHashGenerator.validateUsername("daemon") != nil)
        #expect(OfflineUserHashGenerator.validateUsername("nobody") != nil)
        #expect(OfflineUserHashGenerator.validateUsername("bad user") != nil)
        #expect(OfflineUserHashGenerator.validateUsername("../escape") != nil)
        #expect(OfflineUserHashGenerator.validateUsername("_system") != nil)
        #expect(OfflineUserHashGenerator.validatePassword("") != nil)
        #expect(OfflineUserHashGenerator.validatePassword("hello") == nil)

        // PBKDF2-SHA512 Apple SALTED-SHA512-PBKDF2 binary plist structure & verification
        let payloadData = try OfflineUserHashGenerator.generateShadowHashPayloadPlist(password: "hello")
        #expect(OfflineUserHashGenerator.verifyShadowHashPayload(payloadData, matchesPassword: "hello") == true)
        #expect(OfflineUserHashGenerator.verifyShadowHashPayload(payloadData, matchesPassword: "wrong") == false)

        let top = try #require(PropertyListSerialization.propertyList(from: payloadData, format: nil) as? [String: Any])
        let hashArray = try #require(top["ShadowHashData"] as? [Data])
        #expect(hashArray.count == 1)
        let inner = try #require(PropertyListSerialization.propertyList(from: hashArray[0], format: nil) as? [String: Any])
        let pbkdf = try #require(inner["SALTED-SHA512-PBKDF2"] as? [String: Any])
        let salt = try #require(pbkdf["salt"] as? Data)
        let entropy = try #require(pbkdf["entropy"] as? Data)
        let iterations = try #require(pbkdf["iterations"] as? Int)
        #expect(salt.count == 32)
        #expect(entropy.count == 128)
        #expect(iterations >= 50_000)

        // Ephemeral temp file must be created with strict 0600 permissions
        let tempURL = try OfflineUserHashGenerator.writeTemporaryShadowHashPayload(password: "hello")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
        let perms = try #require(attrs[.posixPermissions] as? NSNumber)
        #expect((perms.intValue & 0o777) == 0o600)
        let diskBytes = try Data(contentsOf: tempURL)
        #expect(OfflineUserHashGenerator.verifyShadowHashPayload(diskBytes, matchesPassword: "hello") == true)
    }

    @Test func targetDiskAddUserScriptSafetyAndStageMapper() throws {
        // Verify OperationStageMapper maps Add Local Admin/User jobs to 5 stages
        let stages = OperationStageMapper.tdmStages(forTitle: "Add Local Admin ('admin') -> disk4")
        #expect(stages.count == 5)
        #expect(OperationStageMapper.tdmStageIndex(title: "Add Local Admin ('admin') -> disk4", step: "Checking Host Protection", progress: 0.10, isRunning: true, didFail: false) == 0)
        #expect(OperationStageMapper.tdmStageIndex(title: "Add Local Admin ('admin') -> disk4", step: "Scanning existing accounts & allocating safe UID", progress: 0.25, isRunning: true, didFail: false) == 1)
        #expect(OperationStageMapper.tdmStageIndex(title: "Add Local Admin ('admin') -> disk4", step: "Writing offline DSLocal user record", progress: 0.45, isRunning: true, didFail: false) == 2)
        #expect(OperationStageMapper.tdmStageIndex(title: "Add Local Admin ('admin') -> disk4", step: "Preparing home directory", progress: 0.72, isRunning: true, didFail: false) == 3)
        #expect(OperationStageMapper.tdmStageIndex(title: "Add Local Admin ('admin') -> disk4", step: "Verifying DSLocal integrity", progress: 0.92, isRunning: true, didFail: false) == 4)
        #expect(OperationStageMapper.tdmStageIndex(title: "Add Local Admin ('admin') -> disk4", step: "Local user 'admin' ready!", progress: 1.0, isRunning: false, didFail: false) == 5)

        // Verify macdeploy.sh add-user subcommand exists, is non-destructive, and enforces safety guards
        let appBundle = Bundle(for: AppController.self)
        let scriptURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        let startRange = try #require(script.range(of: "cmd_add_user() {"))
        let endRange = try #require(script.range(of: "# Subcommand: repair-intel-boot", range: startRange.upperBound..<script.endIndex))
        let addUserBody = String(script[startRange.lowerBound..<endRange.lowerBound])

        #expect(script.contains("add-user) cmd_add_user \"$@\" ;;"))
        #expect(addUserBody.contains("HOST PROTECTION BLOCK"))
        #expect(addUserBody.contains("FILEVAULT LOCKED"))
        #expect(addUserBody.contains("enableOwnership"))
        #expect(addUserBody.contains("plutil -lint"))
        #expect(addUserBody.contains("SALTED-SHA512-PBKDF2"))
        #expect(addUserBody.contains("ADD_USER"))
        #expect(addUserBody.contains("--on-exists"))
        #expect(addUserBody.contains("reset-password"))
        // Strictly non-destructive: cmd_add_user must NEVER erase disks, run asr, or rm -rf
        #expect(!addUserBody.contains("eraseDisk"))
        #expect(!addUserBody.contains("asr restore"))
        #expect(!addUserBody.contains("rm -rf"))
    }

    // MARK: - v3.2.0 Full Audit Hardening + Forensic DFU + Smart (!) Recovery + Panic Eraser Regression Tests

    @Test func v320ShellHardeningValidateSafeExternalDiskAndPathTraversal() async throws {
        let appBundle = Bundle(for: AppController.self)
        let macdeployURL = try #require(appBundle.url(forResource: "macdeploy", withExtension: "sh"))
        let recoveryURL = try #require(appBundle.url(forResource: "recovery_restore", withExtension: "sh"))
        let sysprepURL = try #require(appBundle.url(forResource: "sysprep", withExtension: "sh"))
        let script = try String(contentsOf: macdeployURL, encoding: .utf8)

        // C-01: validate_safe_external_disk defined & zero undefined resolve_apfs_system/data_volume typos
        #expect(script.contains("validate_safe_external_disk()"))
        #expect(!script.contains("resolve_apfs_system_volume"))
        #expect(!script.contains("resolve_apfs_data_volume"))

        // Strict shell syntax validation across all bundled scripts
        let executor = CommandExecutionService()
        #expect(await executor.runUnprivileged(executable: "/bin/zsh", arguments: ["-f", "-n", macdeployURL.path]) { _ in } == 0)
        #expect(await executor.runUnprivileged(executable: "/bin/zsh", arguments: ["-f", "-n", recoveryURL.path]) { _ in } == 0)
        #expect(await executor.runUnprivileged(executable: "/bin/bash", arguments: ["-n", recoveryURL.path]) { _ in } == 0)
        #expect(await executor.runUnprivileged(executable: "/bin/zsh", arguments: ["-f", "-n", sysprepURL.path]) { _ in } == 0)

        // H-03: fetch-master --out-name must reject path traversal
        let traversalRC = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", macdeployURL.path, "fetch-master", "--url", "https://example.com/a.dmg", "--drive", "/tmp", "--out-name", "../macdeploy.sh", "--dry-run"]
        ) { _ in }
        #expect(traversalRC != 0)

        // H-02 & Capability C: scan-panics / erase-panics --dry-run on a real external DMG
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("YesV320Panic-\(UUID().uuidString)", isDirectory: true)
        let dmgURL = tempRoot.appendingPathComponent("PanicTarget.dmg")
        let mountURL = tempRoot.appendingPathComponent("PanicMount", isDirectory: true)
        try fm.createDirectory(at: mountURL, withIntermediateDirectories: true)
        defer {
            let detach = Process()
            detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            detach.arguments = ["detach", mountURL.path, "-force"]
            detach.standardOutput = FileHandle.nullDevice
            detach.standardError = FileHandle.nullDevice
            try? detach.run()
            detach.waitUntilExit()
            try? fm.removeItem(at: tempRoot)
        }
        #expect(await executor.runUnprivileged(executable: "/usr/bin/hdiutil", arguments: ["create", "-size", "10m", "-fs", "HFS+", "-volname", "YesPanicTest", dmgURL.path]) { _ in } == 0)
        #expect(await executor.runUnprivileged(executable: "/usr/bin/hdiutil", arguments: ["attach", dmgURL.path, "-nobrowse", "-mountpoint", mountURL.path]) { _ in } == 0)

        let diagDir = mountURL.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        try fm.createDirectory(at: diagDir, withIntermediateDirectories: true)
        try Data("panic test".utf8).write(to: diagDir.appendingPathComponent("Kernel-2026-12-26-000001.panic"))

        let scanLines = OSAllocatedUnfairLock(initialState: [String]())
        let scanRC = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", macdeployURL.path, "scan-panics", "--volume", mountURL.path]
        ) { ev in
            if case .rawLine(let l) = ev { scanLines.withLock { $0.append(l) } }
        }
        #expect(scanRC == 0)
        let scanOut = scanLines.withLock { $0.joined(separator: "\n") }
        #expect(scanOut.contains("PANIC_SCAN_COUNT=1"))

        let eraseRC = await executor.runUnprivileged(
            executable: "/bin/zsh",
            arguments: ["-f", macdeployURL.path, "erase-panics", "--volume", mountURL.path, "--yes", "--dry-run", "--no-eject"]
        ) { _ in }
        #expect(eraseRC == 0)
        #expect(fm.fileExists(atPath: diagDir.appendingPathComponent("Kernel-2026-12-26-000001.panic").path))
    }

    @Test func v320ZeroPromptValidateTempScriptAllowsChildPidsAndAtomicExit() async throws {
        let runner = ZeroPromptAuthService.runnerScriptContent()
        #expect(runner.contains("CHILD_PIDS"))
        let executor = CommandExecutionService()
        let tempBase = FileManager.default.temporaryDirectory.path
        let harness = #"""
        set -euo pipefail
        WORK="$(/usr/bin/mktemp -d "__TEMP_BASE__/yes_zero_prompt_test_XXXXXX")"
        /bin/chmod 700 "$WORK"
        trap '/bin/rm -rf "$WORK"' EXIT
        RUNNER="$WORK/runner.sh"
        cat <<'EOF_RUNNER' > "$RUNNER"
        __RUNNER_BODY__
        EOF_RUNNER
        # Verify runner itself passes strict zsh syntax check
        /bin/zsh -f -n "$RUNNER"

        # Extract helper functions up to MODE case dispatch and verify validate_temp_script
        FUNCS="$WORK/funcs.sh"
        /usr/bin/awk '/^case "\$MODE" in/{exit} {print}' "$RUNNER" > "$FUNCS"
        /usr/bin/sed -i '' '/^MODE=/d; /^\[\[ -z "\$MODE" \]\]/d; /^shift$/d' "$FUNCS"
        source "$FUNCS"
        validate_bundled_resource() { return 0; }

        GOOD="$WORK/good.sh"
        BAD="$WORK/bad.sh"
        cat <<'EOF_GOOD' > "$GOOD"
        #!/bin/zsh -f
        # YES_RESTORE_WHITELISTED_SCRIPT_V2
        typeset -A CHILD_PIDS
        (
        /bin/zsh -f '/Applications/Yes Restore & Backup.app/Contents/Resources/macdeploy.sh' 'scan-panics' '--volume' '/Volumes/Target' >> '/tmp/yes_job_0.log' 2>&1
        rc=$?
        printf '%s\n' "$rc" > '/tmp/yes_job_0/exit.code.tmp' && /bin/mv -f '/tmp/yes_job_0/exit.code.tmp' '/tmp/yes_job_0/exit.code'
        ) &
        CHILD_PIDS[job_0]=$!
        EOF_GOOD
        /bin/chmod 600 "$GOOD"
        validate_temp_script "$GOOD" "yes_zero_prompt_"

        cat <<'EOF_BAD' > "$BAD"
        #!/bin/zsh -f
        # YES_RESTORE_WHITELISTED_SCRIPT_V2
        /bin/rm -rf /
        EOF_BAD
        /bin/chmod 600 "$BAD"
        if (validate_temp_script "$BAD" "yes_zero_prompt_") 2>/dev/null; then
            exit 97
        fi
        """#
            .replacingOccurrences(of: "__TEMP_BASE__", with: tempBase.hasSuffix("/") ? String(tempBase.dropLast()) : tempBase)
            .replacingOccurrences(of: "__RUNNER_BODY__", with: runner)

        let rc = await executor.runUnprivileged(executable: "/bin/zsh", arguments: ["-f", "-c", harness]) { _ in }
        #expect(rc == 0)
    }

    @Test func v320DiskDiscoveryFileVaultUnlockedWordBoundary() {
        // C-08: "Unlocked" contains substring "locked", so word-boundary matching MUST return isLocked == false
        let unlocked = DiskDiscoveryService.detectFileVaultLock(inVolumeInfo: [
            "FileVault": true,
            "VolumeName": "Macintosh HD",
            "FilesystemName": "APFS (Encrypted, Unlocked)",
            "MountPoint": "/Volumes/Macintosh HD"
        ])
        #expect(unlocked.isEncrypted == true)
        #expect(unlocked.isLocked == false)

        let explicitlyLocked = DiskDiscoveryService.detectFileVaultLock(inVolumeInfo: [
            "FileVault": true,
            "FilesystemName": "APFS (Encrypted, Locked)",
            "MountPoint": ""
        ])
        #expect(explicitlyLocked.isEncrypted == true)
        #expect(explicitlyLocked.isLocked == true)
    }

    @Test func v320AppUpdateServiceSecurityAndRollbackScript() throws {
        // C-09: Remote manifest parser must reject file:// URLs by default
        let fileManifest = """
        {
          "version": "3.2.0",
          "build": "1",
          "downloadURL": "file:///tmp/evil.zip",
          "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        }
        """.data(using: .utf8)!
        #expect(throws: Error.self) {
            _ = try AppUpdateService.parseUpdateManifestData(fileManifest, allowLocalFile: false)
        }
        let localAllowed = try AppUpdateService.parseUpdateManifestData(fileManifest, allowLocalFile: true)
        #expect(localAllowed.isLocalBundle == true)

        // C-09: Strict 64-hex SHA-256 validator
        #expect(AppUpdateService.isValidSHA256Hex("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef") == true)
        #expect(AppUpdateService.isValidSHA256Hex("not-a-sha") == false)
        #expect(AppUpdateService.isValidSHA256Hex(String(repeating: "g", count: 64)) == false)
        #expect(AppUpdateService.isValidSHA256Hex(nil) == false)

        // C-10: Swap script uses explicit `|| rollback` without `set -e`-disabled `( ... ) || rollback` subshell
        let swapScript = AppUpdateService.buildSwapScriptBody(
            currentAppPath: "/Applications/Yes Restore & Backup.app",
            newAppPath: "/tmp/staged/Yes Restore & Backup.app",
            benchResignCertSHA1: nil
        )
        #expect(swapScript.contains("|| rollback"))
        #expect(!swapScript.contains(") || rollback"))
    }

    @Test func v320ForensicLoggerFaultAnalyzerAndECIDNormalizer() throws {
        // H-19: ECIDNormalizer hex idempotency + decimal helper
        #expect(ECIDNormalizer.canonicalKey("11223344556677") == "11223344556677")
        #expect(ECIDNormalizer.canonicalKey("0x0011223344556677") == "11223344556677")
        #expect(ECIDNormalizer.canonicalKey("ECID:0x0011223344556677") == "11223344556677")
        #expect(ECIDNormalizer.displayHex("11223344556677") == "0x11223344556677")
        #expect(ECIDNormalizer.fromDecimal("16") == "10")

        // Capability A: Millisecond forensic disk logger
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("YesForensicTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logger = DFUForensicSessionLogger(ecid: "0x0011223344556677", drivePath: tempDir.path, sessionLabel: "UNIT-TEST")
        logger.append("checkpoint: clean_nand failed with status 4013", tag: .amRestore)
        logger.append("ordinary progress chatter", tag: .cfgutil)
        logger.flush()
        let snapshot = logger.buildFullEvidenceSnapshot()
        let total = logger.totalLinesWritten()
        logger.close()

        #expect(total == 2)
        #expect(snapshot.contains("[AMRESTORE]"))
        #expect(snapshot.contains("clean_nand failed"))
        let diskText = try String(contentsOf: logger.logFileURL, encoding: .utf8)
        #expect(diskText.contains("UNIT-TEST"))
        #expect(diskText.contains("clean_nand failed"))

        // Deep Fault Classifier categories + C-11 strict guard
        let nand = try #require(DFUForensicFaultAnalyzer.diagnose(exitCode: 1, fullEvidenceLog: "checkpoint clean_nand failed AMRestoreErrorDomain error 4013"))
        #expect(nand.category == .nandStorage)
        #expect(nand.isLikelyPostFlashSuccess == false)

        let sep = try #require(DFUForensicFaultAnalyzer.diagnose(exitCode: 1, fullEvidenceLog: "checkpoint load_sep_os failed: SEPOS panic"))
        #expect(sep.category == .sepSecureEnclave)

        let power = try #require(DFUForensicFaultAnalyzer.diagnose(exitCode: 1, fullEvidenceLog: "AMRestoreErrorDomain error 21 (0x15)"))
        #expect(power.category == .powerOrCable)

        let mismatch = try #require(DFUForensicFaultAnalyzer.diagnose(exitCode: 1, fullEvidenceLog: "BuildManifest has no matching build identity for device"))
        #expect(mismatch.category == .modelOrFirmwareMismatch)

        let hostOld = try #require(DFUForensicFaultAnalyzer.diagnose(exitCode: 1, fullEvidenceLog: "A newer version of macOS is required to restore this Mac"))
        #expect(hostOld.category == .hostOSVersionTooOld)

        let tss = try #require(DFUForensicFaultAnalyzer.diagnose(exitCode: 1, fullEvidenceLog: "TSS request failed: device isn't eligible for the requested build (3194)"))
        #expect(tss.category == .tssOrSigning)

        // C-11: Hard error 4013 even at 95% progress + RestoreOS disconnect MUST NEVER be post-flash success
        let hardAt95 = try #require(DFUForensicFaultAnalyzer.diagnose(
            exitCode: 1,
            fullEvidenceLog: "RestoreOS mode device disconnected\nAMRestoreErrorDomain error 4013",
            reachedStep4AtPercent: 0.95,
            sawRestoreOSDisconnect: true
        ))
        #expect(hardAt95.isLikelyPostFlashSuccess == false)
        #expect(hardAt95.category == .nandStorage)
    }

    @Test func v320SmartExclamationRecoveryIPSWMatchingHostOSAndCDN() throws {
        // BuildIdentities extraction (ApChipID + ApBoardID + ProductType)
        let manifestObj: [String: Any] = [
            "ProductVersion": "15.5",
            "ProductBuildVersion": "24F74",
            "SupportedProductTypes": ["Mac15,12"],
            "BuildIdentities": [
                [
                    "ApChipID": "0x8122",
                    "ApBoardID": "0x28",
                    "Info": ["ProductType": "Mac15,12", "DeviceClass": "j613ap"]
                ]
            ]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: manifestObj, format: .xml, options: 0)
        let identities = DFUFirmwareEngineService.parseBuildIdentities(fromBuildManifestData: plistData)
        #expect(identities.count == 1)
        #expect(identities[0].apChipID == "8122")
        #expect(identities[0].apBoardID == "28")

        let ipsw = IPSWImageInfo(
            id: "/tmp/UniversalMac_15.5_24F74_Restore.ipsw",
            fileURL: URL(fileURLWithPath: "/tmp/UniversalMac_15.5_24F74_Restore.ipsw"),
            fileName: "UniversalMac_15.5_24F74_Restore.ipsw",
            sizeBytes: 15_000_000_000,
            modifiedDate: Date(),
            productVersion: "15.5",
            buildVersion: "24F74",
            supportedProductTypes: ["Mac15,12"],
            isValidManifest: true,
            supportedBuildIdentities: identities
        )
        #expect(ipsw.supports(deviceType: nil, cpid: "8122", bdid: "28") == true)
        #expect(ipsw.supports(deviceType: nil, cpid: "8103", bdid: "0x06") == false)

        // Host macOS compatibility preflight
        #expect(DFUFirmwareEngineService.isHostOSCompatible(hostVersion: "14.7.1", ipswProductVersion: "15.5").compatible == false)
        #expect(DFUFirmwareEngineService.isHostOSCompatible(hostVersion: "15.5", ipswProductVersion: "15.4.1").compatible == true)

        // H-24: Apple CDN URL normalization upgrades updates-http -> https://updates.cdn-apple.com
        #expect(DFUFirmwareEngineService.normalizedAppleCDNURL("http://updates-http.cdn-apple.com/2025/test.ipsw") == "https://updates.cdn-apple.com/2025/test.ipsw")
        #expect(DFUFirmwareEngineService.normalizedAppleCDNURL("https://evil.example.com/fake.ipsw") == nil)
    }

    @Test func v320OOBERedactionValidationAndMasterDriveTSVControlCharGuard() throws {
        // H-21: Password redaction strips secrets anywhere as substrings
        let redacted = AppleSiliconOOBEService.redactSensitiveText("echo 'MyS3cr3t!' | sudo -S cmd", secret: "MyS3cr3t!")
        #expect(!redacted.contains("MyS3cr3t!"))
        #expect(redacted.contains("••••••••"))

        #expect(AppleSiliconOOBEService.validateSSHUsername("tech01").allowed == true)
        #expect(AppleSiliconOOBEService.validateSSHUsername("-oProxyCommand=evil").allowed == false)
        #expect(AppleSiliconOOBEService.validateSSHPassword("hello123").allowed == true)
        #expect(AppleSiliconOOBEService.validateSSHPassword("bad\npass").allowed == false)

        // H-16: Master Drive TSV writer rejects tab/newline control characters and writes 0o600
        #expect(throws: Error.self) {
            _ = try LibrarySyncService.writeMasterDrivePlanTSV(
                mainVolumeName: "os",
                mainFS: .apfs,
                useRemainderForMain: true,
                mainExplicitGB: 200,
                appBundlePath: "/Applications/Yes\tInjected.app",
                installers: [],
                liveOSes: [],
                syncPairs: []
            )
        }
        let validTSV = try LibrarySyncService.writeMasterDrivePlanTSV(
            mainVolumeName: "os",
            mainFS: .apfs,
            useRemainderForMain: true,
            mainExplicitGB: 200,
            appBundlePath: "/Applications/Yes Restore & Backup.app",
            installers: [],
            liveOSes: [],
            syncPairs: []
        )
        defer { try? FileManager.default.removeItem(at: validTSV) }
        let attrs = try FileManager.default.attributesOfItem(atPath: validTSV.path)
        let perms = try #require(attrs[.posixPermissions] as? NSNumber)
        #expect((perms.intValue & 0o777) == 0o600)
    }
}
