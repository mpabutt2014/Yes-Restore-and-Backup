//
//  AppController.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@Observable
@MainActor
final class AppController {
    // Navigation
    var selectedSection: AppSection = .dashboard
    var selectedBackupTab: BackupImagesTab = .library

    // Configuration
    var activeDrivePath: String {
        didSet {
            UserDefaults.standard.set(activeDrivePath, forKey: "YesRestoreBackup.ActiveDrivePath")
        }
    }
    var defaultFormat: DMGCompressionFormat {
        didSet {
            UserDefaults.standard.set(defaultFormat.rawValue, forKey: "YesRestoreBackup.DefaultDMGFormat")
        }
    }
    var dryRunMode: Bool = false

    // Data state
    var intelModels: [IntelMacModel] = []
    var modelOverrides: [String: String] = [:]
    var connectedDisks: [ConnectedDiskInfo] = []
    var images: [OSImageItem] = []
    var officialInstallers: [OfficialInstallerItem] = []
    var auditEntries: [AuditLogEntry] = []
    var preflightChecks: [PreflightCheckItem] = []
    var savedJobLogs: [SavedJobLogFile] = []

    // Permission Manager state
    var managedPermissions: [ManagedPermissionItem] = []
    var permissionStatusMessage: String?
    var isTestingAdminAuth = false

    // Auto App Updater state
    var updateFeedURL: String = "" {
        didSet { updateService.saveFeedURL(updateFeedURL) }
    }
    var updateFrequency: UpdateCheckFrequency = .daily {
        didSet { updateService.saveFrequency(updateFrequency) }
    }
    var updateStatus: UpdateStatus = .idle
    var lastUpdateCheckDate: Date?
    var skippedUpdateVersion: String?

    // Loading & Active Job State (Single + Multi-Mac Parallel Queue)
    var isRefreshingDisks = false
    var isRefreshingInstallers = false
    var verifyingImageID: String?
    var verificationProgress: Double = 0
    var verificationResultText: String?

    var jobs: [ParallelJobState] = []
    var selectedJobID: UUID?
    var activeJob = ActiveJobState()
    var consoleLines: [String] = []
    var isPreventingSleep: Bool = false
    var statusBanner: String?

    // Coalescing state (non-UI)
    @ObservationIgnored private var pendingDiskRefresh = false
    @ObservationIgnored private var hotPlugTask: Task<Void, Never>?

    // Services
    private let catalogService = ModelCatalogService()
    private let diskService = DiskDiscoveryService()
    private let libraryService = ImageLibraryAndDownloaderService()
    private let auditSyncService = AuditAndSyncService()
    private let permissionService = PermissionManagerService()
    private let updateService = AppUpdateService()
    private let executor = CommandExecutionService()
    private let hotPlugWatcher = DiskHotPlugWatcher()
    private let sleepManager = SleepPreventionManager()

    init() {
        let savedPath = UserDefaults.standard.string(forKey: "YesRestoreBackup.ActiveDrivePath")
        if let savedPath, !savedPath.isEmpty {
            self.activeDrivePath = savedPath
        } else if Bundle.main.bundlePath.hasPrefix("/Volumes/") {
            let comps = Bundle.main.bundlePath.split(separator: "/")
            if comps.count >= 2 {
                self.activeDrivePath = "/Volumes/\(comps[1])"
            } else {
                self.activeDrivePath = "/Volumes/os"
            }
        } else {
            self.activeDrivePath = "/Volumes/os"
        }

        if let savedFmt = UserDefaults.standard.string(forKey: "YesRestoreBackup.DefaultDMGFormat"),
           let parsedFmt = DMGCompressionFormat(rawValue: savedFmt) {
            self.defaultFormat = parsedFmt
        } else {
            self.defaultFormat = .ulfo
        }

        self.intelModels = catalogService.loadCatalog()
        self.modelOverrides = catalogService.loadOverrides()
        self.updateFeedURL = updateService.loadFeedURL()
        self.updateFrequency = updateService.loadFrequency()
        self.lastUpdateCheckDate = updateService.loadLastCheckedDate()
        self.skippedUpdateVersion = updateService.loadSkippedVersion()

        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isRunningUnitTests {
            auditSyncService.requestNotificationPermission()
            startHotPlugMonitoring()
        }
    }

