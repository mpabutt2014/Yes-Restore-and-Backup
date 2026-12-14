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
    var defaultFormat: DMGCompressionFormat = .ulfo
    var dryRunMode: Bool = false

    // Data state
    var intelModels: [IntelMacModel] = []
    var modelOverrides: [String: String] = [:]
    var connectedDisks: [ConnectedDiskInfo] = []
    var images: [OSImageItem] = []
    var officialInstallers: [OfficialInstallerItem] = []
    var auditEntries: [AuditLogEntry] = []
    var preflightChecks: [PreflightCheckItem] = []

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

    // Loading & Active Job State
    var isRefreshingDisks = false
    var isRefreshingInstallers = false
    var verifyingImageID: String?
    var verificationProgress: Double = 0
    var verificationResultText: String?

    var activeJob = ActiveJobState()
    var consoleLines: [String] = []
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

    // MARK: - Refresh All

    func refreshAll() async {
        // Run independent dashboard sections concurrently so fast local checks
        // (preflight, images, audit logs, permissions) populate immediately and
        // are never blocked behind external disk discovery.
        async let preflightTask: Void = refreshPreflight()
        async let imagesTask: Void = refreshImages()
        async let auditTask: Void = refreshAuditLogs()
        async let permissionsTask: Void = refreshPermissions()
        async let disksTask: Void = refreshDisks()
        _ = await (preflightTask, imagesTask, auditTask, permissionsTask, disksTask)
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

    // MARK: - Actions via Unified Bundled CLI Engine

    func runTDMRestore(targetDisk: ConnectedDiskInfo, model: IntelMacModel?, overrideImage: OSImageItem?) async {
        guard !activeJob.isRunning else { return }
        guard targetDisk.isTDMTargetAllowed else {
            statusBanner = targetDisk.safetyBlockReason ?? "Disk is protected."
            return
        }

        var args = ["tdm", "--disk", targetDisk.deviceNode, "--drive", activeDrivePath, "--yes"]
        if let model {
            args += ["--model", model.modelIdentifier]
        }
        if let overrideImage {
            args += ["--image", overrideImage.fileURL.path]
        }
        if dryRunMode {
            args.append("--dry-run")
        }

        await executeEngineJob(
            title: "TDM Restore -> \(targetDisk.deviceIdentifier)",
            arguments: args,
            requiresAdmin: !dryRunMode
        )
        await refreshDisks()
        await refreshAuditLogs()
    }

    func runBackupCapture(
        sourceVolume: MountedVolumeInfo,
        outputFileName: String,
        format: DMGCompressionFormat
    ) async {
        guard !activeJob.isRunning else { return }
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
            requiresAdmin: !dryRunMode
        )
        await refreshImages()
        await refreshPreflight()
    }

    func downloadAndBuildOfficialDMG(installer: OfficialInstallerItem, format: DMGCompressionFormat) async {
        guard !activeJob.isRunning else { return }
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
            requiresAdmin: !dryRunMode
        )
        await refreshImages()
        await refreshOfficialInstallers()
    }

    func generateMissingManifests() async {
        guard !activeJob.isRunning else { return }
        await executeEngineJob(
            title: "Generate Legacy Image Manifests",
            arguments: ["verify", "--drive", activeDrivePath, "--all", "--generate-manifests"],
            requiresAdmin: false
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
    }

    func deployEngineToDrive() async {
        do {
            let message = try await auditSyncService.deployToDrive(targetDrivePath: activeDrivePath)
            statusBanner = message
            appendConsole("[DEPLOY] \(message)")
            auditSyncService.postNotification(title: AppMetadata.appName, body: "Deployed standalone App & Recovery CLI to \(activeDrivePath).")
            await refreshPreflight()
        } catch {
            statusBanner = "Deploy failed: \(error.localizedDescription)"
        }
    }

    func runQuickHardwareInfoCLI() async {
        guard !activeJob.isRunning else { return }
        await executeEngineJob(
            title: "Hardware & Catalog Diagnostics",
            arguments: ["info", "--drive", activeDrivePath],
            requiresAdmin: false
        )
    }

    func cancelActiveJob() async {
        await executor.cancelActiveProcess()
        activeJob.isRunning = false
        activeJob.currentStep = "Cancelled"
        appendConsole("[CANCELLED] Job terminated by user.")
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

    // MARK: - Internal Engine Execution

    private func executeEngineJob(title: String, arguments: [String], requiresAdmin: Bool) async {
        activeJob = ActiveJobState(
            title: title,
            currentStep: "Starting...",
            progress: 0.05,
            isRunning: true,
            isDryRun: dryRunMode,
            lastResultMessage: nil,
            didFail: false
        )
        consoleLines.removeAll()
        appendConsole("=== \(title) \(dryRunMode ? "[DRY-RUN]" : "") ===")

        let exitCode = await executor.runBundledEngine(
            arguments: arguments,
            requiresAdmin: requiresAdmin
        ) { [weak self] event in
            guard let self else { return }
            Task { @MainActor in
                self.handleEngineEvent(event)
            }
        }

        activeJob.isRunning = false
        if exitCode == 0 {
            activeJob.progress = 1.0
            activeJob.didFail = false
            if activeJob.lastResultMessage == nil {
                activeJob.lastResultMessage = "\(title) completed successfully."
            }
            auditSyncService.postNotification(title: AppMetadata.appName, body: "\(title) completed successfully.")
        } else {
            activeJob.didFail = true
            activeJob.lastResultMessage = "\(title) failed (exit code \(exitCode))."
            auditSyncService.postNotification(title: AppMetadata.appName, body: "\(title) failed (exit code \(exitCode)).")
        }
    }

    private func handleEngineEvent(_ event: EngineStreamEvent) {
        switch event {
        case .step(let phase, let msg):
            activeJob.currentStep = "\(phase) \(msg)"
            appendConsole("[\(phase)] \(msg)")
        case .progress(let pct, let msg):
            activeJob.progress = pct
            if !msg.isEmpty { activeJob.currentStep = msg }
        case .info(let msg):
            appendConsole("[INFO] \(msg)")
        case .warning(let msg):
            appendConsole("[WARN] \(msg)")
        case .error(let msg):
            appendConsole("[ERROR] \(msg)")
            activeJob.lastResultMessage = msg
        case .done(let msg):
            activeJob.lastResultMessage = msg
            activeJob.progress = 1.0
            appendConsole("[DONE] \(msg)")
        case .rawLine(let line):
            appendConsole(line)
        }
    }

    private func appendConsole(_ line: String) {
        consoleLines.append(line)
        if consoleLines.count > 1000 {
            consoleLines.removeFirst(consoleLines.count - 1000)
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
