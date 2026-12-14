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
}