    var permissionsActionRequiredCount: Int {
        managedPermissions.filter { $0.state == .actionRequired || $0.state == .notDetermined }.count
    }

    var availableUpdateRelease: AppUpdateRelease? {
        if case .updateAvailable(let release) = updateStatus {
            return release
        }
        return nil
    }

    var tdmCandidateDisks: [ConnectedDiskInfo] {
        connectedDisks.filter { $0.isTDMTargetAllowed }
    }

    var thunderboltTDMDisks: [ConnectedDiskInfo] {
        tdmCandidateDisks.filter { $0.isThunderbolt }
    }

    var mountedIntelSourceVolumes: [MountedVolumeInfo] {
        connectedDisks.flatMap { $0.volumes }.filter { $0.detectedOSVersion != nil }
    }

    var runningJobs: [ParallelJobState] {
        jobs.filter(\.isRunning)
    }

    var runningJobsCount: Int {
        runningJobs.count
    }

    var hasRunningJob: Bool {
        !runningJobs.isEmpty
    }

    var runningTargetDiskIDs: Set<String> {
        Set(runningJobs.compactMap(\.targetDiskID))
    }

    var missingRequiredOSVersions: [(osName: String, osMajor: Int, modelsCount: Int)] {
        let grouped = Dictionary(grouping: intelModels, by: { $0.latestOSMajor })
        let presentMajors = Set(images.map { $0.effectiveOSMajor })
        return grouped
            .map { (major, models) in
                (osName: models.first?.latestOSName ?? "macOS", osMajor: major, modelsCount: models.count)
            }
            .filter { !presentMajors.contains($0.osMajor) }
            .sorted { $0.osMajor > $1.osMajor }
    }

    // MARK: - Free-Space Guard Helpers

    func driveSpaceReport(requiredBytes: Int64) -> DriveSpaceReport {
        DriveSpaceGuard.evaluate(drivePath: activeDrivePath, requiredBytes: requiredBytes)
    }

    func backupSpaceReport(for volume: MountedVolumeInfo?) -> DriveSpaceReport {
        let required = DriveSpaceGuard.requiredBytesForBackup(sourceUsedBytes: volume?.usedBytes ?? 0)
        return DriveSpaceGuard.evaluate(drivePath: activeDrivePath, requiredBytes: required)
    }

    func downloadSpaceReport() -> DriveSpaceReport {
        DriveSpaceGuard.evaluate(
            drivePath: activeDrivePath,
            requiredBytes: DriveSpaceGuard.minimumDownloadAndPackageBytes
        )
    }

    // MARK: - Refresh All

    func refreshAll() async {
        // Run independent dashboard sections concurrently so fast local checks
        // (preflight, images, audit logs, permissions, saved logs) populate immediately and
        // are never blocked behind external disk discovery.
        async let preflightTask: Void = refreshPreflight()
        async let imagesTask: Void = refreshImages()
        async let auditTask: Void = refreshAuditLogs()
        async let savedLogsTask: Void = refreshSavedJobLogs()
        async let permissionsTask: Void = refreshPermissions()
        async let disksTask: Void = refreshDisks()
        _ = await (preflightTask, imagesTask, auditTask, savedLogsTask, permissionsTask, disksTask)
        await checkForUpdatesIfScheduled()
    }

    // MARK: - Permission Manager Actions

    func refreshPermissions() async {
        managedPermissions = await permissionService.evaluateAllPermissions(activeDrivePath: activeDrivePath)
    }

    func requestNotificationPermission() async {
        let granted = await permissionService.requestNotifications()
        permissionStatusMessage = granted
            ? "macOS completion notifications enabled."
            : "Notifications not enabled. You can allow them anytime in System Settings."
        await refreshPermissions()
    }

    func testAdministratorElevation() async {
        isTestingAdminAuth = true
        let result = await permissionService.testAdministratorElevation()
        permissionStatusMessage = result.message
        isTestingAdminAuth = false
        await refreshPermissions()
    }

    func repairCLIExecutablePermissions() async {
        permissionStatusMessage = await permissionService.repairCLIExecutablePermissions(activeDrivePath: activeDrivePath)
        await refreshPermissions()
        await refreshPreflight()
    }

    func openSystemSettings(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    // MARK: - Auto App Updater Actions

    func checkForUpdatesIfScheduled() async {
        guard updateService.shouldAutoCheckNow() else { return }
        await checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) async {
        if case .downloading = updateStatus { return }
        if case .installing = updateStatus { return }

        updateStatus = .checking
        do {
            let release = try await updateService.checkForUpdates(
                feedURLString: updateFeedURL,
                activeDrivePath: activeDrivePath
            )
            lastUpdateCheckDate = updateService.loadLastCheckedDate()

            if let release {
                if !userInitiated && skippedUpdateVersion == release.version {
                    updateStatus = .upToDate(checkedAt: Date())
                } else {
                    updateStatus = .updateAvailable(release)
                    if !userInitiated {
                        auditSyncService.postNotification(
                            title: "\(AppMetadata.appName) Update Available",
                            body: "Version \(release.version) is ready to install."
                        )
                    }
                }
            } else {
                updateStatus = .upToDate(checkedAt: Date())
            }
        } catch {
            if userInitiated {
                updateStatus = .failed(error.localizedDescription)
            } else {
                updateStatus = .idle
            }
        }
    }

    func installUpdate(_ release: AppUpdateRelease) async {
        do {
            try await updateService.downloadAndInstall(
                release: release,
                onProgress: { [weak self] pct in
                    guard let self else { return }
                    Task { @MainActor in
                        self.updateStatus = .downloading(progress: pct, version: release.version)
                    }
                },
                onStageChange: { [weak self] stage in
                    guard let self else { return }
                    Task { @MainActor in
                        self.updateStatus = stage
                    }
                }
            )
            // Terminate current instance so the detached atomic updater swaps & relaunches immediately
            try? await Task.sleep(for: .milliseconds(450))
            NSApp.terminate(nil)
        } catch {
            updateStatus = .failed(error.localizedDescription)
        }
    }

    func skipUpdateVersion(_ version: String) {
        skippedUpdateVersion = version
        updateService.saveSkippedVersion(version)
        updateStatus = .upToDate(checkedAt: Date())
    }

    func installOfflineUpdatePackage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .diskImage, .applicationBundle]
        panel.prompt = "Select Update Package (.zip / .dmg / .app)"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let release = AppUpdateRelease(
            version: "Offline Package",
            build: "Local",
            releaseNotes: "Manually selected offline update package: \(url.lastPathComponent)",
            downloadURL: url,
            expectedSHA256: nil,
            publishedAt: nil,
            sourceLabel: "Local File",
            isLocalBundle: url.pathExtension.lowercased() == "app"
        )
        Task { await installUpdate(release) }
    }

    func exportSampleUpdateManifest() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "update.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let json = AppUpdateService.generateSampleManifestJSON()
        try? json.write(to: dest, atomically: true, encoding: .utf8)
        statusBanner = "Exported sample update.json to \(dest.lastPathComponent)."
    }

    func refreshDisks() async {
        // Coalesce concurrent disk discovery requests so only one scan executes at a time
        if isRefreshingDisks {
            pendingDiskRefresh = true
            return
        }
        isRefreshingDisks = true
        defer { isRefreshingDisks = false }

        repeat {
            pendingDiskRefresh = false
            connectedDisks = await diskService.discoverDisks(activeImagingDrivePath: activeDrivePath)
        } while pendingDiskRefresh
    }

    func refreshImages() async {
        images = await libraryService.scanImages(
            inDrive: activeDrivePath,
            catalog: intelModels,
            overrides: modelOverrides
        )
    }

    func refreshAuditLogs() async {
        auditEntries = await auditSyncService.loadAuditHistory(fromDrive: activeDrivePath)
    }

    func refreshSavedJobLogs() async {
        savedJobLogs = await auditSyncService.listSavedJobLogs(inDrive: activeDrivePath)
    }

    func readSavedJobLog(_ log: SavedJobLogFile) async -> String {
        await auditSyncService.readJobLog(at: log.fileURL)
    }

    func openSavedJobLogsFolder() {
        let fm = FileManager.default
        let driveLogs = URL(fileURLWithPath: activeDrivePath).appendingPathComponent("logs/jobs", isDirectory: true)
        if fm.fileExists(atPath: driveLogs.path) {
            NSWorkspace.shared.open(driveLogs)
            return
        }
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let fallback = appSupport.appendingPathComponent("YesRestoreBackup/logs/jobs", isDirectory: true)
            try? fm.createDirectory(at: fallback, withIntermediateDirectories: true)
            NSWorkspace.shared.open(fallback)
        }
    }

    func refreshPreflight() async {
        preflightChecks = await auditSyncService.runPreflightChecks(activeDrivePath: activeDrivePath)
    }

    func refreshOfficialInstallers() async {
        isRefreshingInstallers = true
        officialInstallers = await libraryService.fetchOfficialAppleInstallers()
        isRefreshingInstallers = false
    }

    // MARK: - Model Catalog & Overrides

    func bestImage(for model: IntelMacModel) -> OSImageItem? {
        catalogService.resolveBestImage(for: model, in: images, overrides: modelOverrides)
    }

    func setOverride(imageName: String?, forModelID modelID: String) async {
        if let imageName, !imageName.isEmpty {
            modelOverrides[modelID] = imageName
        } else {
            modelOverrides.removeValue(forKey: modelID)
        }
        catalogService.saveOverrides(modelOverrides)
        await refreshImages()
    }

    // MARK: - Image Library Management

    func revealImageInFinder(_ image: OSImageItem) {
        NSWorkspace.shared.activateFileViewerSelecting([image.fileURL])
    }

    func deleteImage(_ image: OSImageItem) async {
        do {
            try await libraryService.deleteImage(image)
            statusBanner = "Deleted \(image.fileName) (\(image.formattedSize) reclaimed)."
            await refreshImages()
            await refreshPreflight()
        } catch {
            statusBanner = "Delete failed: \(error.localizedDescription)"
        }
    }

    func renameImage(_ image: OSImageItem, to newName: String) async {
        do {
            let dest = try await libraryService.renameImage(image, to: newName)
            statusBanner = "Renamed \(image.fileName) -> \(dest.lastPathComponent)."
            await refreshImages()
        } catch {
            statusBanner = "Rename failed: \(error.localizedDescription)"
        }
    }

    func recompressImage(_ image: OSImageItem, to format: DMGCompressionFormat) async {
        guard !hasRunningJob else { return }
        var args = ["recompress", "--image", image.fileURL.path, "--format", format.rawValue]
        if dryRunMode {
            args.append("--dry-run")
        }
        await executeEngineJob(
            title: "Re-compress \(image.fileName) -> \(format.rawValue)",
            arguments: args,
            requiresAdmin: false,
            targetDiskID: nil,
            allowConcurrent: false
        )
        await refreshImages()
        await refreshPreflight()
    }

    // MARK: - Actions via Unified Bundled CLI Engine (Single & Multi-Mac Parallel)

    func runTDMRestore(
        targetDisk: ConnectedDiskInfo,
        model: IntelMacModel?,
        overrideImage: OSImageItem?,
        serialOverride: String? = nil,
        notes: String? = nil
    ) async {
        guard targetDisk.isTDMTargetAllowed else {
            statusBanner = targetDisk.safetyBlockReason ?? "Disk is protected."
            return
        }
        guard !runningTargetDiskIDs.contains(targetDisk.id) else {
            statusBanner = "A restore is already in progress on \(targetDisk.deviceIdentifier)."
            return
        }

        var args = ["tdm", "--disk", targetDisk.deviceNode, "--drive", activeDrivePath, "--yes"]
        if let model {
            args += ["--model", model.modelIdentifier]
        }
        if let overrideImage {
            args += ["--image", overrideImage.fileURL.path]
        }
        let cleanedSerial = (serialOverride ?? targetDisk.detectedSerialHint ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedSerial.isEmpty {
            args += ["--serial", cleanedSerial]
        }
        let cleanedNotes = (notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedNotes.isEmpty {
            args += ["--notes", cleanedNotes]
        }
        if dryRunMode {
            args.append("--dry-run")
        }

        await executeEngineJob(
            title: "TDM Restore -> \(targetDisk.deviceIdentifier)",
            arguments: args,
            requiresAdmin: !dryRunMode,
            targetDiskID: targetDisk.id,
            allowConcurrent: true
        )
        await refreshDisks()
        await refreshAuditLogs()
    }

    func runParallelTDMRestores(
        targets: [ConnectedDiskInfo],
        model: IntelMacModel?,
        overrideImage: OSImageItem?,
        serialOverride: String? = nil,
        notes: String? = nil
    ) async {
        let eligible = targets.filter { $0.isTDMTargetAllowed && !runningTargetDiskIDs.contains($0.id) }
        guard !eligible.isEmpty else { return }

        let singleSerial = eligible.count == 1 ? serialOverride : nil
        await withTaskGroup(of: Void.self) { group in
            for disk in eligible {
                group.addTask { @MainActor in
                    let effectiveSerial = singleSerial ?? disk.detectedSerialHint
                    await self.runTDMRestore(
                        targetDisk: disk,
                        model: model,
                        overrideImage: overrideImage,
                        serialOverride: effectiveSerial,
                        notes: notes
                    )
                }
            }
        }
    }

    func runBackupCapture(
        sourceVolume: MountedVolumeInfo,
        outputFileName: String,
        format: DMGCompressionFormat
    ) async {
        guard !hasRunningJob else { return }
        let sanitized = outputFileName.hasSuffix(".dmg") ? outputFileName : "\(outputFileName).dmg"
        let outPath = URL(fileURLWithPath: activeDrivePath)
            .appendingPathComponent("imgs/\(sanitized)").path

        var args = [
            "backup",
            "--source", sourceVolume.mountPoint,
            "--out", outPath,
            "--format", format.rawValue,
            "--yes"
        ]
        if dryRunMode {
            args.append("--dry-run")
        }

        await executeEngineJob(
            title: "ASR Backup -> \(sanitized)",
            arguments: args,
            requiresAdmin: !dryRunMode,
            targetDiskID: nil,
            allowConcurrent: false
        )
        await refreshImages()
        await refreshPreflight()
    }

    func resetVolumeOOBE(volume: MountedVolumeInfo) async {
        guard !hasRunningJob else { return }
        guard volume.mountPoint != "/" else {
            statusBanner = "Refusing to reset OOBE on Host Mac root volume (/)."
            return
        }
        var args = ["reset-oobe", "--volume", volume.mountPoint, "--yes"]
        if dryRunMode {
            args.append("--dry-run")
        }
        await executeEngineJob(
            title: "OOBE Reset -> \(volume.volumeName)",
            arguments: args,
            requiresAdmin: !dryRunMode,
            targetDiskID: nil,
            allowConcurrent: false
        )
        await refreshDisks()
    }

    func downloadAndBuildOfficialDMG(installer: OfficialInstallerItem, format: DMGCompressionFormat) async {
        guard !hasRunningJob else { return }
        let outDir = URL(fileURLWithPath: activeDrivePath).appendingPathComponent("imgs").path

        var args: [String]
        if let localPath = installer.localAppPath, installer.isInstalledLocally {
            args = ["package-installer", "--app", localPath, "--out-dir", outDir, "--format", format.rawValue]
        } else {
            args = ["download", "--version", installer.version, "--out-dir", outDir, "--format", format.rawValue]
        }
        if dryRunMode {
            args.append("--dry-run")
        }

        await executeEngineJob(
            title: "macOS \(installer.version) -> DMG",
            arguments: args,
            requiresAdmin: !dryRunMode,
            targetDiskID: nil,
            allowConcurrent: false
        )
        await refreshImages()
        await refreshOfficialInstallers()
        await refreshPreflight()
    }

    func flashInstallerToUSB(installer: OfficialInstallerItem, targetDisk: ConnectedDiskInfo) async {
        guard !hasRunningJob else { return }
        guard targetDisk.isTDMTargetAllowed else {
            statusBanner = targetDisk.safetyBlockReason ?? "Selected disk is protected."
            return
        }
        guard let localAppPath = installer.localAppPath, installer.isInstalledLocally else {
            statusBanner = "Download '\(installer.title)' to /Applications first before flashing to USB."
            return
        }

        var args = [
            "create-usb",
            "--app", localAppPath,
            "--disk", targetDisk.deviceNode,
            "--drive", activeDrivePath,
            "--yes"
        ]
        if dryRunMode {
            args.append("--dry-run")
        }

        await executeEngineJob(
            title: "Bootable USB -> \(targetDisk.deviceIdentifier)",
            arguments: args,
            requiresAdmin: !dryRunMode,
            targetDiskID: targetDisk.id,
            allowConcurrent: false
        )
        await refreshDisks()
    }

    func generateMissingManifests() async {
        guard !hasRunningJob else { return }
        await executeEngineJob(
            title: "Generate Legacy Image Manifests",
            arguments: ["verify", "--drive", activeDrivePath, "--all", "--generate-manifests"],
            requiresAdmin: false,
            targetDiskID: nil,
            allowConcurrent: false
        )
        await refreshImages()
    }

    func verifyImageSHA256(_ image: OSImageItem) async {
        guard verifyingImageID == nil else { return }
        verifyingImageID = image.id
        verificationProgress = 0
        verificationResultText = nil

        do {
            let hash = try await libraryService.computeSHA256(for: image.fileURL) { [weak self] pct in
                guard let self else { return }
                Task { @MainActor in
                    self.verificationProgress = pct
                }
            }
            if let expected = image.manifest?.sha256, !expected.isEmpty {
                let matches = expected.caseInsensitiveCompare(hash) == .orderedSame
                verificationResultText = matches
                    ? "Verified OK: \(image.fileName) matches manifest SHA-256."
                    : "CHECKSUM MISMATCH for \(image.fileName)!"
            } else {
                verificationResultText = "SHA-256 (\(image.fileName)): \(hash.prefix(24))..."
            }
        } catch {
            verificationResultText = "Verification failed: \(error.localizedDescription)"
        }

        verifyingImageID = nil
    }

    func importDroppedDMGs(_ urls: [URL]) async {
        let dmgURLs = urls.filter { $0.pathExtension.lowercased() == "dmg" }
        guard !dmgURLs.isEmpty else { return }
        for url in dmgURLs {
            do {
                let dest = try await libraryService.importDMG(from: url, intoDrive: activeDrivePath)
                statusBanner = "Imported \(dest.lastPathComponent) into \(activeDrivePath)/imgs."
            } catch {
                statusBanner = "Import failed: \(error.localizedDescription)"
            }
        }
        await refreshImages()
        await refreshPreflight()
    }

    func deployEngineToDrive() async {
        do {
            let message = try await auditSyncService.deployToDrive(targetDrivePath: activeDrivePath)
            statusBanner = message
            appendConsoleLine("[DEPLOY] \(message)", toJobID: selectedJobID)
            auditSyncService.postNotification(title: AppMetadata.appName, body: "Deployed standalone App & Recovery CLI to \(activeDrivePath).")
            await refreshPreflight()
        } catch {
            statusBanner = "Deploy failed: \(error.localizedDescription)"
        }
    }

    func runQuickHardwareInfoCLI() async {
        guard !hasRunningJob else { return }
        await executeEngineJob(
            title: "Hardware & Catalog Diagnostics",
            arguments: ["info", "--drive", activeDrivePath],
            requiresAdmin: false,
            targetDiskID: nil,
            allowConcurrent: false
        )
    }

    // MARK: - Job Selection & Cancellation

    func selectJob(_ id: UUID) {
        selectedJobID = id
        syncSelectedJobMirror()
    }

    func clearSelectedConsole() {
        consoleLines.removeAll()
        if let id = selectedJobID, let idx = jobs.firstIndex(where: { $0.id == id }), !jobs[idx].isRunning {
            jobs[idx].consoleLines.removeAll()
        }
    }

    func cancelJob(id: UUID) async {
        await executor.cancelJob(id: id)
        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            jobs[idx].isRunning = false
            jobs[idx].completedAt = Date()
            jobs[idx].currentStep = "Cancelled"
            jobs[idx].lastResultMessage = "\(jobs[idx].title) cancelled by user."
            jobs[idx].didFail = true
            jobs[idx].consoleLines.append("[CANCELLED] Job terminated by user.")
        }
        syncSelectedJobMirror()
    }

    func cancelActiveJob() async {
        if let id = selectedJobID {
            await cancelJob(id: id)
        } else {
            await cancelAllJobs()
        }
    }

    func cancelAllJobs() async {
        await executor.cancelAllProcesses()
        let now = Date()
        for idx in jobs.indices where jobs[idx].isRunning {
            jobs[idx].isRunning = false
            jobs[idx].completedAt = now
            jobs[idx].currentStep = "Cancelled"
            jobs[idx].lastResultMessage = "\(jobs[idx].title) cancelled by user."
            jobs[idx].didFail = true
            jobs[idx].consoleLines.append("[CANCELLED] Job terminated by user.")
        }
        sleepManager.releaseAll()
        isPreventingSleep = false
        syncSelectedJobMirror()
    }

    func pickDriveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Imaging Drive"
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        if panel.runModal() == .OK, let url = panel.url {
            activeDrivePath = url.path
            Task { await refreshAll() }
        }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func exportAuditCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "yes_restore_audit_history.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        var lines = ["Timestamp,Mode,Serial,ModelID,ModelName,CPU,RAM_GB,SSD,SMART,BatteryCycles,Image,OSLabel,DurationSeconds,Status,Notes"]
        for e in auditEntries {
            let cols = [
                e.timestamp, e.mode, e.serial, e.modelID, e.modelName,
                e.cpu, e.ramGB, e.ssd, e.smart, e.batteryCycles,
                e.image, e.osLabel, String(e.durationSeconds), e.status, e.notes
            ].map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
            lines.append(cols.joined(separator: ","))
        }
        try? lines.joined(separator: "\n").write(to: dest, atomically: true, encoding: .utf8)
        statusBanner = "Exported \(auditEntries.count) audit record(s) to \(dest.lastPathComponent)."
    }

    func exportQCPDF(for entry: AuditLogEntry) {
        guard let pdfData = QCPDFReportGenerator.generatePDFData(for: entry) else {
            statusBanner = "Unable to generate PDF QC Certificate."
            return
        }
        let safeSerial = entry.serial.replacingOccurrences(of: "/", with: "-")
        let safeModel = entry.modelID.replacingOccurrences(of: ",", with: "_")
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "QC_\(safeSerial)_\(safeModel).pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        do {
            try pdfData.write(to: dest, options: .atomic)
            statusBanner = "Saved PDF QC Certificate to \(dest.lastPathComponent)."
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            statusBanner = "Failed to save PDF QC Certificate: \(error.localizedDescription)"
        }
    }

    // MARK: - Internal Engine Execution

    private func executeEngineJob(
        title: String,
        arguments: [String],
        requiresAdmin: Bool,
        targetDiskID: String?,
        allowConcurrent: Bool
    ) async {
        if !allowConcurrent && hasRunningJob { return }

        let jobID = UUID()
        let startHeader = "=== \(title)\(dryRunMode ? " [DRY-RUN]" : "") ==="
        let job = ParallelJobState(
            id: jobID,
            targetDiskID: targetDiskID,
            title: title,
            currentStep: "Starting...",
            progress: 0.05,
            isRunning: true,
            isDryRun: dryRunMode,
            didFail: false,
            lastResultMessage: nil,
            startedAt: Date(),
            completedAt: nil,
            consoleLines: [startHeader],
            savedLogURL: nil
        )
        jobs.append(job)
        trimOldCompletedJobs()
        selectedJobID = jobID
        syncSelectedJobMirror()

        sleepManager.beginActivity(reason: "\(AppMetadata.appName): \(title)")
        isPreventingSleep = sleepManager.isPreventingSleep
        defer {
            sleepManager.endActivity()
            isPreventingSleep = sleepManager.isPreventingSleep
        }

        let exitCode = await executor.runBundledEngine(
            jobID: jobID,
            arguments: arguments,
            requiresAdmin: requiresAdmin
        ) { [weak self] event in
            guard let self else { return }
            Task { @MainActor in
                self.handleEngineEvent(event, forJobID: jobID)
            }
        }

        var finalLines: [String] = []
        if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            let wasAlreadyCancelled = jobs[idx].currentStep == "Cancelled"
            jobs[idx].isRunning = false
            jobs[idx].completedAt = Date()
            if !wasAlreadyCancelled {
                if exitCode == 0 {
                    jobs[idx].progress = 1.0
                    jobs[idx].didFail = false
                    if jobs[idx].lastResultMessage == nil {
                        jobs[idx].lastResultMessage = "\(title) completed successfully."
                    }
                    auditSyncService.postNotification(title: AppMetadata.appName, body: "\(title) completed successfully.")
                } else {
                    jobs[idx].didFail = true
                    jobs[idx].lastResultMessage = "\(title) failed (exit code \(exitCode))."
                    auditSyncService.postNotification(title: AppMetadata.appName, body: "\(title) failed (exit code \(exitCode)).")
                }
            }
            finalLines = jobs[idx].consoleLines
        }
        syncSelectedJobMirror()

        if !finalLines.isEmpty {
            let savedURL = await auditSyncService.saveJobLog(
                title: title,
                lines: finalLines,
                toDrive: activeDrivePath
            )
            if let savedURL, let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[idx].savedLogURL = savedURL
                syncSelectedJobMirror()
            }
            await refreshSavedJobLogs()
        }
    }

    private func handleEngineEvent(_ event: EngineStreamEvent, forJobID jobID: UUID) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        switch event {
        case .step(let phase, let msg):
            jobs[idx].currentStep = "\(phase) \(msg)"
            appendConsoleLine("[\(phase)] \(msg)", toJobIndex: idx)
        case .progress(let pct, let msg):
            jobs[idx].progress = pct
            if !msg.isEmpty { jobs[idx].currentStep = msg }
        case .info(let msg):
            appendConsoleLine("[INFO] \(msg)", toJobIndex: idx)
        case .warning(let msg):
            appendConsoleLine("[WARN] \(msg)", toJobIndex: idx)
        case .error(let msg):
            appendConsoleLine("[ERROR] \(msg)", toJobIndex: idx)
            jobs[idx].lastResultMessage = msg
        case .done(let msg):
            jobs[idx].lastResultMessage = msg
            jobs[idx].progress = 1.0
            appendConsoleLine("[DONE] \(msg)", toJobIndex: idx)
        case .rawLine(let line):
            appendConsoleLine(line, toJobIndex: idx)
        }
        if selectedJobID == jobID {
            syncSelectedJobMirror()
        }
    }

    private func appendConsoleLine(_ line: String, toJobIndex idx: Int) {
        jobs[idx].consoleLines.append(line)
        if jobs[idx].consoleLines.count > 1000 {
            jobs[idx].consoleLines.removeFirst(jobs[idx].consoleLines.count - 1000)
        }
    }

    private func appendConsoleLine(_ line: String, toJobID jobID: UUID?) {
        if let jobID, let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            appendConsoleLine(line, toJobIndex: idx)
            syncSelectedJobMirror()
        } else {
            consoleLines.append(line)
            if consoleLines.count > 1000 {
                consoleLines.removeFirst(consoleLines.count - 1000)
            }
        }
    }

    private func syncSelectedJobMirror() {
        if let id = selectedJobID, let job = jobs.first(where: { $0.id == id }) {
            activeJob = job.asActiveJobState()
            consoleLines = job.consoleLines
        } else if let latest = jobs.last {
            selectedJobID = latest.id
            activeJob = latest.asActiveJobState()
            consoleLines = latest.consoleLines
        }
    }

    private func trimOldCompletedJobs() {
        while jobs.count > 12 {
            if let removableIdx = jobs.firstIndex(where: { !$0.isRunning && $0.id != selectedJobID }) {
                jobs.remove(at: removableIdx)
            } else {
                break
            }
        }
    }

    private func startHotPlugMonitoring() {
        hotPlugWatcher.start { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.hotPlugTask?.cancel()
                self.hotPlugTask = Task { @MainActor in
                    await self.refreshDisks()
                    await self.refreshImages()
                    await self.refreshPreflight()
                }
            }
        }
    }
}
