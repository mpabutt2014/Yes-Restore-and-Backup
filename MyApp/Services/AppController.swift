//
//  AppController.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Foundation
import Observation
import os
import Security
import UniformTypeIdentifiers

@Observable
@MainActor
final class AppController {
    // Navigation
    var selectedSection: AppSection = .dashboard
    var selectedBackupTab: BackupImagesTab = .library

    // Configuration (Dual Workspace: Host Mac + External Drive)
    var activeDrivePath: String {
        didSet {
            UserDefaults.standard.set(activeDrivePath, forKey: "YesRestoreBackup.ActiveDrivePath")
        }
    }
    var hostWorkspacePath: String {
        didSet {
            UserDefaults.standard.set(hostWorkspacePath, forKey: "YesRestoreBackup.HostWorkspacePath")
        }
    }
    var externalDrivePath: String {
        didSet {
            UserDefaults.standard.set(externalDrivePath, forKey: "YesRestoreBackup.ExternalDrivePath")
        }
    }
    var hostWorkspaceStatus: HostWorkspaceStatus?
    var applicationsFreeBytes: Int64 = 0
    var mountedExternalVolumes: [MountedExternalVolumeOption] = []
    var isSettingUpHost = false

    // Two-Way Sync & Master Drive Builder UI State
    var showExternalPickerSheet = false
    var showDeploySyncSheet = false
    var showMasterDriveBuilderSheet = false
    var showBatchInstallersSheet = false
    var syncDirection: SyncDirection = .twoWay
    var syncCategories: Set<SyncCategory> = [.intelDMGs, .appleSiliconIPSWs]
    var syncMergeAuditCSV: Bool = true
    var syncPlan: SyncPlan?
    var isPlanningSync = false
    var isSyncingImages = false
    var syncProgress: SyncProgressUpdate?
    var syncReport: SyncExecutionReport?
    var syncStartedAt: Date?
    var syncCompletedAt: Date?
    var masterInstallers: [MasterInstallerSlot] = []
    var masterLiveOSes: [MasterLiveOSSlot] = []
    var isScanningMasterSources = false
    @ObservationIgnored private let syncCancellationFlag = SyncCancellationBox()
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
    var storageBreakdown: DriveStorageBreakdown?
    var officialInstallers: [OfficialInstallerItem] = []
    var localInstallers: [OfficialInstallerItem] = []
    var savedLocalInstallerPaths: [String] = []
    var masterFeedURL: String = "" {
        didSet { libraryService.saveMasterFeedURL(masterFeedURL) }
    }
    var masterFeedItems: [MasterImageFeedItem] = []
    var isRefreshingMasterFeed = false
    var masterFeedError: String?
    var auditEntries: [AuditLogEntry] = []
    var preflightChecks: [PreflightCheckItem] = []
    var savedJobLogs: [SavedJobLogFile] = []

    // Permission Manager state
    var managedPermissions: [ManagedPermissionItem] = []
    var permissionStatusMessage: String?
    var isTestingAdminAuth = false
    var isRequestingNotifications = false
    var isRepairingCLI = false
    var isZeroPromptAccessActive = false
    var isConfiguringZeroPrompt = false
    var benchSigningStatus: BenchSigningStatus?
    var isConfiguringPermanentFDA = false
    var isWaitingForFDAGrant = false
    var fdaNeedsRelaunchAfterSigning = false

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
    var isUpdating = false

    // Loading & Active Job State (Multi-Mac Parallel Queue across Restore, Backup & Download)
    var isRefreshingDisks = false
    var isRefreshingInstallers = false
    var isDeploying = false
    var isCleaningStaging = false
    var verifyingImageID: String?
    var isVerifyingAllImages = false
    var verifyAllProgressText: String?
    var verificationProgress: Double = 0
    var verificationResultText: String?

    var jobs: [ParallelJobState] = []
    var selectedJobID: UUID?
    var activeJob = ActiveJobState()
    var consoleLines: [ConsoleLine] = []
    var cancellingJobIDs: Set<UUID> = []
    var isPreventingSleep: Bool = false
    var statusBanner: String?
    var loginScreenNotice: String? = nil

    // Multi-Mac Completion Ready-to-Unplug Banner, Audio/Voice Alerts & Barcode Scanner (Phases C1 & C3)
    var completedReadyToUnplug: [CompletedDeviceBannerItem] = []
    var dismissedSafeToUnplugJobIDs: Set<UUID> = []
    var completionChimeEnabled: Bool = BenchCompletionAlertService.shared.isChimeEnabled {
        didSet { BenchCompletionAlertService.shared.isChimeEnabled = completionChimeEnabled }
    }
    var completionVoiceEnabled: Bool = BenchCompletionAlertService.shared.isVoiceEnabled {
        didSet { BenchCompletionAlertService.shared.isVoiceEnabled = completionVoiceEnabled }
    }
    var isBarcodeScannerPresented: Bool = false
    var isPanicLogEraserPresented: Bool = false
    var lastScannedBarcodeSerial: String? = nil
    var pendingBarcodeDispatch: BarcodeDispatchToken? = nil

    // Centralized Logout Guard (v3.0.0)
    var showLogoutConfirmWithActiveOps: Bool = false

    // Persistent Workbench Draft Models — survives sidebar tab switches (v3.0.0)
    let tdmDraft = TDMRestoreDraftState()
    let appleSiliconDraft = AppleSiliconDraftState()
    let backupDraft = BackupImagesDraftState()
    let auditFilterDraft = AuditFilterDraftState()
    let modelRulesDraft = ModelRulesDraftState()

    // Enterprise Completion Webhook, Resilient Outbox & Auto-QR Print Configuration (v3.0.0 / v3.1.0)
    var completionWebhookConfig: CompletionWebhookConfig = .default
    var lastWebhookStatus: String? = nil
    var pendingWebhookOutbox: [WebhookOutboxItem] = []
    var isRetryingWebhooks: Bool = false

    // F2 ECID↔Serial Pairing & F3 Physical Bench Port Labels (v3.1.0)
    var ecidSerialMappings: [String: ECIDSerialMapping] = [:]
    var benchPortLabels: [String: String] = AuditAndSyncService.loadBenchPortLabels()
    var detectedPortLocationByDeviceKey: [String: String] = [:]

    // Coalescing & internal sequencing state (non-UI)
    private var pendingReservedDiskIDs: Set<String> = []
    @ObservationIgnored private var pendingDiskRefresh = false
    @ObservationIgnored private var hotPlugTask: Task<Void, Never>?
    @ObservationIgnored private var nextConsoleLineID = 1
    @ObservationIgnored private var pendingAuditTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var finalizingJobIDs: Set<UUID> = []
    @ObservationIgnored private var webhookOutboxClearGeneration: Int = 0
    @ObservationIgnored private var lastPlannedSyncCategories: Set<SyncCategory>? = nil
    @ObservationIgnored private var lastAuthenticatedUsername: String? = nil
    /// Test-only escape hatch; production code always fails closed when unauthenticated.
    @ObservationIgnored var bypassAuthChecksForUnitTests: Bool = false

    // Authentication & Role-Based Access Control (v2.8.0)
    let auth: AppAuthController

    // Isolated Apple Silicon (M-Series) Workbench Controller
    let appleSilicon = AppleSiliconController()

    // Isolated Intel T2 DFU (BridgeOS) Workbench Controller (v2.6.0)
    let intelT2DFU = IntelT2DFUController()
    var isProbingBlankT2Model = false

    // Kernel Panic Log Scanner & Eraser State (TDM Intel Macs — v3.1.1, Admin-only by default)
    var tdmPanicScans: [String: PanicLogScanResult] = [:]
    var panicScanResultsByDiskID: [String: PanicLogScanResult] { tdmPanicScans }
    var isScanningTDMPanics = false
    var isErasingTDMPanics = false

    // Automated Internet Recovery Stuck Device Rescue Controller (v2.7.0)
    let internetRecoveryRescue = InternetRecoveryRescueController()
    var rescuePreselectedDiskID: String?
    var rescuePreselectedModelID: String?
    var preferredTDMOverrideImageID: String?
    var activeRestoreImageByJobID: [UUID: String] = [:]
    var jobAutoEjectByJobID: [UUID: Bool] = [:]

    // Services
    private let catalogService = ModelCatalogService()
    private let diskService = DiskDiscoveryService()
    private let libraryService = ImageLibraryAndDownloaderService()
    private let auditSyncService = AuditAndSyncService()
    private let librarySyncService = LibrarySyncService()
    private let permissionService = PermissionManagerService()
    private let updateService = AppUpdateService()
    private let executor = CommandExecutionService()
    private let hotPlugWatcher = DiskHotPlugWatcher()
    private let sleepManager = SleepPreventionManager.shared

    init() {
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if isRunningUnitTests {
            let tempStoreURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("yes-restore-auth-test-\(UUID().uuidString).json")
            self.auth = AppAuthController(
                storageURL: tempStoreURL,
                hmacKeyProvider: { Data("YesRestoreBackupUnitTestHMACKey3".utf8) }
            )
        } else {
            self.auth = AppAuthController()
        }

        let savedHost = UserDefaults.standard.string(forKey: "YesRestoreBackup.HostWorkspacePath")
        let resolvedHost = (savedHost != nil && !(savedHost ?? "").isEmpty)
            ? savedHost!
            : LibrarySyncService.defaultHostWorkspacePath
        self.hostWorkspacePath = resolvedHost

        let savedExt = UserDefaults.standard.string(forKey: "YesRestoreBackup.ExternalDrivePath")
        let resolvedExt: String
        if let savedExt, !savedExt.isEmpty {
            resolvedExt = savedExt
        } else if Bundle.main.bundlePath.hasPrefix("/Volumes/") {
            let comps = Bundle.main.bundlePath.split(separator: "/")
            resolvedExt = comps.count >= 2 ? "/Volumes/\(comps[1])" : "/Volumes/os"
        } else {
            resolvedExt = "/Volumes/os"
        }
        self.externalDrivePath = resolvedExt

        let savedPath = UserDefaults.standard.string(forKey: "YesRestoreBackup.ActiveDrivePath")
        if let savedPath, !savedPath.isEmpty {
            self.activeDrivePath = savedPath
        } else if FileManager.default.fileExists(atPath: resolvedExt) {
            self.activeDrivePath = resolvedExt
        } else if LibrarySyncService.hasExistingWorkspace(at: resolvedHost) {
            self.activeDrivePath = resolvedHost
        } else {
            self.activeDrivePath = resolvedExt
        }

        if let savedFmt = UserDefaults.standard.string(forKey: "YesRestoreBackup.DefaultDMGFormat"),
           let parsedFmt = DMGCompressionFormat(rawValue: savedFmt) {
            self.defaultFormat = parsedFmt
        } else {
            self.defaultFormat = .ulfo
        }

        self.intelModels = catalogService.loadCatalog()
        self.modelOverrides = catalogService.loadOverrides()
        self.masterFeedURL = libraryService.loadMasterFeedURL()
        self.savedLocalInstallerPaths = libraryService.loadSavedLocalInstallerPaths()
        self.updateFeedURL = updateService.loadFeedURL()
        self.updateFrequency = updateService.loadFrequency()
        self.lastUpdateCheckDate = updateService.loadLastCheckedDate()
        self.skippedUpdateVersion = updateService.loadSkippedVersion()

        self.appleSilicon.operatorUsernameProvider = { [weak self] in
            self?.auth.currentUsername ?? ""
        }
        self.appleSilicon.isAdminProvider = { [weak self] in
            self?.auth.isAdmin ?? false
        }
        self.appleSilicon.permissionProvider = { [weak self] permission in
            self?.auth.hasPermission(permission) ?? false
        }
        self.completionWebhookConfig = Self.loadPersistedWebhookConfig(isUnitTest: isRunningUnitTests)

        self.appleSilicon.onDeviceCompleted = { [weak self] deviceLabel, modeLabel, detail, succeeded in
            self?.recordCompletedDevice(
                deviceLabel: deviceLabel,
                modeLabel: modeLabel,
                detail: detail,
                succeeded: succeeded
            )
        }
        self.appleSilicon.onAuditEntryRecorded = { [weak self] csvRow, operatorName in
            self?.handleRecordedAuditCSVRow(csvRow, operatorUsername: operatorName, hardwareQC: nil)
        }
        self.intelT2DFU.operatorUsernameProvider = { [weak self] in
            self?.auth.currentUsername ?? ""
        }
        self.intelT2DFU.isAdminProvider = { [weak self] in
            self?.auth.isAdmin ?? false
        }
        self.intelT2DFU.permissionProvider = { [weak self] permission in
            self?.auth.hasPermission(permission) ?? false
        }
        self.intelT2DFU.onECIDSerialPaired = { [weak self] ecid, serial, modelID, modelName in
            self?.pairSerial(serial, toECID: ecid, modelID: modelID, modelName: modelName)
        }
        self.intelT2DFU.portLabelProvider = { [weak self] key in
            self?.displayPortLabel(forDiskOrECID: key)
        }
        self.intelT2DFU.onDeviceCompleted = { [weak self] deviceLabel, modeLabel, detail, succeeded in
            self?.recordCompletedDevice(
                deviceLabel: deviceLabel,
                modeLabel: modeLabel,
                detail: detail,
                succeeded: succeeded
            )
        }
        self.intelT2DFU.onAuditEntryRecorded = { [weak self] csvRow, operatorName in
            self?.handleRecordedAuditCSVRow(csvRow, operatorUsername: operatorName, hardwareQC: nil)
        }
        self.internetRecoveryRescue.permissionChecker = { [weak self] perm in
            self?.auth.hasPermission(perm) ?? false
        }

        if !isRunningUnitTests {
            auditSyncService.requestNotificationPermission()
            startHotPlugMonitoring()
        }
    }

    var hasBarcodeCapableSection: Bool {
        auth.canAccess(.tdmRestore)
            || auth.canAccess(.appleSilicon)
            || auth.canAccess(.intelT2DFU)
            || auth.canAccess(.auditHistory)
    }

    /// Returns whether a completed/running job requested auto-eject based on its launch arguments (M-27).
    func didJobRequestAutoEject(_ job: ParallelJobState) -> Bool {
        if let explicit = jobAutoEjectByJobID[job.id] {
            return explicit
        }
        if let msg = job.lastResultMessage {
            let lower = msg.lowercased()
            if lower.contains("not ejected") || lower.contains("kept mounted") || lower.contains("--no-eject") {
                return false
            }
            if lower.contains("eject") {
                return true
            }
        }
        return false
    }

    /// Ensures the active navigation section and mode match the currently signed-in user's role & permissions.
    func enforceRoleNavigation() {
        guard auth.isAuthenticated else { return }
        let normalizedUser = auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let previousUser = lastAuthenticatedUsername,
           !previousUser.isEmpty,
           previousUser != normalizedUser {
            resetTransientSessionState()
        }
        lastAuthenticatedUsername = normalizedUser
        loginScreenNotice = nil
        if !auth.canAccess(selectedSection) {
            selectedSection = .dashboard
        }
        if !auth.isAdmin {
            dryRunMode = false
        }
        if !auth.hasPermission(.hostContentCacheControl), appleSilicon.selectedTab == .noDFUHostCache {
            appleSilicon.selectedTab = .dfuRestore
        }
        if !auth.hasPermission(.deploySyncAndMasterDrive) {
            showExternalPickerSheet = false
            showDeploySyncSheet = false
            showMasterDriveBuilderSheet = false
        }
        if !auth.hasPermission(.backupAndImageLibrary) {
            showBatchInstallersSheet = false
        }
        if !auth.hasPermission(.erasePanicLogs) {
            isPanicLogEraserPresented = false
        }
        if !hasBarcodeCapableSection {
            isBarcodeScannerPresented = false
        }
    }

    /// Defense-in-depth RBAC guard for granular function permissions at the controller layer.
    /// Fails closed when no user is authenticated.
    @discardableResult
    func requirePermission(_ permission: AppFunctionPermission, action actionName: String) -> Bool {
        if bypassAuthChecksForUnitTests { return true }
        guard auth.isAuthenticated else {
            let msg = "Authentication required before \(actionName). Please sign in first."
            statusBanner = msg
            permissionStatusMessage = msg
            return false
        }
        if !auth.hasPermission(permission) {
            let msg = "Permission required: your account does not have access to \(actionName). Ask an Administrator in User Management."
            statusBanner = msg
            permissionStatusMessage = msg
            return false
        }
        return true
    }

    /// Defense-in-depth RBAC guard for strictly Administrator-only actions (such as User Management).
    /// Fails closed when no user is authenticated.
    @discardableResult
    private func requireAdmin(_ actionName: String) -> Bool {
        if bypassAuthChecksForUnitTests { return true }
        guard auth.isAuthenticated else {
            let msg = "Authentication required before \(actionName). Please sign in as an Administrator."
            statusBanner = msg
            permissionStatusMessage = msg
            return false
        }
        if !auth.isAdmin {
            let msg = "Administrator privileges are required for \(actionName)."
            statusBanner = msg
            permissionStatusMessage = msg
            return false
        }
        return true
    }

    /// Defense-in-depth RBAC guard for single-entry QC PDF / thermal QR label actions.
    /// Permits full `.auditHistory` holders, or `.shiftQRReprint` holders strictly for their own entries.
    private func requireAuditOrOwnShiftReprint(for entry: AuditLogEntry, action actionName: String) -> Bool {
        if bypassAuthChecksForUnitTests { return true }
        guard auth.isAuthenticated else {
            let msg = "Authentication required before \(actionName). Please sign in first."
            statusBanner = msg
            permissionStatusMessage = msg
            return false
        }
        if auth.hasPermission(.auditHistory) {
            return true
        }
        if auth.hasPermission(.shiftQRReprint) {
            let currentUser = auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            if let entryOperator = entry.parsedOperator?.trimmingCharacters(in: .whitespacesAndNewlines),
               !currentUser.isEmpty,
               entryOperator.caseInsensitiveCompare(currentUser) == .orderedSame {
                return true
            }
            let msg = "Permission denied: Standard Users with Shift QR Reprint can only export or print labels for their own completed devices."
            statusBanner = msg
            permissionStatusMessage = msg
            return false
        }
        return requirePermission(.auditHistory, action: actionName)
    }

    /// Centralized sign-out entry point (Sidebar, ⌘⇧L, Menu Bar).
    /// Prompts for confirmation when active operations are in flight; otherwise signs out immediately.
    func requestSignOut() {
        if hasAnyActiveOperation {
            showLogoutConfirmWithActiveOps = true
        } else {
            logoutCurrentUser()
        }
    }

    /// Navigates directly into Intel TDM Restore with Clean Data Erase mode armed.
    func openTDMClearDataMode() {
        guard requirePermission(.tdmRestore, action: "opening Intel Target Disk Mode"),
              requirePermission(.clearDataSysprep, action: "running Clear Data / Sysprep") else { return }
        tdmDraft.cleanDataEraseMode = true
        selectedSection = .tdmRestore
    }

    /// Opens the non-disruptive Panic Log Eraser popup without changing the active workbench or interrupting background jobs.
    func openPanicLogEraser() {
        guard requirePermission(.erasePanicLogs, action: "opening the Panic Log Eraser") else { return }
        isPanicLogEraserPresented = true
        if !isRefreshingDisks {
            Task { @MainActor [weak self] in
                await self?.refreshDisks()
            }
        }
    }

    /// Resets transient per-session UI state and workbench drafts when logging out or switching users,
    /// without cancelling any running background operations.
    private func resetTransientSessionState() {
        showLogoutConfirmWithActiveOps = false
        preferredTDMOverrideImageID = nil
        showExternalPickerSheet = false
        showDeploySyncSheet = false
        showMasterDriveBuilderSheet = false
        showBatchInstallersSheet = false
        isBarcodeScannerPresented = false
        isPanicLogEraserPresented = false
        dismissedSafeToUnplugJobIDs.removeAll()
        lastScannedBarcodeSerial = nil
        pendingBarcodeDispatch = nil
        statusBanner = nil
        permissionStatusMessage = nil
        verificationResultText = nil
        masterFeedError = nil
        appleSilicon.resetSessionState()
        intelT2DFU.resetSessionState()
        internetRecoveryRescue.resetSessionState()

        // Reset transient workbench drafts so no prior technician's inputs leak across sessions.
        tdmDraft.selectedDiskIDs = []
        tdmDraft.perDiskModelIDs = [:]
        tdmDraft.perDiskOverrideImageIDs = [:]
        tdmDraft.perDiskSerialInputs = [:]
        tdmDraft.perDiskIntakeScorecards = [:]
        tdmDraft.manuallyEditedModelDiskIDs = []
        tdmDraft.knownAutoHandledDiskIDs = []
        tdmDraft.serialInput = ""
        tdmDraft.notesInput = ""
        tdmDraft.forceCompleteSecurityErase = false
        tdmDraft.verifyChecksumAfterRestore = false
        tdmDraft.autoEjectWhenFinished = true
        tdmDraft.renameToMacintoshHD = true
        tdmDraft.cleanDataEraseMode = false

        appleSiliconDraft.selectedECIDs = []
        appleSiliconDraft.perECIDSerialInputs = [:]
        appleSiliconDraft.remoteSSHHost = ""
        appleSiliconDraft.remoteSSHUser = "admin"
        appleSiliconDraft.guideModelID = ""

        backupDraft.selectedSourceVolumeIDs = []
        backupDraft.backupFileName = ""
        backupDraft.cleanOOBEInImage = false
        backupDraft.selectedMasterFeedIDs = []
        backupDraft.directMasterURL = ""
        backupDraft.directMasterFileName = ""
        backupDraft.directMasterSHA256 = ""
        backupDraft.librarySearchText = ""

        auditFilterDraft.searchText = ""
        auditFilterDraft.selectedStatus = "All"
        auditFilterDraft.selectedCategory = "All"
        auditFilterDraft.selectedOperator = "All"
        auditFilterDraft.selectedDateRange = "All Time"

        modelRulesDraft.selectedPlatform = "Intel"
        modelRulesDraft.searchText = ""
        modelRulesDraft.selectedFamily = "All"
    }

    /// Signs out the current user and returns to the Login Gate without cancelling any running restores/backups.
    func logoutCurrentUser() {
        auth.logout()
        lastAuthenticatedUsername = nil
        resetTransientSessionState()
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

    /// All non-Host external physical disks (Host MacBook internal & boot disks are permanently hidden & protected).
    var externalConnectedDisks: [ConnectedDiskInfo] {
        connectedDisks.filter { !HostMachineProtection.isHostDisk($0) && !$0.isDiskImage }
    }

    var tdmCandidateDisks: [ConnectedDiskInfo] {
        externalConnectedDisks.filter { $0.isTDMTargetAllowed }
    }

    var thunderboltTDMDisks: [ConnectedDiskInfo] {
        tdmCandidateDisks.filter { $0.isThunderbolt }
    }

    /// Mounted external macOS volumes eligible for Backup/Capture/OOBE (Host MacBook volumes permanently excluded).
    var mountedIntelSourceVolumes: [MountedVolumeInfo] {
        externalConnectedDisks
            .flatMap { $0.volumes }
            .filter { $0.detectedOSVersion != nil && $0.mountPoint != "/" && $0.mountPoint != "/System/Volumes/Data" }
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

    /// True when any job is actively writing/mutating the image library (`imgs/`), as opposed to read-only restores.
    var hasRunningLibraryWriterJob: Bool {
        runningJobs.contains { $0.category == .backup || $0.category == .download || $0.category == .maintenance }
    }

    var runningTargetDiskIDs: Set<String> {
        Set(runningJobs.compactMap(\.targetDiskID)).union(pendingReservedDiskIDs)
    }

    var activeRestoreImageFileNames: Set<String> {
        let activeIDs = Set(runningJobs.map(\.id))
        return Set(activeRestoreImageByJobID.filter { activeIDs.contains($0.key) }.values)
    }

    var hasAnyActiveOperation: Bool {
        hasRunningJob
            || appleSilicon.hasRunningJob
            || appleSilicon.isDownloadingIPSW
            || appleSilicon.isRunningOOBE
            || appleSilicon.isErasingOOBEPanics
            || appleSilicon.isUpdatingContentCache
            || intelT2DFU.hasRunningJob
            || intelT2DFU.isDownloadingFirmware
            || internetRecoveryRescue.isActive
            || isScanningTDMPanics
            || isErasingTDMPanics
            || isCleaningStaging
            || isSyncingImages
            || isDeploying
            || isSettingUpHost
            || isVerifyingAllImages
            || isUpdating
    }

    var totalRunningOperationsCount: Int {
        var count = runningJobsCount
        count += appleSilicon.runningJobs.count
        if appleSilicon.isDownloadingIPSW { count += 1 }
        if appleSilicon.isRunningOOBE || appleSilicon.isErasingOOBEPanics { count += 1 }
        if appleSilicon.isUpdatingContentCache { count += 1 }
        count += intelT2DFU.runningJobs.count
        if intelT2DFU.isDownloadingFirmware { count += 1 }
        if internetRecoveryRescue.isActive { count += 1 }
        if isScanningTDMPanics { count += 1 }
        let hasRunningPanicEraseJob = runningJobs.contains { $0.resourceKey?.hasPrefix("panic:") == true }
        if isErasingTDMPanics && !hasRunningPanicEraseJob { count += 1 }
        if isCleaningStaging { count += 1 }
        if isSyncingImages { count += 1 }
        if isDeploying { count += 1 }
        if isSettingUpHost { count += 1 }
        if isVerifyingAllImages { count += 1 }
        if isUpdating { count += 1 }
        return count
    }

    /// Returns whether a running/recent `ParallelJobState` is visible to the currently authenticated user.
    func isJobVisibleToCurrentUser(_ job: ParallelJobState) -> Bool {
        guard auth.isAuthenticated else { return false }
        if auth.isAdmin { return true }
        let currentUser = auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        if !currentUser.isEmpty && job.ownerUsername.caseInsensitiveCompare(currentUser) == .orderedSame {
            return true
        }
        if job.ownerRole == .admin {
            return false
        }
        if !job.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if job.category == .tdmRestore && auth.canAccess(.tdmRestore) {
            return true
        }
        if auth.canManageBackupAndLibrary && (job.category == .backup || job.category == .download || job.category == .maintenance) {
            return true
        }
        return false
    }

    /// RBAC-aware count of running operations visible to the currently authenticated user's role.
    /// Returns `0` when unauthenticated so lock-screen and menu bar never leak bench activity.
    func visibleRunningOperationsCount() -> Int {
        guard auth.isAuthenticated else { return 0 }
        if auth.isAdmin {
            return totalRunningOperationsCount
        }
        let currentUser = auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleJobs = runningJobs.filter { isJobVisibleToCurrentUser($0) }
        var count = visibleJobs.count

        if auth.canAccess(.appleSilicon) {
            let visibleMJobs = appleSilicon.runningJobs.filter {
                let owner = $0.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                return owner.isEmpty || (!currentUser.isEmpty && owner.caseInsensitiveCompare(currentUser) == .orderedSame)
            }
            count += visibleMJobs.count
            if appleSilicon.isDownloadingIPSW && auth.canManageBackupAndLibrary { count += 1 }
            if appleSilicon.isRunningOOBE || (appleSilicon.isErasingOOBEPanics && auth.canErasePanicLogs) { count += 1 }
        }
        if auth.canControlHostContentCache && appleSilicon.isUpdatingContentCache { count += 1 }

        if auth.canAccess(.intelT2DFU) {
            let visibleT2Jobs = intelT2DFU.runningJobs.filter {
                let owner = $0.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                return owner.isEmpty || (!currentUser.isEmpty && owner.caseInsensitiveCompare(currentUser) == .orderedSame)
            }
            count += visibleT2Jobs.count
            if intelT2DFU.isDownloadingFirmware && auth.canManageBackupAndLibrary { count += 1 }
        }

        if auth.canUseInternetRecoveryRescue && internetRecoveryRescue.isActive { count += 1 }
        if auth.canErasePanicLogs {
            if isScanningTDMPanics { count += 1 }
            let hasVisiblePanicEraseJob = visibleJobs.contains { $0.resourceKey?.hasPrefix("panic:") == true }
            if isErasingTDMPanics && !hasVisiblePanicEraseJob { count += 1 }
        }
        if auth.canManageBackupAndLibrary {
            if isCleaningStaging { count += 1 }
            if isVerifyingAllImages { count += 1 }
        }
        if auth.canDeployAndSync {
            if isSyncingImages { count += 1 }
            if isDeploying { count += 1 }
            if isSettingUpHost { count += 1 }
        }
        if auth.canManagePermissionsAndUpdates && isUpdating { count += 1 }
        return count
    }

    var runningBackupVolumeIDs: Set<String> {
        Set(runningJobs.filter { $0.category == .backup }.compactMap(\.resourceKey))
    }

    var runningDownloadInstallerIDs: Set<String> {
        Set(runningJobs.filter { $0.category == .download }.compactMap(\.resourceKey))
    }

    var runningMasterDownloadIDs: Set<String> {
        runningDownloadInstallerIDs
    }

    var runningMaintenanceKeys: Set<String> {
        Set(runningJobs.filter { $0.category == .maintenance }.compactMap(\.resourceKey))
    }

    var isHostIntel: Bool {
        #if arch(x86_64)
        return true
        #else
        return false
        #endif
    }

    var hostOSMajor: Int {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    }

    var hostOSVersionString: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion > 0
            ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
            : "\(v.majorVersion).\(v.minorVersion)"
    }

    var isSIPEnabled: Bool = true

    /// Mounted volumes on external physical drives excluding Host Boot/Internal disks and the active imaging volume itself.
    /// Ideal for flashing a bootable installer onto a single partition of a multi-partition external hard drive.
    var externalPartitionVolumes: [MountedVolumeInfo] {
        let protectedRoots = [activeDrivePath, externalDrivePath]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { Self.normalizedFilePath($0) }
        return connectedDisks
            .filter { !$0.isBootDisk && !$0.isInternal && !$0.isDiskImage && !$0.isImagingDrive }
            .flatMap(\.volumes)
            .filter { vol in
                let mnt = Self.normalizedFilePath(vol.mountPoint)
                guard !mnt.isEmpty, mnt != "/", !mnt.lowercased().hasPrefix("/system") else { return false }
                if protectedRoots.contains(where: { Self.isPath(mnt, sameOrParentOf: $0) }) {
                    return false
                }
                return true
            }
            .sorted { $0.volumeName.localizedCaseInsensitiveCompare($1.volumeName) == .orderedAscending }
    }

    /// Combines user-selected / `/Applications` / `<drive>/installers` local installers with Apple Software Update items without duplicating `/Applications` apps.
    var allAvailableInstallers: [OfficialInstallerItem] {
        let localPaths = Set(localInstallers.compactMap { $0.localAppPath.map { URL(fileURLWithPath: $0).standardizedFileURL.path } })
        let filteredRemote = officialInstallers.filter { item in
            guard let path = item.localAppPath else { return true }
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            return !localPaths.contains(std)
        }
        return localInstallers + filteredRemote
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

    func backupSpaceReport(for volumes: [MountedVolumeInfo]) -> DriveSpaceReport {
        if volumes.isEmpty {
            let minReq = DriveSpaceGuard.requiredBytesForBackup(sourceUsedBytes: 0)
            return DriveSpaceGuard.evaluate(drivePath: activeDrivePath, requiredBytes: minReq)
        }
        let totalRequired = volumes.reduce(Int64(0)) { partial, vol in
            partial + DriveSpaceGuard.requiredBytesForBackup(sourceUsedBytes: vol.usedBytes)
        }
        return DriveSpaceGuard.evaluate(drivePath: activeDrivePath, requiredBytes: totalRequired)
    }

    func downloadSpaceReport(count: Int = 1) -> DriveSpaceReport {
        let multiplier = Int64(max(1, count))
        return DriveSpaceGuard.evaluate(
            drivePath: activeDrivePath,
            requiredBytes: DriveSpaceGuard.minimumDownloadAndPackageBytes * multiplier
        )
    }

    // MARK: - Refresh All

    func refreshAll() async {
        async let preflightTask: Void = refreshPreflight()
        async let imagesTask: Void = refreshImages()
        async let localInstallersTask: Void = refreshLocalInstallers()
        async let auditTask: Void = refreshAuditLogs()
        async let savedLogsTask: Void = refreshSavedJobLogs()
        async let permissionsTask: Void = refreshPermissions()
        async let disksTask: Void = refreshDisks()
        async let sipTask: Void = refreshSIPStatus()
        async let hostExtTask: Void = refreshHostAndExternalState()
        async let mSeriesTask: Void = appleSilicon.refreshAll(drivePath: activeDrivePath)
        async let t2Task: Void = intelT2DFU.refreshAll(drivePath: activeDrivePath, checkRemoteFeed: false)
        async let ecidMapTask: Void = refreshECIDSerialMappings()
        async let outboxTask: Void = refreshWebhookOutbox()
        _ = await (preflightTask, imagesTask, localInstallersTask, auditTask, savedLogsTask, permissionsTask, disksTask, sipTask, hostExtTask, mSeriesTask, t2Task, ecidMapTask, outboxTask)
        await checkForUpdatesIfScheduled()
    }

    func refreshDriveContents() async {
        async let imagesTask: Void = refreshImages()
        async let auditTask: Void = refreshAuditLogs()
        async let ecidMapTask: Void = refreshECIDSerialMappings()
        async let outboxTask: Void = refreshWebhookOutbox()
        async let preflightTask: Void = refreshPreflight()
        _ = await (imagesTask, auditTask, ecidMapTask, outboxTask, preflightTask)
    }

    func refreshSIPStatus() async {
        let enabled: Bool = await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/csrutil")
            process.arguments = ["status"]
            process.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
                try? pipe.fileHandleForWriting.close()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                try? pipe.fileHandleForReading.close()
                process.waitUntilExit()
                let out = String(data: data, encoding: .utf8) ?? ""
                return !out.localizedCaseInsensitiveContains("disabled")
            } catch {
                return true
            }
        }.value
        isSIPEnabled = enabled
    }

    // MARK: - Permission Manager Actions

    func refreshPermissions() async {
        managedPermissions = await permissionService.evaluateAllPermissions(activeDrivePath: activeDrivePath)
        let (zpActive, signingStatus) = await Task.detached(priority: .utility) {
            (ZeroPromptAuthService.isActive(), BenchCodeSigningService.evaluateStatus())
        }.value
        isZeroPromptAccessActive = zpActive
        benchSigningStatus = signingStatus
        if managedPermissions.first(where: { $0.id == .fullDiskAccess })?.state == .granted {
            isWaitingForFDAGrant = false
        }
    }

    func configurePermanentFullDiskAccess() async {
        guard requirePermission(.permissionsAndUpdates, action: "configuring Full Disk Access") else { return }
        guard !isConfiguringPermanentFDA else { return }
        guard !hasAnyActiveOperation else {
            permissionStatusMessage = "Wait for active imaging, DFU, Rescue, or Sync operations to complete before re-signing the app."
            return
        }
        isConfiguringPermanentFDA = true
        defer { isConfiguringPermanentFDA = false }

        let result = await permissionService.configurePermanentFullDiskAccess()
        permissionStatusMessage = result.message
        await refreshPermissions()

        guard result.success else { return }

        if result.requiresRelaunch {
            fdaNeedsRelaunchAfterSigning = true
        }

        let currentlyGranted = managedPermissions.first(where: { $0.id == .fullDiskAccess })?.state == .granted
        if !currentlyGranted && !result.directTCCGrantApplied {
            isWaitingForFDAGrant = true
            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
            revealAppInFinder()
        }
    }

    func relaunchApplication() {
        guard requirePermission(.permissionsAndUpdates, action: "relaunching the application") else { return }
        guard !hasAnyActiveOperation else {
            permissionStatusMessage = "Wait for active operations to complete before relaunching."
            return
        }
        let bundlePath = Bundle.main.bundleURL.standardizedFileURL.path
        let pid = ProcessInfo.processInfo.processIdentifier
        let qBundle = CommandExecutionService.shellQuote(bundlePath)
        let relaunchCmd = "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \(qBundle)"
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/zsh")
        launcher.arguments = ["-f", "-c", "/usr/bin/nohup /bin/zsh -f -c \(CommandExecutionService.shellQuote(relaunchCmd)) >/dev/null 2>&1 &"]
        launcher.standardInput = FileHandle.nullDevice
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        do {
            try launcher.run()
            NSApplication.shared.terminate(nil)
        } catch {
            permissionStatusMessage = "Could not relaunch automatically: \(error.localizedDescription). Please quit (⌘Q) and reopen manually."
        }
    }

    func exportFDAMobileConfig() {
        guard requirePermission(.permissionsAndUpdates, action: "exporting MDM Full Disk Access profiles") else { return }
        let req = benchSigningStatus?.effectivePPPCRequirement ?? BenchCodeSigningService.fallbackCommonNameRequirement
        let xml = BenchCodeSigningService.generatePPPCMobileConfig(designatedRequirement: req)

        let panel = NSSavePanel()
        panel.title = "Export MDM Full Disk Access Profile (.mobileconfig)"
        panel.nameFieldStringValue = "Yes-Restore-and-Backup-FullDiskAccess.mobileconfig"
        if let profileType = UTType(filenameExtension: "mobileconfig") {
            panel.allowedContentTypes = [profileType]
        }
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let destURL = panel.url else { return }
        do {
            try xml.write(to: destURL, atomically: true, encoding: .utf8)
            permissionStatusMessage = "Exported MDM PPPC profile to '\(destURL.lastPathComponent)'. Deploy via Jamf, Kandji, Mosyle, or Apple Business Manager for zero-touch fleet FDA."
            NSWorkspace.shared.activateFileViewerSelecting([destURL])
        } catch {
            permissionStatusMessage = "Failed to export .mobileconfig profile: \(error.localizedDescription)"
        }
    }

    func enableZeroPromptAccess() async {
        guard requirePermission(.permissionsAndUpdates, action: "enabling Zero-Prompt access") else { return }
        guard !isConfiguringZeroPrompt else { return }
        isConfiguringZeroPrompt = true
        defer { isConfiguringZeroPrompt = false }
        let result = await permissionService.enableZeroPromptAccess()
        permissionStatusMessage = result.message
        await refreshPermissions()
    }

    func revokeZeroPromptAccess() async {
        guard requirePermission(.permissionsAndUpdates, action: "revoking Zero-Prompt access") else { return }
        guard !isConfiguringZeroPrompt else { return }
        guard !hasAnyActiveOperation else {
            permissionStatusMessage = "Cannot revoke Zero-Prompt access while imaging, DFU, Rescue, or Sync operations are running."
            return
        }
        isConfiguringZeroPrompt = true
        defer { isConfiguringZeroPrompt = false }
        let result = await permissionService.revokeZeroPromptAccess()
        permissionStatusMessage = result.message
        await refreshPermissions()
    }

    func requestNotificationPermission() async {
        guard !isRequestingNotifications else { return }
        isRequestingNotifications = true
        defer { isRequestingNotifications = false }
        let granted = await permissionService.requestNotifications()
        permissionStatusMessage = granted
            ? "macOS completion notifications enabled."
            : "Notifications not enabled. You can allow them anytime in System Settings."
        await refreshPermissions()
    }

    func testAdministratorElevation() async {
        guard requirePermission(.permissionsAndUpdates, action: "testing administrator elevation") else { return }
        guard !isTestingAdminAuth else { return }
        isTestingAdminAuth = true
        defer { isTestingAdminAuth = false }
        let result = await permissionService.testAdministratorElevation()
        permissionStatusMessage = result.message
        await refreshPermissions()
    }

    func repairCLIExecutablePermissions() async {
        guard requirePermission(.permissionsAndUpdates, action: "repairing CLI permissions") else { return }
        guard !isRepairingCLI else { return }
        isRepairingCLI = true
        defer { isRepairingCLI = false }
        permissionStatusMessage = await permissionService.repairCLIExecutablePermissions(activeDrivePath: activeDrivePath)
        await refreshPermissions()
        await refreshPreflight()
    }

    func openSystemSettings(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    func openPrivacyAndSecuritySettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy")
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    // MARK: - Auto App Updater Actions

    func checkForUpdatesIfScheduled() async {
        guard auth.isAuthenticated && auth.hasPermission(.permissionsAndUpdates) else { return }
        guard updateService.shouldAutoCheckNow() else { return }
        await checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) async {
        if userInitiated {
            guard requirePermission(.permissionsAndUpdates, action: "checking for updates") else { return }
        } else {
            guard auth.isAuthenticated && auth.hasPermission(.permissionsAndUpdates) else { return }
        }
        guard !isUpdating else { return }
        if case .checking = updateStatus { return }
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
        guard requirePermission(.permissionsAndUpdates, action: "installing application updates") else { return }
        guard !isUpdating else { return }
        guard !hasAnyActiveOperation else {
            let msg = "Wait for all active TDM, M-Series DFU, Intel T2 DFU, Rescue, or Sync jobs to finish before installing an update."
            statusBanner = msg
            updateStatus = .failed(msg)
            return
        }
        isUpdating = true
        defer { isUpdating = false }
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
            try? await Task.sleep(for: .milliseconds(450))
            NSApp.terminate(nil)
        } catch {
            updateStatus = .failed(error.localizedDescription)
        }
    }

    func skipUpdateVersion(_ version: String) {
        guard requirePermission(.permissionsAndUpdates, action: "managing application updates") else { return }
        skippedUpdateVersion = version
        updateService.saveSkippedVersion(version)
        updateStatus = .upToDate(checkedAt: Date())
    }

    func installOfflineUpdatePackage() {
        guard requirePermission(.permissionsAndUpdates, action: "installing offline updates") else { return }
        guard !isUpdating else { return }
        guard !hasAnyActiveOperation else {
            statusBanner = "Wait for all active TDM, M-Series DFU, Intel T2 DFU, Rescue, or Sync jobs to finish before installing an offline update."
            return
        }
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
        guard requirePermission(.permissionsAndUpdates, action: "exporting update manifests") else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "update.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let json = AppUpdateService.generateSampleManifestJSON()
        do {
            try json.write(to: dest, atomically: true, encoding: .utf8)
            statusBanner = "Exported sample update.json to \(dest.lastPathComponent)."
        } catch {
            statusBanner = "Failed to export update.json: \(error.localizedDescription)"
        }
    }

    func refreshDisks() async {
        if isRefreshingDisks {
            pendingDiskRefresh = true
            return
        }
        isRefreshingDisks = true
        defer { isRefreshingDisks = false }

        repeat {
            pendingDiskRefresh = false
            let protectedPaths = [externalDrivePath, hostWorkspacePath]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            connectedDisks = await diskService.discoverDisks(
                activeImagingDrivePath: activeDrivePath,
                additionalProtectedPaths: protectedPaths,
                intelCatalog: intelModels,
                busyDiskIDs: runningTargetDiskIDs
            )
        } while pendingDiskRefresh

        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            let portMap = await Task.detached(priority: .utility) {
                AuditAndSyncService.detectConnectedPortLocationIDs()
            }.value
            detectedPortLocationByDeviceKey = portMap
        }

        // Background async 4-char EEEE serial lookup for any blank USB TDM disk exposing a 12-char Intel serial
        let unresolvedSerialDisks = connectedDisks.filter {
            $0.isTDMTargetAllowed && $0.detectedModelHint == nil && $0.detectedSerialHint != nil
        }
        if !unresolvedSerialDisks.isEmpty {
            Task { [weak self] in
                guard let self else { return }
                var anyResolved = false
                for disk in unresolvedSerialDisks {
                    guard let sn = disk.detectedSerialHint else { continue }
                    if let hit = await IntelSerialModelDecoder.shared.resolveModel(forSerial: sn) {
                        KnownHardwareCacheService.shared.remember(
                            modelIdentifier: hit.modelID,
                            macSerial: sn,
                            ssdSerial: disk.hardwareFingerprint?.ssdHardwareSerial,
                            switchUID: disk.hardwareFingerprint?.thunderboltSwitchUID,
                            source: hit.source
                        )
                        anyResolved = true
                    }
                }
                if anyResolved {
                    await self.refreshDisks()
                }
            }
        }
    }

    func refreshImages() async {
        images = await libraryService.scanImages(
            inDrive: activeDrivePath,
            catalog: intelModels,
            overrides: modelOverrides
        )
        if let preferredID = preferredTDMOverrideImageID,
           !images.contains(where: { $0.id == preferredID }) {
            preferredTDMOverrideImageID = nil
        }
        storageBreakdown = await libraryService.analyzeDriveStorage(
            inDrive: activeDrivePath,
            images: images
        )
    }

    func cleanStaleStagingFiles() async {
        guard requirePermission(.backupAndImageLibrary, action: "cleaning stale staging files") else { return }
        guard !isCleaningStaging else { return }
        guard !isSyncingImages && !isDeploying else {
            statusBanner = "Wait for active Deploy or Two-Way Sync operations to finish before cleaning staging files."
            return
        }
        guard !hasRunningLibraryWriterJob else {
            statusBanner = "Wait for active backup or download jobs to finish before cleaning staging files."
            return
        }
        isCleaningStaging = true
        defer { isCleaningStaging = false }
        do {
            let result = try await libraryService.cleanStaleStagingFiles(inDrive: activeDrivePath)
            if result.removedCount > 0 {
                let reclaimed = ByteCountFormatter.string(fromByteCount: result.reclaimedBytes, countStyle: .file)
                statusBanner = "Cleaned \(result.removedCount) stale staging item(s) (\(reclaimed) reclaimed)."
            } else {
                statusBanner = "No stale staging files found in \(activeDrivePath)/imgs."
            }
            await refreshImages()
            await refreshPreflight()
        } catch {
            statusBanner = "Cleanup failed: \(error.localizedDescription)"
        }
    }

    func refreshAuditLogs() async {
        let drive = activeDrivePath
        async let loadedAudit = auditSyncService.loadAuditHistory(fromDrive: drive)
        async let loadedMappings: [String: ECIDSerialMapping] = Task.detached(priority: .utility) {
            AuditAndSyncService.loadECIDSerialMappings(drivePath: drive)
        }.value
        async let loadedOutbox: [WebhookOutboxItem] = Task.detached(priority: .utility) {
            AuditAndSyncService.loadWebhookOutbox(drivePath: drive)
        }.value
        let (entries, mappings, outbox) = await (loadedAudit, loadedMappings, loadedOutbox)
        auditEntries = entries
        ecidSerialMappings = mappings
        pendingWebhookOutbox = outbox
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
        async let remoteTask = libraryService.fetchOfficialAppleInstallers()
        async let localTask = libraryService.scanLocalInstallers(
            inDrive: activeDrivePath,
            savedPaths: savedLocalInstallerPaths
        )
        let (remote, local) = await (remoteTask, localTask)
        officialInstallers = remote
        localInstallers = local
        isRefreshingInstallers = false
    }

    func refreshLocalInstallers() async {
        localInstallers = await libraryService.scanLocalInstallers(
            inDrive: activeDrivePath,
            savedPaths: savedLocalInstallerPaths
        )
    }

    // MARK: - Master Image Downloader ("Hello"-Screen Restore DMGs)

    func refreshMasterFeed() async {
        let trimmed = masterFeedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            masterFeedError = "Enter an https://... or local images.json catalog path first."
            return
        }
        isRefreshingMasterFeed = true
        masterFeedError = nil
        do {
            let loaded = try await libraryService.fetchMasterImageFeed(from: trimmed).map { item -> MasterImageFeedItem in
                let safeBase = Self.sanitizeFileName(item.fileName, fallback: "Master_Restore")
                let safeName = safeBase.lowercased().hasSuffix(".dmg") ? safeBase : "\(safeBase).dmg"
                guard safeName != item.fileName else { return item }
                return MasterImageFeedItem(
                    id: item.id,
                    osName: item.osName,
                    osVersion: item.osVersion,
                    osMajor: item.osMajor,
                    osBuild: item.osBuild,
                    fileName: safeName,
                    downloadURL: item.downloadURL,
                    sizeBytes: item.sizeBytes,
                    sha256: item.sha256,
                    notes: item.notes,
                    cleanOOBE: item.cleanOOBE
                )
            }
            masterFeedItems = loaded
            if loaded.isEmpty {
                masterFeedError = "Catalog loaded, but contains 0 Master DMG entries."
            } else {
                statusBanner = "Loaded \(loaded.count) Master Restore DMG(s) from catalog."
            }
        } catch {
            masterFeedError = error.localizedDescription
        }
        isRefreshingMasterFeed = false
    }

    func downloadMasterImages(_ items: [MasterImageFeedItem]) async {
        guard requirePermission(.backupAndImageLibrary, action: "downloading master images") else { return }
        guard !isSyncingImages && !isDeploying else {
            statusBanner = "Wait for active Deploy or Two-Way Sync operations to finish before downloading master images."
            return
        }
        let eligible = Self.deduplicating(
            items.filter { !runningMasterDownloadIDs.contains($0.id) },
            by: \.id
        )
        guard !eligible.isEmpty else { return }

        var batchItems: [BatchJobRequest] = []
        for item in eligible {
            let safeBase = Self.sanitizeFileName(item.fileName, fallback: "Master_Restore")
            let safeFileName = safeBase.lowercased().hasSuffix(".dmg") ? safeBase : "\(safeBase).dmg"
            var args = [
                "fetch-master",
                "--url", item.downloadURL,
                "--drive", activeDrivePath,
                "--out-name", safeFileName,
                "--os-name", item.osName,
                "--os-version", item.osVersion
            ]
            if let build = item.osBuild, !build.isEmpty {
                args += ["--os-build", build]
            }
            if let sha = item.sha256, !sha.isEmpty {
                args += ["--sha256", sha]
            }
            if dryRunMode {
                args.append("--dry-run")
            }
            batchItems.append(
                BatchJobRequest(
                    title: "Master DMG -> \(safeFileName)",
                    arguments: args,
                    category: .download,
                    resourceKey: item.id,
                    targetDiskID: nil
                )
            )
        }

        await executeEngineBatch(items: batchItems, requiresAdmin: false)
        await refreshImages()
        await refreshAuditLogs()
        await refreshPreflight()
    }

    func downloadDirectMasterURL(
        urlString: String,
        fileName: String? = nil,
        expectedSHA256: String? = nil,
        osName: String? = nil
    ) async {
        guard requirePermission(.backupAndImageLibrary, action: "downloading master images") else { return }
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            statusBanner = "Enter a direct Master .dmg URL (https://..., http://..., or local file path)."
            return
        }

        let cleanedName = fileName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawDerived: String
        if !cleanedName.isEmpty {
            rawDerived = cleanedName
        } else {
            let noQuery = trimmedURL.components(separatedBy: "?").first ?? trimmedURL
            let last = (noQuery as NSString).lastPathComponent
            rawDerived = last.isEmpty ? "Master_Restore.dmg" : last
        }
        let safeBase = Self.sanitizeFileName(rawDerived, fallback: "Master_Restore")
        let derivedName = safeBase.lowercased().hasSuffix(".dmg") ? safeBase : "\(safeBase).dmg"

        let inferred = ModelCatalogService.inferOS(fromFileName: osName?.isEmpty == false ? (osName ?? derivedName) : derivedName)
        let item = MasterImageFeedItem(
            id: "direct-\(derivedName)",
            osName: (osName?.isEmpty == false ? osName! : inferred.name),
            osVersion: inferred.major > 0 ? "\(inferred.major).0" : "Master",
            osMajor: inferred.major,
            osBuild: nil,
            fileName: derivedName,
            downloadURL: trimmedURL,
            sizeBytes: nil,
            sha256: expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            notes: "Direct Master DMG download",
            cleanOOBE: true
        )
        await downloadMasterImages([item])
    }

    func importLocalMasterDMGs() {
        guard requirePermission(.backupAndImageLibrary, action: "importing master DMG images") else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.diskImage]
        panel.prompt = "Import Master .dmg to Drive"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        Task { await importDroppedDMGs(panel.urls) }
    }

    func exportMasterFeedJSON(baseURL: String) {
        guard requirePermission(.backupAndImageLibrary, action: "exporting the master image feed") else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "images.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        let json = ImageLibraryAndDownloaderService.generateMasterFeedJSON(from: images, baseURL: baseURL)
        do {
            try json.write(to: dest, atomically: true, encoding: .utf8)
            statusBanner = "Exported Master Image Catalog (\(images.isEmpty ? "sample template" : "\(images.count) drive image(s)")) to \(dest.lastPathComponent)."
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            statusBanner = "Failed to export images.json: \(error.localizedDescription)"
        }
    }

    // MARK: - Local Installer Storage (.app / .pkg / .dmg) & Apple Installer Workbench

    func pickLocalInstallerFiles() {
        guard requirePermission(.backupAndImageLibrary, action: "managing local installers") else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        var types: [UTType] = [.applicationBundle, .diskImage]
        if let pkgType = UTType(filenameExtension: "pkg") {
            types.append(pkgType)
        }
        panel.allowedContentTypes = types
        panel.prompt = "Select macOS Installer (.app / .pkg / .dmg)"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        Task { await addLocalInstallerURLs(panel.urls) }
    }

    func addLocalInstallerURLs(_ urls: [URL]) async {
        guard requirePermission(.backupAndImageLibrary, action: "managing local installers") else { return }
        var addedCount = 0
        var rejectedNames: [String] = []
        var updatedPaths = savedLocalInstallerPaths

        for url in urls {
            let stdPath = url.standardizedFileURL.path
            if ImageLibraryAndDownloaderService.inspectLocalInstaller(at: url, isUserAdded: true) != nil {
                if !updatedPaths.contains(stdPath) {
                    updatedPaths.append(stdPath)
                    addedCount += 1
                }
            } else {
                rejectedNames.append(url.lastPathComponent)
            }
        }

        savedLocalInstallerPaths = updatedPaths
        libraryService.saveLocalInstallerPaths(updatedPaths)
        await refreshLocalInstallers()

        if addedCount > 0 && rejectedNames.isEmpty {
            statusBanner = "Added \(addedCount) local macOS installer(s) for USB flashing & OS installation."
        } else if addedCount > 0 {
            statusBanner = "Added \(addedCount) installer(s). Skipped invalid item(s): \(rejectedNames.joined(separator: ", "))."
        } else if !rejectedNames.isEmpty {
            statusBanner = "Unsupported file(s): \(rejectedNames.joined(separator: ", ")). Choose Install macOS*.app, InstallAssistant.pkg, or an installer .dmg."
        } else {
            statusBanner = "Selected local installer(s) are already in your list."
        }
    }

    func removeLocalInstaller(_ item: OfficialInstallerItem) async {
        guard requirePermission(.backupAndImageLibrary, action: "managing local installers") else { return }
        guard let path = item.localAppPath else { return }
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        savedLocalInstallerPaths.removeAll { URL(fileURLWithPath: $0).standardizedFileURL.path == std }
        libraryService.saveLocalInstallerPaths(savedLocalInstallerPaths)
        await refreshLocalInstallers()
        statusBanner = "Removed '\(item.title)' from local installers list (file on disk untouched)."
    }

    func fetchAppleInstallerApp(_ installer: OfficialInstallerItem) async {
        guard requirePermission(.backupAndImageLibrary, action: "downloading macOS installers") else { return }
        guard !runningDownloadInstallerIDs.contains(installer.id) else {
            statusBanner = "macOS \(installer.version) installer is already downloading."
            return
        }
        var args = ["fetch-installer", "--version", installer.version]
        if dryRunMode {
            args.append("--dry-run")
        }
        await executeEngineJob(
            title: "Download Installer -> macOS \(installer.version)",
            arguments: args,
            requiresAdmin: false,
            category: .download,
            resourceKey: installer.id,
            targetDiskID: nil,
            allowConcurrent: true
        )
        await refreshOfficialInstallers()
    }

    func installMacOSToTargetDisk(
        installer: OfficialInstallerItem,
        targetDisk: ConnectedDiskInfo?,
        targetVolume: MountedVolumeInfo? = nil,
        mode: ExternalInstallMode = .prepareAndLaunchGUI,
        volumeName: String = "Macintosh HD",
        ownerUser: String? = nil
    ) async {
        guard requirePermission(.backupAndImageLibrary, action: "installing macOS to external drives") else { return }
        guard let localPath = installer.localAppPath, installer.isInstalledLocally else {
            statusBanner = "Select a local .app, .pkg, or .dmg installer (or download from Apple first)."
            return
        }

        let cleanedVolName = volumeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveVolName = cleanedVolName.isEmpty ? "Macintosh HD" : cleanedVolName

        if mode == .bootableExternalDrive {
            if let vol = targetVolume {
                await flashInstallerToExternalVolume(installer: installer, targetVolume: vol)
                return
            }
            guard let disk = targetDisk else {
                statusBanner = "Select an external hard drive or partition first."
                return
            }
            await flashInstallerToUSB(
                installer: installer,
                targetDisk: disk,
                volumeName: cleanedVolName.isEmpty ? "Install macOS \(installer.osName)" : cleanedVolName
            )
            return
        }

        guard let disk = targetDisk else {
            statusBanner = "Select an external hard drive / SSD first."
            return
        }
        guard disk.isTDMTargetAllowed else {
            statusBanner = disk.safetyBlockReason ?? "Selected disk is protected."
            return
        }
        guard !runningTargetDiskIDs.contains(disk.id) else {
            statusBanner = "Disk \(disk.deviceIdentifier) already has an active job."
            return
        }

        let cliModeFlag = (mode == .directStartOSInstall) ? "cli" : "gui"
        var args = [
            "install-os",
            "--installer", localPath,
            "--disk", disk.deviceNode,
            "--mode", cliModeFlag,
            "--volume-name", effectiveVolName,
            "--drive", activeDrivePath,
            "--yes"
        ]
        if let user = ownerUser?.trimmingCharacters(in: .whitespacesAndNewlines), !user.isEmpty {
            args += ["--user", user]
        }
        if dryRunMode {
            args.append("--dry-run")
        }

        let requiresAdmin = !dryRunMode && (mode == .directStartOSInstall)
        let jobTitle = mode == .prepareAndLaunchGUI
            ? "Prepare External Drive -> \(disk.deviceIdentifier) (\(effectiveVolName))"
            : "Install macOS \(installer.osName) -> \(disk.deviceIdentifier)"

        await executeEngineJob(
            title: jobTitle,
            arguments: args,
            requiresAdmin: requiresAdmin,
            category: .tdmRestore,
            resourceKey: disk.id,
            targetDiskID: disk.id,
            allowConcurrent: true
        )
        await refreshDisks()
    }

    func flashInstallerToExternalVolume(installer: OfficialInstallerItem, targetVolume: MountedVolumeInfo) async {
        guard requirePermission(.backupAndImageLibrary, action: "flashing bootable installers") else { return }
        let normalizedDrive = URL(fileURLWithPath: activeDrivePath).standardizedFileURL.path
        let normalizedVol = URL(fileURLWithPath: targetVolume.mountPoint).resolvingSymlinksInPath().standardizedFileURL.path
        guard normalizedVol != "/",
              !normalizedVol.hasPrefix("/System"),
              normalizedVol != normalizedDrive,
              !normalizedDrive.hasPrefix(normalizedVol + "/") else {
            statusBanner = "Refusing to erase protected volume '\(targetVolume.volumeName)'."
            return
        }
        guard let parentDisk = connectedDisks.first(where: { disk in
            !disk.isBootDisk && !disk.isInternal && !disk.isDiskImage &&
            disk.volumes.contains(where: { $0.id == targetVolume.id })
        }) else {
            statusBanner = "Refusing to erase protected, internal, or disconnected volume '\(targetVolume.volumeName)'."
            return
        }
        guard !runningTargetDiskIDs.contains(parentDisk.id) else {
            statusBanner = "Disk \(parentDisk.deviceIdentifier) already has an active job."
            return
        }
        guard let localPath = installer.localAppPath, installer.isInstalledLocally else {
            statusBanner = "Select a local .app, .pkg, or .dmg installer first."
            return
        }

        var args = [
            "create-usb",
            "--installer", localPath,
            "--volume", targetVolume.mountPoint,
            "--drive", activeDrivePath,
            "--yes"
        ]
        if dryRunMode {
            args.append("--dry-run")
        }

        await executeEngineJob(
            title: "Bootable Partition -> \(targetVolume.volumeName)",
            arguments: args,
            requiresAdmin: !dryRunMode,
            category: .tdmRestore,
            resourceKey: targetVolume.id,
            targetDiskID: parentDisk.id,
            allowConcurrent: true
        )
        await refreshDisks()
    }

    // MARK: - Model Catalog & Overrides

    func bestImage(for model: IntelMacModel) -> OSImageItem? {
        catalogService.resolveBestImage(for: model, in: images, overrides: modelOverrides)
    }

    func bestImageMatch(for model: IntelMacModel) -> ResolvedImageMatch? {
        catalogService.resolveBestImageMatch(for: model, in: images, overrides: modelOverrides)
    }

    func setOverride(imageName: String?, forModelID modelID: String) async {
        guard requirePermission(.backupAndImageLibrary, action: "modifying model image overrides") else { return }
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
        guard requirePermission(.backupAndImageLibrary, action: "deleting OS images") else { return }
        guard !isSyncingImages && !isDeploying else {
            statusBanner = "Cannot delete \(image.fileName) while Deploy or Two-Way Sync is running."
            return
        }
        guard !runningMaintenanceKeys.contains(image.id) && !activeRestoreImageFileNames.contains(image.fileName) else {
            statusBanner = "Cannot delete \(image.fileName) while a restore or maintenance job is using it."
            return
        }
        do {
            try await libraryService.deleteImage(image)
            var overridesChanged = false
            for (modelID, assigned) in modelOverrides where assigned == image.fileName {
                modelOverrides.removeValue(forKey: modelID)
                overridesChanged = true
            }
            if overridesChanged {
                catalogService.saveOverrides(modelOverrides)
            }
            statusBanner = "Deleted \(image.fileName) (\(image.formattedSize) reclaimed)."
            await refreshImages()
            await refreshPreflight()
        } catch {
            statusBanner = "Delete failed: \(error.localizedDescription)"
        }
    }

    func renameImage(_ image: OSImageItem, to newName: String) async {
        guard requirePermission(.backupAndImageLibrary, action: "renaming OS images") else { return }
        guard !isSyncingImages && !isDeploying else {
            statusBanner = "Cannot rename \(image.fileName) while Deploy or Two-Way Sync is running."
            return
        }
        guard !runningMaintenanceKeys.contains(image.id) && !activeRestoreImageFileNames.contains(image.fileName) else {
            statusBanner = "Cannot rename \(image.fileName) while a restore or maintenance job is using it."
            return
        }
        do {
            let dest = try await libraryService.renameImage(image, to: newName)
            var overridesChanged = false
            for (modelID, assigned) in modelOverrides where assigned == image.fileName {
                modelOverrides[modelID] = dest.lastPathComponent
                overridesChanged = true
            }
            if overridesChanged {
                catalogService.saveOverrides(modelOverrides)
            }
            statusBanner = "Renamed \(image.fileName) -> \(dest.lastPathComponent)."
            await refreshImages()
        } catch {
            statusBanner = "Rename failed: \(error.localizedDescription)"
        }
    }

    func recompressImage(_ image: OSImageItem, to format: DMGCompressionFormat) async {
        guard requirePermission(.backupAndImageLibrary, action: "re-compressing OS images") else { return }
        guard !isSyncingImages && !isDeploying else {
            statusBanner = "Cannot re-compress \(image.fileName) while Deploy or Two-Way Sync is running."
            return
        }
        guard !runningMaintenanceKeys.contains(image.id) && !activeRestoreImageFileNames.contains(image.fileName) else {
            statusBanner = "Cannot re-compress \(image.fileName) while a restore or maintenance job is using it."
            return
        }
        var args = ["recompress", "--image", image.fileURL.path, "--format", format.rawValue]
        if dryRunMode {
            args.append("--dry-run")
        }
        await executeEngineJob(
            title: "Re-compress \(image.fileName) -> \(format.rawValue)",
            arguments: args,
            requiresAdmin: false,
            category: .maintenance,
            resourceKey: image.id,
            targetDiskID: nil,
            allowConcurrent: true
        )
        await refreshImages()
        await refreshPreflight()
    }

    // MARK: - Multi-Mac Parallel Target Disk Mode Restore (Mixed-Model & Single Admin Prompt)

    func runParallelTDMRestores(
        assignments: [TDMTargetAssignment],
        options: TDMRestoreOptions = TDMRestoreOptions(),
        preferredJobIDs: [String: UUID] = [:],
        hardwareQCSnapshots: [String: HardwareQCSnapshot] = [:]
    ) async {
        guard requirePermission(.runRestore, action: "running Intel Target Disk Mode restores") else { return }
        let eligible = Self.deduplicating(
            assignments.filter {
                $0.disk.isTDMTargetAllowed && !runningTargetDiskIDs.contains($0.disk.id)
            },
            by: \.disk.id
        )
        guard !eligible.isEmpty else { return }

        let cleanedNotes = options.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        var batchItems: [BatchJobRequest] = []

        for assignment in eligible {
            let disk = assignment.disk
            if let model = assignment.model,
               let resolvedCheck = assignment.overrideImage ?? bestImage(for: model) {
                let compat = ModelImageCompatibilityStatus.evaluate(image: resolvedCheck, model: model)
                if compat.isIncompatible {
                    statusBanner = compat.warningMessage ?? "Blocked incompatible OS image for \(model.modelIdentifier)."
                    continue
                }
            }
            if let model = assignment.model {
                rememberConfirmedTDMModel(
                    model.modelIdentifier,
                    for: disk,
                    serial: assignment.serialOverride ?? disk.detectedSerialHint
                )
            }
            var args = ["tdm", "--disk", disk.deviceNode, "--drive", activeDrivePath, "--yes"]
            if let model = assignment.model {
                args += ["--model", model.modelIdentifier]
            }
            if let overrideImage = assignment.overrideImage {
                args += ["--image", overrideImage.fileURL.path]
            }
            let resolvedImg = assignment.overrideImage ?? assignment.model.flatMap { bestImage(for: $0) }
            if let snapUUID = resolvedImg?.manifest?.sealedSnapshotUUID.trimmingCharacters(in: .whitespacesAndNewlines),
               !snapUUID.isEmpty {
                args += ["--snapshot-uuid", snapUUID]
            }
            let cleanedSerial = (assignment.serialOverride ?? disk.detectedSerialHint ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedSerial.isEmpty {
                args += ["--serial", cleanedSerial]
            }
            if !cleanedNotes.isEmpty {
                args += ["--notes", cleanedNotes]
            }
            if assignment.forceEraseLocked || disk.isFileVaultLocked {
                args.append("--force-erase-locked")
            }
            if options.verifyChecksum {
                args.append("--verify")
            }
            if !options.autoEject {
                args.append("--no-eject")
            }
            if !options.renameToMacintoshHD {
                args.append("--no-rename")
            }
            if dryRunMode {
                args.append("--dry-run")
            }

            let intakeScorecard = tdmDraft.perDiskIntakeScorecards[disk.id]
            var resolvedQCSnapshot = hardwareQCSnapshots[disk.id]
            if let intake = intakeScorecard {
                if var existing = resolvedQCSnapshot {
                    if existing.intakeScorecard == nil {
                        existing.intakeScorecard = intake
                    }
                    resolvedQCSnapshot = existing
                } else {
                    resolvedQCSnapshot = HardwareQCSnapshot(
                        smartStatus: disk.smartStatus,
                        ssdMediaName: disk.mediaName.isEmpty ? nil : disk.mediaName,
                        ssdCapacityBytes: disk.sizeBytes > 0 ? disk.sizeBytes : nil,
                        batteryCycleCount: nil,
                        batteryMaxCapacityPercent: nil,
                        activationLockSummary: intake.activationLockStatus == "Unchecked" ? nil : intake.activationLockStatus,
                        capturedAt: Date(),
                        intakeScorecard: intake
                    )
                }
            }
            let resolvedPortLabel = displayPortLabel(forDiskOrECID: disk.id)
                ?? (!cleanedSerial.isEmpty ? displayPortLabel(forDiskOrECID: cleanedSerial) : nil)

            let modelSuffix = assignment.model.map { " (\($0.modelIdentifier))" } ?? ""
            batchItems.append(
                BatchJobRequest(
                    title: "TDM Restore -> \(disk.deviceIdentifier)\(modelSuffix)",
                    arguments: args,
                    category: .tdmRestore,
                    resourceKey: disk.id,
                    targetDiskID: disk.id,
                    activeImageFileName: resolvedImg?.fileName,
                    estimatedTotalBytes: resolvedImg?.sizeBytes ?? 0,
                    preferredJobID: preferredJobIDs[disk.id],
                    targetModelLabel: assignment.model?.modelIdentifier,
                    targetSerial: cleanedSerial.isEmpty ? nil : cleanedSerial,
                    hardwareQCSnapshot: resolvedQCSnapshot,
                    portLabel: resolvedPortLabel
                )
            )
        }

        await executeEngineBatch(items: batchItems, requiresAdmin: !dryRunMode)
        await refreshDisks()
        await refreshAuditLogs()
    }

    func runTDMRestore(
        targetDisk: ConnectedDiskInfo,
        model: IntelMacModel?,
        overrideImage: OSImageItem?,
        serialOverride: String? = nil,
        notes: String? = nil,
        forceEraseLocked: Bool = false,
        options: TDMRestoreOptions = TDMRestoreOptions(),
        preferredJobID: UUID? = nil,
        hardwareQCSnapshot: HardwareQCSnapshot? = nil
    ) async {
        guard targetDisk.isTDMTargetAllowed else {
            statusBanner = targetDisk.safetyBlockReason ?? "Disk is protected."
            return
        }
        guard !runningTargetDiskIDs.contains(targetDisk.id) else {
            statusBanner = "A restore is already in progress on \(targetDisk.deviceIdentifier)."
            return
        }
        var opts = options
        if let notes, !notes.isEmpty {
            opts.notes = notes
        }
        let assignment = TDMTargetAssignment(
            disk: targetDisk,
            model: model,
            overrideImage: overrideImage,
            serialOverride: serialOverride,
            forceEraseLocked: forceEraseLocked || targetDisk.isFileVaultLocked
        )
        let jobIDMap: [String: UUID] = preferredJobID.map { [targetDisk.id: $0] } ?? [:]
        let qcMap: [String: HardwareQCSnapshot] = hardwareQCSnapshot.map { [targetDisk.id: $0] } ?? [:]
        await runParallelTDMRestores(
            assignments: [assignment],
            options: opts,
            preferredJobIDs: jobIDMap,
            hardwareQCSnapshots: qcMap
        )
    }

    // MARK: - Multi-Volume Parallel ASR Backup Capture (Single Admin Prompt)

    func runBackupCapture(
        sourceVolume: MountedVolumeInfo,
        outputFileName: String,
        format: DMGCompressionFormat,
        cleanOOBEInImage: Bool = false
    ) async {
        guard requirePermission(.backupAndImageLibrary, action: "creating macOS backups") else { return }
        guard !runningBackupVolumeIDs.contains(sourceVolume.id) else {
            statusBanner = "A backup capture is already running for '\(sourceVolume.volumeName)'."
            return
        }
        await runParallelBackupCaptures(
            volumes: [sourceVolume],
            format: format,
            singleCustomFileName: outputFileName,
            cleanOOBEInImage: cleanOOBEInImage
        )
    }

    func runParallelBackupCaptures(
        volumes: [MountedVolumeInfo],
        format: DMGCompressionFormat,
        singleCustomFileName: String? = nil,
        cleanOOBEInImage: Bool = false
    ) async {
        guard requirePermission(.backupAndImageLibrary, action: "creating macOS backups") else { return }
        guard !isSyncingImages && !isDeploying else {
            statusBanner = "Wait for active Deploy or Two-Way Sync operations to finish before starting a backup capture."
            return
        }
        var seenDiskOrVolumeKeys: Set<String> = []
        let eligible = volumes.filter { vol in
            guard vol.isIntelSystemVolume && !runningBackupVolumeIDs.contains(vol.id) else { return false }
            let parentDisk = connectedDisks.first(where: { $0.volumes.contains(where: { $0.id == vol.id }) })
            if let parentDisk, runningTargetDiskIDs.contains(parentDisk.id) {
                return false
            }
            let dedupKey = parentDisk?.id ?? vol.id
            return seenDiskOrVolumeKeys.insert(dedupKey).inserted
        }
        guard !eligible.isEmpty else { return }

        var batchItems: [BatchJobRequest] = []
        var usedFileNames: Set<String> = []
        for vol in eligible {
            let rawName: String
            if eligible.count == 1,
               let custom = singleCustomFileName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !custom.isEmpty {
                rawName = custom
            } else {
                rawName = Self.defaultBackupFileName(for: vol)
            }
            let safeBase = Self.sanitizeFileName(rawName, fallback: "Intel_Backup_\(vol.deviceIdentifier)")
            var sanitized = safeBase.lowercased().hasSuffix(".dmg") ? safeBase : "\(safeBase).dmg"
            if eligible.count > 1 || usedFileNames.contains(sanitized.lowercased()) {
                let stem = String(sanitized.dropLast(4))
                let devSuffix = Self.sanitizeFileName(vol.deviceIdentifier, fallback: "vol")
                if !stem.lowercased().hasSuffix("_\(devSuffix.lowercased())") {
                    sanitized = "\(stem)_\(devSuffix).dmg"
                }
            }
            var dedupIndex = 2
            while usedFileNames.contains(sanitized.lowercased()) {
                let stem = String(sanitized.dropLast(4))
                sanitized = "\(stem)_\(dedupIndex).dmg"
                dedupIndex += 1
            }
            usedFileNames.insert(sanitized.lowercased())

            let outPath = URL(fileURLWithPath: activeDrivePath)
                .appendingPathComponent("imgs", isDirectory: true)
                .appendingPathComponent(sanitized).path

            var args = [
                "backup",
                "--drive", activeDrivePath,
                "--source", vol.mountPoint,
                "--out", outPath,
                "--format", format.rawValue,
                "--yes"
            ]
            if cleanOOBEInImage {
                args.append("--clean-oobe")
            }
            if dryRunMode {
                args.append("--dry-run")
            }

            let parentDiskID = connectedDisks.first(where: { $0.volumes.contains(where: { $0.id == vol.id }) })?.id
            batchItems.append(
                BatchJobRequest(
                    title: "ASR Backup -> \(sanitized)",
                    arguments: args,
                    category: .backup,
                    resourceKey: vol.id,
                    targetDiskID: parentDiskID,
                    estimatedTotalBytes: vol.usedBytes
                )
            )
        }

        await executeEngineBatch(items: batchItems, requiresAdmin: !dryRunMode)
        await refreshImages()
        await refreshAuditLogs()
        await refreshPreflight()
    }

    static func defaultBackupFileName(for vol: MountedVolumeInfo) -> String {
        let ver = vol.detectedOSVersion ?? "Unknown"
        let major = ver.split(separator: ".").first.map(String.init) ?? "macOS"
        let cleanVol = vol.volumeName
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        return "Intel_macOS_\(major)_\(ver)_\(cleanVol.isEmpty ? vol.deviceIdentifier : cleanVol).dmg"
    }

    static func sanitizeFileName(_ raw: String, fallback: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        while cleaned.contains("..") {
            cleaned = cleaned.replacingOccurrences(of: "..", with: "_")
        }
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : cleaned
    }

    private nonisolated static func normalizedFilePath(_ rawPath: String) -> String {
        URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private nonisolated static func isPath(_ candidate: String, sameOrParentOf protectedPath: String) -> Bool {
        let lhs = candidate.lowercased()
        let rhs = protectedPath.lowercased()
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        return lhs == rhs || rhs.hasPrefix(lhs + "/")
    }

    private nonisolated static func deduplicating<T, ID: Hashable>(_ items: [T], by keyPath: KeyPath<T, ID>) -> [T] {
        var seen: Set<ID> = []
        return items.filter { seen.insert($0[keyPath: keyPath]).inserted }
    }

    func resetVolumeOOBE(volume: MountedVolumeInfo) async {
        guard requirePermission(.clearDataSysprep, action: "resetting macOS OOBE on a volume") else { return }
        let resolvedMount = Self.normalizedFilePath(volume.mountPoint)
        let protectedRoots = [activeDrivePath, externalDrivePath]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { Self.normalizedFilePath($0) }
        guard resolvedMount != "/",
              !resolvedMount.lowercased().hasPrefix("/system"),
              !protectedRoots.contains(where: { Self.isPath(resolvedMount, sameOrParentOf: $0) }) else {
            statusBanner = "Refusing to reset OOBE on Host Mac root volume or protected imaging drive."
            return
        }
        guard let parentDisk = connectedDisks.first(where: { disk in
            disk.volumes.contains(where: {
                $0.id == volume.id || Self.normalizedFilePath($0.mountPoint).caseInsensitiveCompare(resolvedMount) == .orderedSame
            })
        }) else {
            statusBanner = "Refusing to reset OOBE: could not verify parent external disk for '\(volume.volumeName)'."
            return
        }
        guard parentDisk.isTDMTargetAllowed else {
            statusBanner = parentDisk.safetyBlockReason ?? "Refusing to reset OOBE on a protected internal or imaging disk."
            return
        }
        guard !runningTargetDiskIDs.contains(parentDisk.id) else {
            statusBanner = "Disk \(parentDisk.deviceIdentifier) already has an active operation running."
            return
        }
        guard !runningMaintenanceKeys.contains(volume.id) else {
            statusBanner = "An OOBE reset is already running on '\(volume.volumeName)'."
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
            category: .maintenance,
            resourceKey: volume.id,
            targetDiskID: parentDisk.id,
            allowConcurrent: true
        )
        await refreshDisks()
    }

    func runTargetDiskSysprep(
        disks: [ConnectedDiskInfo],
        autoEject: Bool = true
    ) async {
        guard requirePermission(.clearDataSysprep, action: "running Clean Data / Sysprep") else { return }
        let eligible = Self.deduplicating(
            disks.filter { $0.isTDMTargetAllowed && !runningTargetDiskIDs.contains($0.id) },
            by: \.id
        )
        guard !eligible.isEmpty else {
            statusBanner = "Select at least one eligible restored target disk before running Clean Sysprep."
            return
        }

        var batchItems: [BatchJobRequest] = []
        for disk in eligible {
            var args = [
                "sysprep-target",
                "--disk", disk.deviceNode,
                "--drive", activeDrivePath,
                "--yes"
            ]
            if !autoEject {
                args.append("--no-eject")
            }
            if dryRunMode {
                args.append("--dry-run")
            }
            batchItems.append(
                BatchJobRequest(
                    title: "Clean Sysprep (Hello Screen) -> \(disk.deviceIdentifier)",
                    arguments: args,
                    category: .tdmRestore,
                    resourceKey: disk.id,
                    targetDiskID: disk.id
                )
            )
        }

        await executeEngineBatch(items: batchItems, requiresAdmin: !dryRunMode)
        await refreshDisks()
    }

    /// Non-destructive offline local user provisioning on one or more unlocked Target Disk Mode drives.
    /// Computes an Apple-native PBKDF2-SHA512 ShadowHashData payload in memory (never passing plaintext
    /// passwords on the command line or writing them to logs) and applies it via `macdeploy.sh add-user`.
    func runTargetDiskAddUser(
        disks: [ConnectedDiskInfo],
        config: TargetUserProvisioningConfig
    ) async {
        guard requirePermission(.clearDataSysprep, action: "provisioning local users on TDM disks") else { return }
        if let validationError = OfflineUserHashGenerator.validate(config: config) {
            statusBanner = validationError
            return
        }

        let eligible = Self.deduplicating(
            disks.filter {
                $0.isTDMTargetAllowed && !$0.isFileVaultLocked && !runningTargetDiskIDs.contains($0.id)
            },
            by: \.id
        )
        guard !eligible.isEmpty else {
            statusBanner = "Select at least one unlocked Target Disk Mode drive before adding a local user."
            return
        }

        // Synchronously reserve target disk IDs before awaiting off-actor PBKDF2 hash generation (H-11).
        var reservedDiskIDs = Set(eligible.map(\.id))
        pendingReservedDiskIDs.formUnion(reservedDiskIDs)
        defer {
            if !reservedDiskIDs.isEmpty {
                pendingReservedDiskIDs.subtract(reservedDiskIDs)
            }
        }

        let username = config.normalizedUsername
        let fullName = config.normalizedFullName
        let password = config.password
        let isDryRun = dryRunMode

        var tempPayloadURLs: [URL] = []
        defer {
            for url in tempPayloadURLs {
                try? FileManager.default.removeItem(at: url)
            }
        }

        var batchItems: [BatchJobRequest] = []
        for disk in eligible {
            var args = [
                "add-user",
                "--disk", disk.deviceNode,
                "--drive", activeDrivePath,
                "--username", username,
                "--full-name", fullName,
                "--on-exists", config.conflictPolicy.rawValue,
                config.isAdmin ? "--admin" : "--standard",
                config.skipSetupAssistant ? "--skip-oobe" : "--keep-oobe",
                "--yes"
            ]

            if config.hideFromLoginWindow {
                args.append("--hide")
            }
            if !config.autoEject {
                args.append("--no-eject")
            }

            if isDryRun {
                args.append("--dry-run")
            } else {
                do {
                    // Generate an independent cryptographic salt & PBKDF2-SHA512 payload per target disk off the main actor.
                    let payloadURL = try await Task.detached(priority: .userInitiated) {
                        try OfflineUserHashGenerator.writeTemporaryShadowHashPayload(password: password)
                    }.value
                    tempPayloadURLs.append(payloadURL)
                    args.append(contentsOf: ["--hash-plist", payloadURL.path])
                } catch {
                    statusBanner = "Failed to prepare secure password hash: \(error.localizedDescription)"
                    return
                }
            }

            let roleTag = config.isAdmin ? "Admin" : "User"
            batchItems.append(
                BatchJobRequest(
                    title: "Add Local \(roleTag) ('\(username)') -> \(disk.deviceIdentifier)",
                    arguments: args,
                    category: .tdmRestore,
                    resourceKey: disk.id,
                    targetDiskID: disk.id
                )
            )
        }

        await executeEngineBatch(items: batchItems, requiresAdmin: !isDryRun)
        pendingReservedDiskIDs.subtract(reservedDiskIDs)
        reservedDiskIDs.removeAll()
        await refreshDisks()
        await refreshAuditLogs()
    }

    // MARK: - Multi-Version Parallel Official Apple macOS Downloader (Single Admin Prompt)

    func downloadAndBuildOfficialDMG(installer: OfficialInstallerItem, format: DMGCompressionFormat) async {
        guard requirePermission(.backupAndImageLibrary, action: "packaging official macOS DMGs") else { return }
        guard !runningDownloadInstallerIDs.contains(installer.id) else {
            statusBanner = "macOS \(installer.version) is already downloading/packaging."
            return
        }
        await runParallelOfficialDownloads(installers: [installer], format: format)
    }

    func runParallelOfficialDownloads(
        installers: [OfficialInstallerItem],
        format: DMGCompressionFormat
    ) async {
        guard requirePermission(.backupAndImageLibrary, action: "packaging official macOS DMGs") else { return }
        guard !isSyncingImages && !isDeploying else {
            statusBanner = "Wait for active Deploy or Two-Way Sync operations to finish before downloading macOS installers."
            return
        }
        let eligible = Self.deduplicating(
            installers.filter { !runningDownloadInstallerIDs.contains($0.id) },
            by: \.id
        )
        guard !eligible.isEmpty else { return }

        let outDir = URL(fileURLWithPath: activeDrivePath).appendingPathComponent("imgs").path
        var batchItems: [BatchJobRequest] = []

        for item in eligible {
            var args: [String]
            if let localPath = item.localAppPath, item.isInstalledLocally {
                args = ["package-installer", "--app", localPath, "--out-dir", outDir, "--format", format.rawValue]
            } else {
                args = ["download", "--version", item.version, "--out-dir", outDir, "--format", format.rawValue]
            }
            if dryRunMode {
                args.append("--dry-run")
            }

            batchItems.append(
                BatchJobRequest(
                    title: "macOS \(item.version) (\(item.osName)) -> DMG",
                    arguments: args,
                    category: .download,
                    resourceKey: item.id,
                    targetDiskID: nil
                )
            )
        }

        await executeEngineBatch(items: batchItems, requiresAdmin: !dryRunMode)
        await refreshImages()
        await refreshOfficialInstallers()
        await refreshPreflight()
    }

    func flashInstallerToUSB(
        installer: OfficialInstallerItem,
        targetDisk: ConnectedDiskInfo,
        volumeName: String? = nil
    ) async {
        guard requirePermission(.backupAndImageLibrary, action: "flashing bootable USB installers") else { return }
        guard targetDisk.isTDMTargetAllowed else {
            statusBanner = targetDisk.safetyBlockReason ?? "Selected disk is protected."
            return
        }
        guard !runningTargetDiskIDs.contains(targetDisk.id) else {
            statusBanner = "Disk \(targetDisk.deviceIdentifier) already has an active job."
            return
        }
        guard let localAppPath = installer.localAppPath, installer.isInstalledLocally else {
            statusBanner = "Download '\(installer.title)' to /Applications first before flashing to external drive."
            return
        }

        var args = [
            "create-usb",
            "--installer", localAppPath,
            "--disk", targetDisk.deviceNode,
            "--drive", activeDrivePath,
            "--yes"
        ]
        if let cleanedVol = volumeName?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanedVol.isEmpty {
            args += ["--volume-name", cleanedVol]
        }
        if dryRunMode {
            args.append("--dry-run")
        }

        await executeEngineJob(
            title: "Bootable External Drive -> \(targetDisk.deviceIdentifier)",
            arguments: args,
            requiresAdmin: !dryRunMode,
            category: .tdmRestore,
            resourceKey: targetDisk.id,
            targetDiskID: targetDisk.id,
            allowConcurrent: true
        )
        await refreshDisks()
    }

    func generateMissingManifests() async {
        guard requirePermission(.backupAndImageLibrary, action: "generating image manifests") else { return }
        guard !isSyncingImages && !isDeploying else {
            statusBanner = "Wait for active Deploy or Two-Way Sync operations to finish before generating manifests."
            return
        }
        guard !runningMaintenanceKeys.contains("verify-all") else {
            statusBanner = "Manifest generation is already running."
            return
        }
        await executeEngineJob(
            title: "Generate Legacy Image Manifests",
            arguments: ["verify", "--drive", activeDrivePath, "--all", "--generate-manifests"],
            requiresAdmin: false,
            category: .maintenance,
            resourceKey: "verify-all",
            targetDiskID: nil,
            allowConcurrent: true
        )
        await refreshImages()
    }

    func verifyImageSHA256(_ image: OSImageItem) async {
        guard verifyingImageID == nil && !isVerifyingAllImages else { return }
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
            if let expected = image.manifest?.sha256,
               !expected.isEmpty,
               expected.caseInsensitiveCompare("not-computed") != .orderedSame {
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

    func verifyAllImagesSHA256() async {
        guard verifyingImageID == nil && !isVerifyingAllImages && !images.isEmpty else { return }
        isVerifyingAllImages = true
        verificationResultText = nil
        sleepManager.beginActivity(reason: "\(AppMetadata.appName): Batch SHA-256 Image Verification")
        isPreventingSleep = sleepManager.isPreventingSleep
        defer {
            isVerifyingAllImages = false
            verifyingImageID = nil
            verifyAllProgressText = nil
            sleepManager.endActivity()
            isPreventingSleep = sleepManager.isPreventingSleep
        }

        let snapshot = images
        var passed = 0
        var mismatched: [String] = []
        var unindexed = 0
        var failedRead: [String] = []

        for (index, img) in snapshot.enumerated() {
            verifyingImageID = img.id
            verificationProgress = 0
            verifyAllProgressText = "Verifying \(index + 1)/\(snapshot.count): \(img.fileName)…"

            do {
                let hash = try await libraryService.computeSHA256(for: img.fileURL) { [weak self] pct in
                    guard let self else { return }
                    Task { @MainActor in
                        self.verificationProgress = pct
                    }
                }
                if let expected = img.manifest?.sha256,
                   !expected.isEmpty,
                   expected.caseInsensitiveCompare("not-computed") != .orderedSame {
                    if expected.caseInsensitiveCompare(hash) == .orderedSame {
                        passed += 1
                    } else {
                        mismatched.append(img.fileName)
                    }
                } else {
                    unindexed += 1
                }
            } catch {
                failedRead.append(img.fileName)
            }
        }

        if !mismatched.isEmpty {
            verificationResultText = "CHECKSUM MISMATCH in \(mismatched.count) image(s): \(mismatched.joined(separator: ", ")). (\(passed) verified OK, \(unindexed) without manifest.)"
        } else if !failedRead.isEmpty {
            verificationResultText = "Batch verification error on \(failedRead.joined(separator: ", ")). (\(passed) verified OK, \(unindexed) without manifest.)"
        } else {
            verificationResultText = "Batch SHA-256 Complete: \(passed) verified OK, 0 mismatches\(unindexed > 0 ? ", \(unindexed) legacy image(s) without manifest" : "")."
        }
    }

    func importDroppedDMGs(_ urls: [URL]) async {
        guard requirePermission(.backupAndImageLibrary, action: "importing OS images") else { return }
        guard !isSyncingImages && !isDeploying else {
            statusBanner = "Wait for active Deploy or Two-Way Sync operations to finish before importing DMG images."
            return
        }
        let dmgURLs = urls.filter { $0.pathExtension.lowercased() == "dmg" }
        guard !dmgURLs.isEmpty else { return }
        sleepManager.beginActivity(reason: "\(AppMetadata.appName): Importing \(dmgURLs.count) DMG Image(s)")
        isPreventingSleep = sleepManager.isPreventingSleep
        defer {
            sleepManager.endActivity()
            isPreventingSleep = sleepManager.isPreventingSleep
        }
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
        guard requirePermission(.deploySyncAndMasterDrive, action: "deploying to the imaging drive") else { return }
        guard !isDeploying && !isSyncingImages else { return }
        guard !hasRunningLibraryWriterJob else {
            statusBanner = "Wait for active backup or download jobs to finish before deploying to \(activeDrivePath)."
            return
        }
        isDeploying = true
        defer { isDeploying = false }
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
        guard requirePermission(.liveConsole, action: "running CLI diagnostics") else { return }
        await executeEngineJob(
            title: "Hardware & Catalog Diagnostics",
            arguments: ["info", "--drive", activeDrivePath],
            requiresAdmin: false,
            category: .maintenance,
            resourceKey: "info-self-test",
            targetDiskID: nil,
            allowConcurrent: true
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
        guard let idx = jobs.firstIndex(where: { $0.id == id }), jobs[idx].isRunning else { return }
        if !bypassAuthChecksForUnitTests {
            guard auth.isAuthenticated else {
                statusBanner = "Sign in before cancelling running jobs."
                return
            }
            if !auth.isAdmin {
                let currentUser = auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                let jobOwner = jobs[idx].ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                let ownsJob = !currentUser.isEmpty && jobOwner.caseInsensitiveCompare(currentUser) == .orderedSame
                if jobs[idx].ownerRole != .standard || !ownsJob {
                    statusBanner = "You can only cancel jobs started under your own account. Ask an Administrator to cancel other users' jobs."
                    return
                }
            }
        }
        guard !cancellingJobIDs.contains(id) else { return }
        cancellingJobIDs.insert(id)
        jobs[idx].currentStep = "Cancelling..."
        appendConsoleLine("[CANCELLING] Stopping process...", toJobIndex: idx)
        syncSelectedJobMirror()
        await executor.cancelJob(id: id)
    }

    func cancelActiveJob() async {
        if let id = selectedJobID {
            await cancelJob(id: id)
        } else {
            await cancelAllJobs()
        }
    }

    func cancelAllJobs() async {
        if !bypassAuthChecksForUnitTests && !auth.isAuthenticated {
            statusBanner = "Sign in before cancelling running jobs."
            return
        }
        let isRestrictedStandard = !bypassAuthChecksForUnitTests && !auth.isAdmin
        let currentUser = auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let runningPermitted = jobs.filter { job in
            guard job.isRunning else { return false }
            if isRestrictedStandard {
                let jobOwner = job.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                return job.ownerRole == .standard
                    && !currentUser.isEmpty
                    && jobOwner.caseInsensitiveCompare(currentUser) == .orderedSame
            }
            return true
        }
        let runningIDs = runningPermitted.map(\.id)
        guard !runningIDs.isEmpty else {
            if isRestrictedStandard && hasRunningJob {
                statusBanner = "You can only cancel jobs started under your own account."
            }
            return
        }
        for id in runningIDs {
            cancellingJobIDs.insert(id)
            if let idx = jobs.firstIndex(where: { $0.id == id }) {
                jobs[idx].currentStep = "Cancelling..."
                appendConsoleLine("[CANCELLING] Stopping process...", toJobIndex: idx)
            }
        }
        syncSelectedJobMirror()
        for id in runningIDs {
            await executor.cancelJob(id: id)
        }
    }

    func pickDriveFolder() {
        guard requirePermission(.deploySyncAndMasterDrive, action: "changing the imaging drive") else { return }
        guard !hasAnyActiveOperation else {
            statusBanner = "Wait for all active operations to finish before changing the imaging drive."
            return
        }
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
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    func exportAuditCSV(entries: [AuditLogEntry]? = nil) {
        guard requirePermission(.auditHistory, action: "exporting audit history CSV") else { return }
        let list = entries ?? auditEntries
        guard !list.isEmpty else { return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "yes_restore_audit_history.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        let csv = AuditAndSyncService.formatAuditCSV(entries: list)
        do {
            try csv.write(to: dest, atomically: true, encoding: .utf8)
            statusBanner = "Exported \(list.count) audit record(s) to \(dest.lastPathComponent)."
        } catch {
            statusBanner = "Failed to export CSV: \(error.localizedDescription)"
        }
    }

    func exportQCPDF(for entry: AuditLogEntry) {
        guard requireAuditOrOwnShiftReprint(for: entry, action: "exporting PDF QC Certificates") else { return }
        guard let pdfData = QCPDFReportGenerator.generatePDFData(for: entry) else {
            statusBanner = "Unable to generate PDF QC Certificate."
            return
        }
        let safeSerial = Self.sanitizeFileName(entry.serial, fallback: "UNKNOWN")
        let safeModel = Self.sanitizeFileName(entry.modelID.replacingOccurrences(of: ",", with: "_"), fallback: "Mac")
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

    func exportBatchQCPDFs(entries: [AuditLogEntry]) {
        guard requirePermission(.auditHistory, action: "batch-exporting PDF QC Certificates") else { return }
        guard !entries.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export \(entries.count) QC PDFs Here"
        guard panel.runModal() == .OK, let destDir = panel.url else { return }

        var exported = 0
        for (idx, entry) in entries.enumerated() {
            guard let pdfData = QCPDFReportGenerator.generatePDFData(for: entry) else { continue }
            let safeSerial = Self.sanitizeFileName(entry.serial, fallback: "UNKNOWN")
            let safeModel = Self.sanitizeFileName(entry.modelID.replacingOccurrences(of: ",", with: "_"), fallback: "Mac")
            let fileName = String(format: "QC_%03d_%@_%@.pdf", idx + 1, safeSerial, safeModel)
            let destFile = destDir.appendingPathComponent(fileName)
            if (try? pdfData.write(to: destFile, options: .atomic)) != nil {
                exported += 1
            }
        }

        statusBanner = "Exported \(exported) of \(entries.count) PDF QC Certificate(s) to \(destDir.lastPathComponent)."
        NSWorkspace.shared.open(destDir)
    }

    func printThermalQCLabel(for entry: AuditLogEntry) {
        guard requireAuditOrOwnShiftReprint(for: entry, action: "printing thermal QC QR labels") else { return }
        let preferredPrinter = completionWebhookConfig.preferredThermalPrinterName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if QCLabelGenerator.printThermalLabel(for: entry, preferredPrinterName: preferredPrinter) {
            let printerNote = preferredPrinter.isEmpty ? "" : " on \(preferredPrinter)"
            statusBanner = "Opened Print dialog for 2.25\" × 1.25\" thermal QC QR label (\(entry.serial))\(printerNote)."
        } else {
            statusBanner = preferredPrinter.isEmpty
                ? "Unable to prepare thermal QC label for printing."
                : "Unable to print thermal QC label on '\(preferredPrinter)'. Verify the printer in Settings."
        }
    }

    func exportThermalQCLabelPDF(for entry: AuditLogEntry) {
        guard requireAuditOrOwnShiftReprint(for: entry, action: "exporting thermal QC QR label PDFs") else { return }
        guard let pdfData = QCLabelGenerator.generateThermalLabelPDFData(for: entry) else {
            statusBanner = "Unable to generate thermal QC QR sticker PDF."
            return
        }
        let safeSerial = Self.sanitizeFileName(entry.serial, fallback: "UNKNOWN")
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "QC_Label_\(safeSerial).pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        do {
            try pdfData.write(to: dest, options: .atomic)
            statusBanner = "Saved thermal QC QR sticker PDF to \(dest.lastPathComponent)."
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            statusBanner = "Failed to save thermal QC sticker PDF: \(error.localizedDescription)"
        }
    }

    // MARK: - Multi-Mac Completion Ready-to-Unplug Banner & Barcode Scanner

    func recordCompletedDevice(
        deviceLabel: String,
        modeLabel: String,
        detail: String,
        succeeded: Bool,
        portLabel: String? = nil
    ) {
        let trimmedPort = portLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effectiveLabel: String
        if !trimmedPort.isEmpty && !deviceLabel.localizedCaseInsensitiveContains(trimmedPort) {
            effectiveLabel = "\(trimmedPort) — \(deviceLabel)"
        } else {
            effectiveLabel = deviceLabel
        }
        let item = CompletedDeviceBannerItem(
            deviceLabel: effectiveLabel,
            modeLabel: modeLabel,
            detail: detail,
            succeeded: succeeded
        )
        completedReadyToUnplug.insert(item, at: 0)
        if completedReadyToUnplug.count > 12 {
            completedReadyToUnplug = Array(completedReadyToUnplug.prefix(12))
        }
        BenchCompletionAlertService.shared.announceCompletion(
            deviceLabel: effectiveLabel,
            modeLabel: modeLabel,
            succeeded: succeeded
        )
    }

    func dismissCompletedDevice(id: UUID) {
        completedReadyToUnplug.removeAll { $0.id == id }
    }

    func clearAllCompletedDevices() {
        completedReadyToUnplug.removeAll()
    }

    @discardableResult
    func applyScannedSerial(_ raw: String, targetSection: AppSection? = nil) -> String {
        let normalized = SerialBarcodeNormalizer.normalize(raw)
        guard !normalized.isEmpty else { return "" }
        lastScannedBarcodeSerial = normalized
        pendingBarcodeDispatch = BarcodeDispatchToken(
            serial: normalized,
            targetSection: targetSection
        )
        if let targetSection, (!auth.isAuthenticated || auth.canAccess(targetSection)) {
            selectedSection = targetSection
        }
        let destinationName = (targetSection ?? selectedSection).rawValue
        statusBanner = "Scanned Serial: \(normalized) — ready for \(destinationName)."
        return normalized
    }

    func consumePendingBarcode(for section: AppSection) -> String? {
        guard let token = pendingBarcodeDispatch else { return nil }
        if let target = token.targetSection, target != section {
            return nil
        }
        pendingBarcodeDispatch = nil
        return token.serial
    }

    // MARK: - Completion Webhook Persistence, Testing & Dispatch (v3.0.0)

    private static let completionWebhookDefaultsKey = "YesRestoreBackup.CompletionWebhookConfig"
    private nonisolated static let completionWebhookKeychainService = "com.muzammal.yes-restore-backup.webhook"
    private nonisolated static let completionWebhookKeychainAccount = "completion-webhook-bearer-token"

    private nonisolated static func loadKeychainWebhookToken() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: completionWebhookKeychainService,
            kSecAttrAccount as String: completionWebhookKeychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, let token = String(data: data, encoding: .utf8) {
            return token
        }
        return ""
    }

    private nonisolated static func saveKeychainWebhookToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: completionWebhookKeychainService,
            kSecAttrAccount as String: completionWebhookKeychainAccount
        ]
        if trimmed.isEmpty {
            SecItemDelete(baseQuery as CFDictionary)
            return
        }
        let data = Data(trimmed.utf8)
        let status = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    private static func loadPersistedWebhookConfig(isUnitTest: Bool) -> CompletionWebhookConfig {
        guard let data = UserDefaults.standard.data(forKey: completionWebhookDefaultsKey),
              var decoded = try? JSONDecoder().decode(CompletionWebhookConfig.self, from: data) else {
            return .default
        }
        if !isUnitTest {
            let legacyToken = decoded.authBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
            let keychainToken = loadKeychainWebhookToken()
            if !keychainToken.isEmpty {
                decoded.authBearerToken = keychainToken
            } else if !legacyToken.isEmpty {
                saveKeychainWebhookToken(legacyToken)
                decoded.authBearerToken = legacyToken
                var scrubbed = decoded
                scrubbed.authBearerToken = ""
                if let scrubbedData = try? JSONEncoder().encode(scrubbed) {
                    UserDefaults.standard.set(scrubbedData, forKey: completionWebhookDefaultsKey)
                }
            }
        }
        return decoded
    }

    func saveCompletionWebhookConfig(_ config: CompletionWebhookConfig) {
        guard requirePermission(.settingsAndBenchConfig, action: "configuring completion webhooks") else { return }
        var normalized = config
        normalized.endpointURL = config.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.authBearerToken = config.authBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.preferredThermalPrinterName = config.preferredThermalPrinterName.trimmingCharacters(in: .whitespacesAndNewlines)
        completionWebhookConfig = normalized

        let isUnitTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isUnitTest {
            Self.saveKeychainWebhookToken(normalized.authBearerToken)
        }

        // Persist non-secret webhook preferences in UserDefaults; bearer token stays in Keychain.
        var nonSecret = normalized
        nonSecret.authBearerToken = ""
        if let data = try? JSONEncoder().encode(nonSecret) {
            UserDefaults.standard.set(data, forKey: Self.completionWebhookDefaultsKey)
        }

        if normalized.isEnabled && !normalized.hasValidHTTPSURL {
            lastWebhookStatus = "Saved — enter a valid https:// webhook URL to enable delivery."
        } else if normalized.isEnabled {
            lastWebhookStatus = "Completion webhook saved and armed."
        } else {
            lastWebhookStatus = "Completion webhook settings saved (disabled)."
        }
        statusBanner = lastWebhookStatus
    }

    func testCompletionWebhook() async {
        guard requirePermission(.settingsAndBenchConfig, action: "testing completion webhooks") else { return }
        guard completionWebhookConfig.hasValidHTTPSURL else {
            lastWebhookStatus = "Enter a valid https:// (or localhost) webhook URL first."
            statusBanner = lastWebhookStatus
            return
        }
        lastWebhookStatus = "Sending test completion webhook..."
        let sampleEntry = AuditLogEntry(
            id: UUID(),
            timestamp: ISO8601DateFormatter().string(from: Date()),
            mode: "WEBHOOK_TEST",
            serial: "TEST00000001",
            modelID: HostMachineProtection.hostModelIdentifier.isEmpty ? "MacBookPro16,1" : HostMachineProtection.hostModelIdentifier,
            modelName: "Yes Restore & Backup Webhook Test",
            cpu: "Bench Host",
            ramGB: "16",
            ssd: "Internal SSD",
            smart: "Verified",
            batteryCycles: "0",
            image: "Test_Image.dmg",
            osLabel: "macOS Sequoia",
            durationSeconds: 1,
            status: "SUCCESS",
            notes: "Webhook connectivity check | Operator=\(auth.currentUsername.isEmpty ? "admin" : auth.currentUsername)"
        )
        let hostMac = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let payload = CompletionWebhookService.buildPayload(from: sampleEntry, hostMac: hostMac, hardwareQC: nil)
        let result = await CompletionWebhookService.send(payload: payload, config: completionWebhookConfig)
        lastWebhookStatus = result.message
        statusBanner = result.message
    }

    private func handleRecordedAuditCSVRow(
        _ csvRow: String,
        operatorUsername: String?,
        hardwareQC: HardwareQCSnapshot?
    ) {
        let stampedRow = AuditAndSyncService.stampOperator(operatorUsername, intoCSVRow: csvRow)
        let syntheticCSV = AuditAndSyncService.auditCSVHeader + "\n" + stampedRow + "\n"
        guard let entry = AuditAndSyncService.parseAuditCSV(syntheticCSV).first else { return }

        let config = completionWebhookConfig
        if config.isEnabled && config.hasValidHTTPSURL {
            let hostMac = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
            let effectiveQC = config.includeHardwareQC ? hardwareQC : nil
            let payload = CompletionWebhookService.buildPayload(from: entry, hostMac: hostMac, hardwareQC: effectiveQC)
            let drive = activeDrivePath
            Task { [weak self] in
                let result = await CompletionWebhookService.send(
                    payload: payload,
                    config: config
                )
                if !result.success {
                    let outboxItem = WebhookOutboxItem(
                        payload: payload,
                        endpointURL: config.endpointURL,
                        createdAt: Date(),
                        attemptCount: 1,
                        lastError: result.message
                    )
                    let updatedOutbox = await Task.detached(priority: .utility) { () -> [WebhookOutboxItem] in
                        AuditAndSyncService.enqueueWebhookOutboxItem(outboxItem, drivePath: drive)
                        return AuditAndSyncService.loadWebhookOutbox(drivePath: drive)
                    }.value
                    await MainActor.run {
                        self?.pendingWebhookOutbox = updatedOutbox
                        self?.lastWebhookStatus = "\(result.message) — Queued in offline outbox (\(updatedOutbox.count) pending)."
                    }
                } else {
                    await MainActor.run {
                        self?.lastWebhookStatus = result.message
                    }
                }
            }
        }

        // F1: Auto-Print QR only when authenticated AND a dedicated thermal printer is configured (never pop modal dialog over LoginGateView)
        let preferredPrinter = config.preferredThermalPrinterName.trimmingCharacters(in: .whitespacesAndNewlines)
        if auth.isAuthenticated,
           config.autoPrintQRStickerOnSuccess,
           !preferredPrinter.isEmpty,
           entry.isSuccess,
           !entry.mode.lowercased().contains("backup"),
           ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            _ = QCLabelGenerator.printThermalLabel(
                for: entry,
                preferredPrinterName: preferredPrinter,
                silent: true
            )
        }
    }

    // MARK: - F1 Standard User "My Shift Today", F2 ECID↔Serial Pairing, F3 Bench Port Labels, F4 Webhook Outbox, F6 Golden Image Coverage (v3.1.0)

    /// Audit entries completed today strictly by the currently signed-in technician.
    var myShiftTodayAuditEntries: [AuditLogEntry] {
        let currentUser = auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentUser.isEmpty else { return [] }
        let calendar = Calendar.current
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        let todayPrefix = df.string(from: Date())
        return auditEntries.filter { entry in
            guard let op = entry.parsedOperator,
                  op.caseInsensitiveCompare(currentUser) == .orderedSame else {
                return false
            }
            if let date = entry.parsedDate {
                return calendar.isDateInToday(date)
            }
            return entry.timestamp.hasPrefix(todayPrefix)
        }
    }

    func refreshECIDSerialMappings() async {
        let drive = activeDrivePath
        let loaded = await Task.detached(priority: .utility) {
            AuditAndSyncService.loadECIDSerialMappings(drivePath: drive)
        }.value
        ecidSerialMappings = loaded
    }

    func pairSerial(
        _ rawSerial: String,
        toECID ecid: String,
        modelID: String = "",
        modelName: String = ""
    ) {
        let normalizedSerial = SerialBarcodeNormalizer.normalize(rawSerial)
        var strippedECID = ecid.trimmingCharacters(in: .whitespacesAndNewlines)
        if strippedECID.lowercased().hasPrefix("ecid-") || strippedECID.lowercased().hasPrefix("ecid:") {
            strippedECID = String(strippedECID.dropFirst(5))
        }
        let normalizedECID = IntelT2DFUService.normalizeECID(strippedECID)
        guard !normalizedSerial.isEmpty, !normalizedECID.isEmpty else { return }

        let mapping = ECIDSerialMapping(
            ecid: normalizedECID,
            serial: normalizedSerial,
            modelID: modelID,
            modelName: modelName,
            updatedAt: Date()
        )
        let persisted = AuditAndSyncService.saveECIDSerialMapping(mapping, drivePath: activeDrivePath)
        if !persisted.isEmpty {
            ecidSerialMappings = persisted
        } else {
            ecidSerialMappings[normalizedECID] = mapping
        }
    }

    func serialForECID(_ ecid: String) -> String? {
        var stripped = ecid.trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.lowercased().hasPrefix("ecid-") || stripped.lowercased().hasPrefix("ecid:") {
            stripped = String(stripped.dropFirst(5))
        }
        let normalized = IntelT2DFUService.normalizeECID(stripped)
        if let hit = ecidSerialMappings[normalized]?.serial, !hit.isEmpty {
            return hit
        }
        if let direct = ecidSerialMappings[ecid]?.serial, !direct.isEmpty {
            return direct
        }
        return nil
    }

    var twoStageRefurbTickets: [TwoStageRefurbTicket] {
        AuditAndSyncService.buildTwoStageRefurbTickets(from: auditEntries, mappings: ecidSerialMappings)
    }

    func setBenchPortLabel(_ label: String, forPortKey key: String) {
        guard requirePermission(.settingsAndBenchConfig, action: "editing bench port labels") else { return }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLabel.isEmpty {
            benchPortLabels.removeValue(forKey: trimmedKey)
        } else {
            benchPortLabels[trimmedKey] = trimmedLabel
        }
        AuditAndSyncService.saveBenchPortLabels(benchPortLabels)
    }

    func displayPortLabel(forDiskOrECID key: String) -> String? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        func nonEmpty(_ val: String?) -> String? {
            guard let v = val?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            return v
        }

        if let direct = nonEmpty(benchPortLabels[trimmed]) {
            return direct
        }
        let normECID = IntelT2DFUService.normalizeECID(trimmed)
        if !normECID.isEmpty, let byNormECID = nonEmpty(benchPortLabels[normECID]) {
            return byNormECID
        }
        if let locID = detectedPortLocationByDeviceKey[trimmed], let byLoc = nonEmpty(benchPortLabels[locID]) {
            return byLoc
        }
        if !normECID.isEmpty, let locID = detectedPortLocationByDeviceKey[normECID], let byLoc = nonEmpty(benchPortLabels[locID]) {
            return byLoc
        }
        if let t2Dev = intelT2DFU.devices.first(where: {
            $0.ecid == trimmed || IntelT2DFUService.normalizeECID($0.ecid) == normECID
        }), !t2Dev.locationID.isEmpty, let byLoc = nonEmpty(benchPortLabels[t2Dev.locationID]) {
            return byLoc
        }
        if let mDev = appleSilicon.devices.first(where: {
            $0.ecid == trimmed || IntelT2DFUService.normalizeECID($0.ecid) == normECID
        }), !mDev.locationID.isEmpty, let byLoc = nonEmpty(benchPortLabels[mDev.locationID]) {
            return byLoc
        }
        if let disk = connectedDisks.first(where: { $0.id == trimmed || $0.deviceIdentifier == trimmed }),
           let sn = disk.detectedSerialHint, !sn.isEmpty {
            if let bySN = nonEmpty(benchPortLabels[sn]) { return bySN }
            if let locID = detectedPortLocationByDeviceKey[sn], let byLoc = nonEmpty(benchPortLabels[locID]) {
                return byLoc
            }
        }
        return nil
    }

    func refreshWebhookOutbox() async {
        let drive = activeDrivePath
        let loaded = await Task.detached(priority: .utility) {
            AuditAndSyncService.loadWebhookOutbox(drivePath: drive)
        }.value
        pendingWebhookOutbox = loaded
    }

    func retryPendingWebhooks() async {
        guard requirePermission(.settingsAndBenchConfig, action: "retrying pending webhooks") else { return }
        guard !isRetryingWebhooks else { return }
        guard !pendingWebhookOutbox.isEmpty else {
            lastWebhookStatus = "Webhook outbox is empty."
            return
        }
        isRetryingWebhooks = true
        defer { isRetryingWebhooks = false }

        let startClearGeneration = webhookOutboxClearGeneration
        let snapshot = pendingWebhookOutbox
        let baseConfig = completionWebhookConfig
        let baseEndpoint = baseConfig.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let drive = activeDrivePath
        var succeededIDs: Set<UUID> = []
        var failedUpdates: [UUID: (attemptCount: Int, lastError: String)] = [:]

        for item in snapshot {
            var effectiveConfig = baseConfig
            let itemEndpoint = item.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !itemEndpoint.isEmpty {
                effectiveConfig.endpointURL = itemEndpoint
            }
            // Prevent bearer token leakage across endpoint changes: only attach token when endpoint matches active config.
            let effectiveEndpoint = effectiveConfig.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if effectiveEndpoint.caseInsensitiveCompare(baseEndpoint) != .orderedSame {
                effectiveConfig.authBearerToken = ""
            }
            let result = await CompletionWebhookService.send(payload: item.payload, config: effectiveConfig)
            if result.success {
                succeededIDs.insert(item.id)
            } else {
                failedUpdates[item.id] = (attemptCount: item.attemptCount + 1, lastError: result.message)
            }
        }

        let deliveredCount = succeededIDs.count

        // Respect any clearWebhookOutbox() invoked while retries were in flight.
        guard webhookOutboxClearGeneration == startClearGeneration else {
            lastWebhookStatus = "Delivered \(deliveredCount) queued webhook(s); outbox was cleared during retry."
            statusBanner = lastWebhookStatus
            return
        }

        // Reconcile against both disk and in-memory outbox so newly queued items are never lost.
        let diskOutbox = await Task.detached(priority: .utility) {
            AuditAndSyncService.loadWebhookOutbox(drivePath: drive)
        }.value

        guard webhookOutboxClearGeneration == startClearGeneration else {
            lastWebhookStatus = "Delivered \(deliveredCount) queued webhook(s); outbox was cleared during retry."
            statusBanner = lastWebhookStatus
            return
        }

        var mergedByID: [UUID: WebhookOutboxItem] = [:]
        var orderedIDs: [UUID] = []
        for item in diskOutbox + pendingWebhookOutbox {
            if mergedByID[item.id] == nil {
                orderedIDs.append(item.id)
            }
            mergedByID[item.id] = item
        }

        var reconciled: [WebhookOutboxItem] = []
        reconciled.reserveCapacity(orderedIDs.count)
        for id in orderedIDs {
            guard !succeededIDs.contains(id), var item = mergedByID[id] else { continue }
            if let failure = failedUpdates[id] {
                item.attemptCount = max(item.attemptCount, failure.attemptCount)
                item.lastError = failure.lastError
            }
            reconciled.append(item)
        }

        await Task.detached(priority: .utility) {
            AuditAndSyncService.saveWebhookOutbox(reconciled, drivePath: drive)
        }.value

        pendingWebhookOutbox = reconciled
        if reconciled.isEmpty {
            lastWebhookStatus = "Delivered all \(deliveredCount) queued webhook(s)."
        } else {
            lastWebhookStatus = "Delivered \(deliveredCount) queued webhook(s); \(reconciled.count) still pending."
        }
        statusBanner = lastWebhookStatus
    }

    func clearWebhookOutbox() {
        guard requirePermission(.settingsAndBenchConfig, action: "clearing the webhook outbox") else { return }
        webhookOutboxClearGeneration += 1
        pendingWebhookOutbox = []
        AuditAndSyncService.saveWebhookOutbox([], drivePath: activeDrivePath)
        lastWebhookStatus = "Cleared webhook retry outbox."
        statusBanner = lastWebhookStatus
    }

    /// F6: Cross-references all 3 platform catalogs (Intel TDM, Intel T2 DFU, Apple Silicon DFU)
    /// against local offline DMGs/IPSWs and latest remote signed Apple firmware feeds.
    func computeGoldenImageCoverage() -> [GoldenImageCoverageRow] {
        var rows: [GoldenImageCoverageRow] = []
        rows.reserveCapacity(intelModels.count + intelT2DFU.models.count + appleSilicon.models.count)

        // 1. Intel TDM (macOS DMG library)
        for model in intelModels {
            let match = bestImageMatch(for: model)
            let covered = (match != nil)
            let statusLabel: String
            let isWarning: Bool
            if let match {
                switch match.quality {
                case .latestAvailableFallback:
                    statusLabel = "Fallback DMG (\(match.image.displayOS)) — Ceiling: \(model.latestOSLabel)"
                    isWarning = true
                case .customOverride:
                    statusLabel = "Custom Override (\(match.image.displayOS))"
                    isWarning = false
                case .exactCeiling, .legacyHint, .osNameMatch:
                    statusLabel = "Ready Offline (\(match.image.displayOS))"
                    isWarning = false
                }
            } else {
                statusLabel = "Missing DMG — Need \(model.latestOSLabel)"
                isWarning = true
            }
            rows.append(
                GoldenImageCoverageRow(
                    modelIdentifier: model.modelIdentifier,
                    marketingName: model.marketingName,
                    platform: "Intel TDM",
                    requiredOSLabel: model.latestOSLabel,
                    coveredOffline: covered,
                    matchedFileName: match?.image.fileName,
                    signingStatusLabel: statusLabel,
                    isSigningWarning: isWarning
                )
            )
        }

        // 2. Intel T2 DFU (BridgeOS IPSW library)
        let latestBridgeRemote = intelT2DFU.officialFeedEntries.first
        for t2Model in intelT2DFU.models {
            let bestLocal = DFUFirmwareEngineService.selectBestLocalIPSW(
                from: intelT2DFU.localIPSWs,
                forModelIdentifier: t2Model.iBridgeIdentifier
            )
            let compatibleLocal: IPSWImageInfo? = {
                guard let candidate = bestLocal else { return nil }
                return candidate.supports(deviceType: t2Model.iBridgeIdentifier) == false ? nil : candidate
            }()
            let isOutdated = DFUFirmwareEngineService.isRemoteNewer(latestBridgeRemote, thanLocal: compatibleLocal)
            let requiredLabel = latestBridgeRemote.map { "BridgeOS \($0.productVersion) (\($0.buildVersion))" }
                ?? "BridgeOS (macOS \(t2Model.latestMacOSMajor) \(t2Model.latestMacOSName))"
            let signingLabel: String
            let isWarning: Bool
            if compatibleLocal == nil {
                if let latest = latestBridgeRemote {
                    signingLabel = "Not downloaded — Latest signed: \(latest.productVersion) (\(latest.buildVersion))"
                } else {
                    signingLabel = "No local BridgeOS IPSW"
                }
                isWarning = true
            } else if isOutdated, let latest = latestBridgeRemote {
                signingLabel = "Outdated — Latest signed: BridgeOS \(latest.productVersion) (\(latest.buildVersion))"
                isWarning = true
            } else if latestBridgeRemote != nil {
                signingLabel = "Signed & Up to Date"
                isWarning = false
            } else {
                signingLabel = "Local Cached (Offline)"
                isWarning = false
            }
            rows.append(
                GoldenImageCoverageRow(
                    modelIdentifier: t2Model.macModelIdentifier,
                    marketingName: "\(t2Model.marketingName) (\(t2Model.aNumber))",
                    platform: "Intel T2 DFU",
                    requiredOSLabel: requiredLabel,
                    coveredOffline: compatibleLocal != nil,
                    matchedFileName: compatibleLocal?.fileName,
                    signingStatusLabel: signingLabel,
                    isSigningWarning: isWarning
                )
            )
        }

        // 3. Apple Silicon DFU (Universal M-Series macOS IPSW library)
        let latestMSeriesRemote = appleSilicon.officialFeedEntries.first
        for mModel in appleSilicon.models {
            let bestLocal = DFUFirmwareEngineService.selectBestLocalIPSW(
                from: appleSilicon.localIPSWs,
                forModelIdentifier: mModel.modelIdentifier
            )
            let compatibleLocal: IPSWImageInfo? = {
                guard let candidate = bestLocal else { return nil }
                return candidate.supports(deviceType: mModel.modelIdentifier) == false ? nil : candidate
            }()
            let isOutdated = DFUFirmwareEngineService.isRemoteNewer(latestMSeriesRemote, thanLocal: compatibleLocal)
            let requiredLabel = latestMSeriesRemote.map { "macOS \($0.productVersion) (\($0.buildVersion))" }
                ?? "macOS \(mModel.minOSMajor)+"
            let signingLabel: String
            let isWarning: Bool
            if compatibleLocal == nil {
                if let latest = latestMSeriesRemote {
                    signingLabel = "Not downloaded — Latest signed: macOS \(latest.productVersion) (\(latest.buildVersion))"
                } else {
                    signingLabel = "No local M-Series IPSW"
                }
                isWarning = true
            } else if isOutdated, let latest = latestMSeriesRemote {
                signingLabel = "Outdated / Signing Risk — Latest: macOS \(latest.productVersion) (\(latest.buildVersion))"
                isWarning = true
            } else if latestMSeriesRemote != nil {
                signingLabel = "Signed & Up to Date"
                isWarning = false
            } else {
                signingLabel = "Local Cached (Offline)"
                isWarning = false
            }
            rows.append(
                GoldenImageCoverageRow(
                    modelIdentifier: mModel.modelIdentifier,
                    marketingName: "\(mModel.marketingName) (\(mModel.chipFamily))",
                    platform: "Apple Silicon DFU",
                    requiredOSLabel: requiredLabel,
                    coveredOffline: compatibleLocal != nil,
                    matchedFileName: compatibleLocal?.fileName,
                    signingStatusLabel: signingLabel,
                    isSigningWarning: isWarning
                )
            )
        }

        return rows
    }

    private static func appendNoteSegment(_ segment: String, toCSVRow csvRow: String) -> String {
        let cleaned = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return csvRow }
        var cols = AuditAndSyncService.parseCSVRow(csvRow)
        guard cols.count >= 14 else { return csvRow }
        if cols.count == 14 {
            cols.append(cleaned)
        } else if !cols[14].contains(cleaned) {
            cols[14] = cols[14].isEmpty ? cleaned : "\(cols[14]) | \(cleaned)"
        }
        return cols.map { field in
            let escaped = field.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }.joined(separator: ",")
    }

    // MARK: - Internal Engine Execution (Single & Single-Prompt Parallel Batch)

    private struct BatchJobRequest {
        let title: String
        let arguments: [String]
        let category: JobCategory
        let resourceKey: String?
        let targetDiskID: String?
        var activeImageFileName: String? = nil
        var estimatedTotalBytes: Int64 = 0
        var preferredJobID: UUID? = nil
        var targetModelLabel: String? = nil
        var targetSerial: String? = nil
        var hardwareQCSnapshot: HardwareQCSnapshot? = nil
        var portLabel: String? = nil
    }

    private func effectiveEngineArguments(_ arguments: [String]) -> [String] {
        var result = arguments
        if dryRunMode {
            // Read-only verification/check subcommands don't take --dry-run; all destructive commands do
            if let sub = arguments.first, !["verify", "preflight", "list-disks"].contains(sub) {
                if !result.contains("--dry-run") {
                    result.append("--dry-run")
                }
            }
        }
        if let operatorName = auth.currentUser?.username.trimmingCharacters(in: .whitespacesAndNewlines),
           !operatorName.isEmpty,
           !result.contains("--operator") {
            result = ["--operator", operatorName] + result
        }
        return result
    }

    private func executeEngineBatch(
        items: [BatchJobRequest],
        requiresAdmin: Bool
    ) async {
        guard !items.isEmpty else { return }

        if items.count == 1, let only = items.first {
            await executeEngineJob(
                title: only.title,
                arguments: only.arguments,
                requiresAdmin: requiresAdmin,
                category: only.category,
                resourceKey: only.resourceKey,
                targetDiskID: only.targetDiskID,
                allowConcurrent: true,
                activeImageFileName: only.activeImageFileName,
                estimatedTotalBytes: only.estimatedTotalBytes,
                preferredJobID: only.preferredJobID,
                targetModelLabel: only.targetModelLabel,
                targetSerial: only.targetSerial,
                hardwareQCSnapshot: only.hardwareQCSnapshot,
                portLabel: only.portLabel
            )
            return
        }

        var specs: [EngineBatchJobSpec] = []
        let now = Date()
        let effectiveRequiresAdmin = dryRunMode ? false : requiresAdmin
        let currentOwnerRole = auth.currentUser?.role ?? .admin
        let currentOwnerUsername = auth.currentUser?.username ?? ""
        for item in items {
            let jobID = item.preferredJobID ?? UUID()
            let effArgs = effectiveEngineArguments(item.arguments)
            let startHeader = makeConsoleLine("=== \(item.title)\(dryRunMode ? " [DRY-RUN]" : "") ===")
            let job = ParallelJobState(
                id: jobID,
                category: item.category,
                resourceKey: item.resourceKey,
                targetDiskID: item.targetDiskID,
                title: item.title,
                currentStep: effectiveRequiresAdmin ? "Waiting for single administrator authorization..." : "Starting...",
                progress: 0.03,
                isRunning: true,
                isDryRun: dryRunMode,
                didFail: false,
                lastResultMessage: nil,
                startedAt: now,
                completedAt: nil,
                consoleLines: [startHeader],
                savedLogURL: nil,
                estimatedTotalBytes: item.estimatedTotalBytes,
                ownerRole: currentOwnerRole,
                ownerUsername: currentOwnerUsername,
                targetModelLabel: item.targetModelLabel,
                targetSerial: item.targetSerial,
                hardwareQCSnapshot: item.hardwareQCSnapshot,
                portLabel: item.portLabel
            )
            jobs.append(job)
            jobAutoEjectByJobID[jobID] = Self.didArgumentsRequestAutoEject(item.arguments)
            if item.category == .tdmRestore,
               (item.hardwareQCSnapshot == nil || item.hardwareQCSnapshot?.batteryCycleCount == nil),
               let diskID = item.targetDiskID {
                scheduleHardwareQCCapture(forJobID: jobID, diskID: diskID)
            }
            if let imgName = item.activeImageFileName {
                activeRestoreImageByJobID[jobID] = imgName
            }
            specs.append(EngineBatchJobSpec(jobID: jobID, arguments: effArgs))
        }

        trimOldCompletedJobs()
        if let firstID = specs.first?.jobID {
            selectedJobID = firstID
        }
        syncSelectedJobMirror()

        sleepManager.beginActivity(reason: "\(AppMetadata.appName): Parallel Batch (\(items.count) jobs)")
        isPreventingSleep = sleepManager.isPreventingSleep
        defer {
            sleepManager.endActivity()
            isPreventingSleep = sleepManager.isPreventingSleep
        }

        enum BatchStreamSignal: Sendable {
            case event(UUID, EngineStreamEvent)
            case finished(UUID, Int32)
        }

        // Thread-safe exit code recorder + strict FIFO AsyncStream consumer guarantees
        // every engine event is applied in order before finalizeJob runs (H-12).
        let recordedExitCodes = OSAllocatedUnfairLock<[UUID: Int32]>(initialState: [:])
        let (batchStream, batchContinuation) = AsyncStream.makeStream(of: BatchStreamSignal.self)
        let consumerTask = Task { @MainActor [weak self] in
            for await signal in batchStream {
                guard let self else { continue }
                switch signal {
                case .event(let jobID, let event):
                    self.handleEngineEvent(event, forJobID: jobID)
                case .finished(let jobID, let exitCode):
                    await self.finalizeJob(jobID: jobID, exitCode: exitCode)
                }
            }
        }

        await executor.runBundledEngineBatch(
            specs: specs,
            requiresAdmin: effectiveRequiresAdmin,
            onEvent: { jobID, event in
                batchContinuation.yield(.event(jobID, event))
            },
            onJobFinished: { jobID, exitCode in
                recordedExitCodes.withLock { $0[jobID] = exitCode }
                batchContinuation.yield(.finished(jobID, exitCode))
            }
        )

        batchContinuation.finish()
        await consumerTask.value

        let exitSnapshot = recordedExitCodes.withLock { $0 }
        for spec in specs {
            if let idx = jobs.firstIndex(where: { $0.id == spec.jobID }), jobs[idx].isRunning {
                let code = exitSnapshot[spec.jobID] ?? 1
                await finalizeJob(jobID: spec.jobID, exitCode: code)
            }
        }
        await drainPendingAuditTasks()
        await refreshSavedJobLogs()
    }

    private func executeEngineJob(
        title: String,
        arguments: [String],
        requiresAdmin: Bool,
        category: JobCategory,
        resourceKey: String?,
        targetDiskID: String?,
        allowConcurrent: Bool,
        activeImageFileName: String? = nil,
        estimatedTotalBytes: Int64 = 0,
        preferredJobID: UUID? = nil,
        targetModelLabel: String? = nil,
        targetSerial: String? = nil,
        hardwareQCSnapshot: HardwareQCSnapshot? = nil,
        portLabel: String? = nil
    ) async {
        if !allowConcurrent && hasRunningJob { return }

        let jobID = preferredJobID ?? UUID()
        let effArgs = effectiveEngineArguments(arguments)
        let effectiveRequiresAdmin = dryRunMode ? false : requiresAdmin
        let startHeader = makeConsoleLine("=== \(title)\(dryRunMode ? " [DRY-RUN]" : "") ===")
        let job = ParallelJobState(
            id: jobID,
            category: category,
            resourceKey: resourceKey,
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
            savedLogURL: nil,
            estimatedTotalBytes: estimatedTotalBytes,
            ownerRole: auth.currentUser?.role ?? .admin,
            ownerUsername: auth.currentUser?.username ?? "",
            targetModelLabel: targetModelLabel,
            targetSerial: targetSerial,
            hardwareQCSnapshot: hardwareQCSnapshot,
            portLabel: portLabel
        )
        jobs.append(job)
        jobAutoEjectByJobID[jobID] = Self.didArgumentsRequestAutoEject(arguments)
        if category == .tdmRestore,
           (hardwareQCSnapshot == nil || hardwareQCSnapshot?.batteryCycleCount == nil),
           let diskID = targetDiskID {
            scheduleHardwareQCCapture(forJobID: jobID, diskID: diskID)
        }
        if let activeImageFileName {
            activeRestoreImageByJobID[jobID] = activeImageFileName
        }
        trimOldCompletedJobs()
        selectedJobID = jobID
        syncSelectedJobMirror()

        sleepManager.beginActivity(reason: "\(AppMetadata.appName): \(title)")
        isPreventingSleep = sleepManager.isPreventingSleep
        defer {
            sleepManager.endActivity()
            isPreventingSleep = sleepManager.isPreventingSleep
        }

        let (eventStream, eventContinuation) = AsyncStream.makeStream(of: EngineStreamEvent.self)
        let consumerTask = Task { @MainActor [weak self] in
            for await event in eventStream {
                self?.handleEngineEvent(event, forJobID: jobID)
            }
        }

        let exitCode = await executor.runBundledEngine(
            jobID: jobID,
            arguments: effArgs,
            requiresAdmin: effectiveRequiresAdmin
        ) { event in
            eventContinuation.yield(event)
        }

        eventContinuation.finish()
        await consumerTask.value
        await finalizeJob(jobID: jobID, exitCode: exitCode)
    }

    private func scheduleHardwareQCCapture(forJobID jobID: UUID, diskID: String) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        Task { [weak self] in
            let captured = await Task.detached(priority: .utility) {
                DiskDiscoveryService.captureHardwareQCSnapshot(forDiskID: diskID)
            }.value
            guard let self,
                  var snapshot = captured,
                  let idx = self.jobs.firstIndex(where: { $0.id == jobID }) else { return }
            if let existing = self.jobs[idx].hardwareQCSnapshot,
               snapshot.intakeScorecard == nil {
                snapshot.intakeScorecard = existing.intakeScorecard
            }
            self.jobs[idx].hardwareQCSnapshot = snapshot
        }
    }

    private func drainPendingAuditTasks() async {
        while !pendingAuditTasks.isEmpty {
            let batch = pendingAuditTasks
            pendingAuditTasks.removeAll()
            for task in batch {
                await task.value
            }
        }
    }

    private func finalizeJob(jobID: UUID, exitCode: Int32) async {
        // Atomic single-entry guard before any suspension point prevents double-finalize races
        guard finalizingJobIDs.insert(jobID).inserted else { return }
        defer { finalizingJobIDs.remove(jobID) }

        await Task.yield()
        await drainPendingAuditTasks()

        var finalLines: [String] = []
        var jobTitle = "Job"
        var completionBannerPayload: (deviceLabel: String, modeLabel: String, detail: String, succeeded: Bool, portLabel: String?)?
        let wasCancelledByUser = cancellingJobIDs.remove(jobID) != nil
        activeRestoreImageByJobID.removeValue(forKey: jobID)

        if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            guard jobs[idx].isRunning else { return }
            jobTitle = jobs[idx].title
            let category = jobs[idx].category
            let isDryRun = jobs[idx].isDryRun
            jobs[idx].isRunning = false
            jobs[idx].completedAt = Date()
            if wasCancelledByUser {
                jobs[idx].currentStep = "Cancelled"
                jobs[idx].didFail = true
                jobs[idx].lastResultMessage = "\(jobTitle) cancelled by user."
                appendConsoleLine("[CANCELLED] Job terminated by user.", toJobIndex: idx)
            } else if exitCode == 0 {
                jobs[idx].progress = 1.0
                jobs[idx].didFail = false
                if jobs[idx].lastResultMessage == nil {
                    jobs[idx].lastResultMessage = "\(jobTitle) completed successfully."
                }
                auditSyncService.postNotification(title: AppMetadata.appName, body: "\(jobTitle) completed successfully.")
                let jobPort = jobs[idx].portLabel ?? jobs[idx].targetDiskID.flatMap { displayPortLabel(forDiskOrECID: $0) }
                if !isDryRun && (category == .tdmRestore || category == .backup) {
                    completionBannerPayload = (
                        deviceLabel: jobTitle,
                        modeLabel: category == .tdmRestore ? "Intel TDM" : "ASR Backup",
                        detail: jobs[idx].lastResultMessage ?? "Completed successfully.",
                        succeeded: true,
                        portLabel: jobPort
                    )
                }
            } else {
                jobs[idx].didFail = true
                if jobs[idx].lastResultMessage == nil {
                    jobs[idx].lastResultMessage = "\(jobTitle) failed (exit code \(exitCode))."
                }
                auditSyncService.postNotification(title: AppMetadata.appName, body: "\(jobTitle) failed (exit code \(exitCode)).")
                let jobPort = jobs[idx].portLabel ?? jobs[idx].targetDiskID.flatMap { displayPortLabel(forDiskOrECID: $0) }
                if !isDryRun && (category == .tdmRestore || category == .backup) {
                    completionBannerPayload = (
                        deviceLabel: jobTitle,
                        modeLabel: category == .tdmRestore ? "Intel TDM" : "ASR Backup",
                        detail: jobs[idx].lastResultMessage ?? "Failed (exit code \(exitCode)).",
                        succeeded: false,
                        portLabel: jobPort
                    )
                }
            }
            finalLines = jobs[idx].consoleLines.map(\.text)
        }
        syncSelectedJobMirror()

        if let payload = completionBannerPayload {
            recordCompletedDevice(
                deviceLabel: payload.deviceLabel,
                modeLabel: payload.modeLabel,
                detail: payload.detail,
                succeeded: payload.succeeded,
                portLabel: payload.portLabel
            )
        }

        if !finalLines.isEmpty {
            let savedURL = await auditSyncService.saveJobLog(
                title: jobTitle,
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
            if jobs[idx].isRunning {
                jobs[idx].progress = max(jobs[idx].progress, pct)
            } else {
                jobs[idx].progress = pct
            }
            if !msg.isEmpty { jobs[idx].currentStep = msg }
            if jobs[idx].isRunning, jobs[idx].estimatedTotalBytes > 0 {
                let effectivePct = min(max(jobs[idx].progress, 0.0), 1.0)
                let elapsed = Date().timeIntervalSince(jobs[idx].startedAt)
                if effectivePct >= 0.03, elapsed >= 2.0 {
                    let transferredMB = (Double(jobs[idx].estimatedTotalBytes) * effectivePct) / 1_048_576.0
                    let mbps = transferredMB / elapsed
                    if mbps >= 0.2, mbps <= 8000.0 {
                        jobs[idx].throughputMBps = mbps
                    }
                }
            }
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
        case .auditCSVRow(let csvRow):
            let drive = activeDrivePath
            let capturedOwner = jobs[idx].ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            let operatorName = capturedOwner.isEmpty ? auth.currentUsername : capturedOwner
            let qcSnapshot = jobs[idx].hardwareQCSnapshot
            var enrichedRow = csvRow
            if let summary = qcSnapshot?.compactSummary, !summary.isEmpty {
                enrichedRow = Self.appendNoteSegment("QC: \(summary)", toCSVRow: enrichedRow)
            }
            if let intakeNotes = qcSnapshot?.intakeScorecard?.notes.trimmingCharacters(in: .whitespacesAndNewlines),
               !intakeNotes.isEmpty {
                enrichedRow = Self.appendNoteSegment("Intake: \(intakeNotes)", toCSVRow: enrichedRow)
            }
            if let port = jobs[idx].portLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
               !port.isEmpty {
                enrichedRow = Self.appendNoteSegment("Port=\(port)", toCSVRow: enrichedRow)
            }
            let auditTask = Task { @MainActor in
                let saved = await self.auditSyncService.appendRawAuditCSVRow(
                    enrichedRow,
                    toDrive: drive,
                    operatorUsername: operatorName
                )
                if saved {
                    self.handleRecordedAuditCSVRow(
                        enrichedRow,
                        operatorUsername: operatorName,
                        hardwareQC: qcSnapshot
                    )
                    await self.refreshAuditLogs()
                }
            }
            pendingAuditTasks.append(auditTask)
        case .rawLine(let line):
            appendConsoleLine(line, toJobIndex: idx)
        }
        if selectedJobID == jobID {
            syncSelectedJobMirror()
        }
    }

    private func makeConsoleLine(_ text: String) -> ConsoleLine {
        let id = nextConsoleLineID
        nextConsoleLineID += 1
        return ConsoleLine(id: id, text: text)
    }

    private func appendConsoleLine(_ line: String, toJobIndex idx: Int) {
        jobs[idx].consoleLines.append(makeConsoleLine(line))
        if jobs[idx].consoleLines.count > 1000 {
            jobs[idx].consoleLines.removeFirst(jobs[idx].consoleLines.count - 1000)
        }
    }

    private func appendConsoleLine(_ line: String, toJobID jobID: UUID?) {
        if let jobID, let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            appendConsoleLine(line, toJobIndex: idx)
            syncSelectedJobMirror()
        } else {
            consoleLines.append(makeConsoleLine(line))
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

    private static func didArgumentsRequestAutoEject(_ arguments: [String]) -> Bool {
        if arguments.contains("--no-eject") { return false }
        if arguments.contains("--eject") { return true }
        guard let sub = arguments.first else { return false }
        return ["tdm", "sysprep-target", "add-user", "repair-intel-boot"].contains(sub)
    }

    private func trimOldCompletedJobs() {
        while jobs.count > 16 {
            if let removableIdx = jobs.firstIndex(where: { !$0.isRunning && $0.id != selectedJobID }) {
                let removedID = jobs[removableIdx].id
                jobs.remove(at: removableIdx)
                jobAutoEjectByJobID.removeValue(forKey: removedID)
                dismissedSafeToUnplugJobIDs.remove(removedID)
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

    // MARK: - Dual Workspace, Host Mac Setup, Two-Way Sync, Master Drive Builder & Intel Boot Repair (v2.4.0)

    var activeWorkspaceMode: WorkspaceMode {
        let activeNorm = URL(fileURLWithPath: activeDrivePath).standardizedFileURL.path
        let hostNorm = URL(fileURLWithPath: hostWorkspacePath).standardizedFileURL.path
        return activeNorm == hostNorm ? .hostMac : .externalDrive
    }

    func refreshHostAndExternalState() async {
        async let statusTask = librarySyncService.inspectHostWorkspace(at: hostWorkspacePath)
        async let volsTask = librarySyncService.listMountedExternalVolumes()
        async let appsFreeTask: Int64 = Task.detached(priority: .utility) {
            let appsURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            let vals = try? appsURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            if let important = vals?.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            return Int64(vals?.volumeAvailableCapacity ?? 0)
        }.value
        let (st, vols, appsFree) = await (statusTask, volsTask, appsFreeTask)
        hostWorkspaceStatus = st
        mountedExternalVolumes = vols
        applicationsFreeBytes = appsFree
    }

    func switchActiveWorkspace(to mode: WorkspaceMode) async {
        guard requirePermission(.deploySyncAndMasterDrive, action: "switching workspaces") else { return }
        guard !hasAnyActiveOperation else {
            statusBanner = "Wait for all active operations to finish before switching workspaces."
            return
        }
        switch mode {
        case .hostMac:
            if !(hostWorkspaceStatus?.isInitialized ?? false) {
                await setupOnHostMac(installToApplications: false, switchToHost: true)
            } else {
                activeDrivePath = hostWorkspacePath
                await refreshAll()
            }
        case .externalDrive:
            if FileManager.default.fileExists(atPath: externalDrivePath) {
                activeDrivePath = externalDrivePath
                await refreshAll()
            } else if let first = mountedExternalVolumes.first {
                externalDrivePath = first.path
                activeDrivePath = first.path
                await refreshAll()
            } else {
                statusBanner = "No external imaging drive is currently mounted. Connect an external drive or stay in Host Mac Workspace."
            }
        }
    }

    func pickHostWorkspaceFolder() {
        guard requirePermission(.deploySyncAndMasterDrive, action: "changing the host workspace folder") else { return }
        guard !hasAnyActiveOperation else {
            statusBanner = "Wait for all active operations to finish before changing the host workspace folder."
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Host Mac Workspace"
        panel.directoryURL = URL(fileURLWithPath: hostWorkspacePath).deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            let wasHostActive = (activeWorkspaceMode == .hostMac)
            hostWorkspacePath = url.path
            if wasHostActive {
                activeDrivePath = url.path
            }
            Task {
                await refreshHostAndExternalState()
                if wasHostActive { await refreshAll() }
            }
        }
    }

    func openHostWorkspaceInFinder() {
        let url = URL(fileURLWithPath: hostWorkspacePath, isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        NSWorkspace.shared.open(url)
    }

    func setupOnHostMac(installToApplications: Bool = true, switchToHost: Bool = true) async {
        guard requirePermission(.deploySyncAndMasterDrive, action: "setting up the host workspace") else { return }
        guard !isSettingUpHost else { return }
        isSettingUpHost = true
        defer { isSettingUpHost = false }
        do {
            let msg = try await librarySyncService.setupHostWorkspace(
                at: hostWorkspacePath,
                installToApplications: installToApplications
            )
            if switchToHost {
                activeDrivePath = hostWorkspacePath
            }
            statusBanner = msg
            appendConsoleLine("[HOST SETUP] \(msg)", toJobID: selectedJobID)
            await refreshAll()
        } catch {
            statusBanner = "Host Mac setup failed: \(error.localizedDescription)"
        }
    }

    func pickExternalDriveFolderForSync() {
        guard requirePermission(.deploySyncAndMasterDrive, action: "syncing external drives") else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select External Drive or Folder"
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        if panel.runModal() == .OK, let url = panel.url {
            Task { await selectExternalDestinationAndOpenSync(path: url.path) }
        }
    }

    /// Smart Deploy & Sync entry point:
    /// - Ensures Host Mac Workspace exists.
    /// - If External Drive isn't mounted or does NOT yet have a Yes Restore & Backup workspace/folder,
    ///   prompts the user to pick a mounted external volume, specific folder, or Whole-Disk Master Builder.
    /// - Otherwise builds the live Two-Way Sync Plan and opens the Deploy & Sync Preview Sheet.
    func beginDeployAndSyncFlow() async {
        guard requirePermission(.deploySyncAndMasterDrive, action: "deploying and syncing libraries") else { return }
        guard !hasRunningLibraryWriterJob && !isSyncingImages else {
            statusBanner = "Wait for active backup, download, or sync jobs to finish before deploying or syncing."
            return
        }
        if !(hostWorkspaceStatus?.isInitialized ?? false) {
            await setupOnHostMac(installToApplications: false, switchToHost: false)
        }
        await refreshHostAndExternalState()

        let extMounted = FileManager.default.fileExists(atPath: externalDrivePath)
        let extHasWorkspace = extMounted && LibrarySyncService.hasExistingWorkspace(at: externalDrivePath)
        let extMatchesHost = URL(fileURLWithPath: externalDrivePath).standardizedFileURL.path
            == URL(fileURLWithPath: hostWorkspacePath).standardizedFileURL.path

        if !extMounted || !extHasWorkspace || extMatchesHost {
            showExternalPickerSheet = true
            return
        }

        showDeploySyncSheet = true
        await refreshSyncPlan()
    }

    func selectExternalDestinationAndOpenSync(path: String) async {
        guard requirePermission(.deploySyncAndMasterDrive, action: "syncing external drives") else { return }
        externalDrivePath = path
        showExternalPickerSheet = false
        showDeploySyncSheet = true
        await refreshSyncPlan()
    }

    func refreshSyncPlan() async {
        guard !isPlanningSync else { return }
        isPlanningSync = true
        syncReport = nil
        defer { isPlanningSync = false }
        let plannedCategories = syncCategories
        syncPlan = await librarySyncService.buildSyncPlan(
            hostPath: hostWorkspacePath,
            drivePath: externalDrivePath,
            direction: syncDirection,
            categories: plannedCategories
        )
        lastPlannedSyncCategories = plannedCategories
    }

    func cancelSync() {
        guard requirePermission(.deploySyncAndMasterDrive, action: "cancelling library sync") else { return }
        syncCancellationFlag.cancel()
    }

    func runDeployAndSync(deployAppAndCLI: Bool, runImageSync: Bool) async {
        guard requirePermission(.deploySyncAndMasterDrive, action: "deploying and syncing libraries") else { return }
        guard !isSyncingImages && !isDeploying && !hasRunningLibraryWriterJob else {
            statusBanner = "Wait for active backup, download, deploy, or sync jobs to finish first."
            return
        }
        guard activeRestoreImageFileNames.isEmpty else {
            statusBanner = "Wait for active restore jobs reading library images to finish before deploying or syncing."
            return
        }
        let resolvedExtDrive = Self.normalizedFilePath(externalDrivePath)
        if let extDisk = connectedDisks.first(where: { disk in
            disk.volumes.contains(where: { vol in
                let mnt = Self.normalizedFilePath(vol.mountPoint)
                return Self.isPath(mnt, sameOrParentOf: resolvedExtDrive)
            })
        }), runningTargetDiskIDs.contains(extDisk.id) {
            statusBanner = "External drive disk (\(extDisk.deviceIdentifier)) is currently busy with an active operation."
            return
        }
        isSyncingImages = true
        syncStartedAt = Date()
        syncCompletedAt = nil
        syncCancellationFlag.reset()
        syncReport = nil
        syncProgress = nil
        sleepManager.beginActivity(reason: "Deploy & Two-Way Image Sync")
        isPreventingSleep = sleepManager.isPreventingSleep
        defer {
            isSyncingImages = false
            if syncCompletedAt == nil { syncCompletedAt = Date() }
            sleepManager.endActivity()
            isPreventingSleep = sleepManager.isPreventingSleep
        }

        do {
            if !(hostWorkspaceStatus?.isInitialized ?? false) {
                _ = try await librarySyncService.setupHostWorkspace(at: hostWorkspacePath, installToApplications: false)
            }
            if deployAppAndCLI {
                let deployMsg = try await auditSyncService.deployToDrive(targetDrivePath: externalDrivePath)
                appendConsoleLine("[DEPLOY] \(deployMsg)", toJobID: selectedJobID)
            }
        } catch {
            statusBanner = "Deploy failed: \(error.localizedDescription)"
            appendConsoleLine("[DEPLOY ERROR] \(error.localizedDescription)", toJobID: selectedJobID)
            return
        }

        if runImageSync {
            let needsFreshPlan = syncPlan == nil
                || syncPlan?.hostPath != hostWorkspacePath
                || syncPlan?.drivePath != externalDrivePath
                || syncPlan?.direction != syncDirection
                || lastPlannedSyncCategories != syncCategories
            if needsFreshPlan {
                await refreshSyncPlan()
            }
            guard let plan = syncPlan else { return }
            let cancelBox = syncCancellationFlag
            let report = await librarySyncService.executeSyncPlan(
                plan,
                mergeAuditCSV: syncMergeAuditCSV,
                isCancelled: { cancelBox.isCancelled },
                onProgress: { [weak self] update in
                    guard let self else { return }
                    Task { @MainActor in
                        self.syncProgress = update
                    }
                },
                onLog: { [weak self] line in
                    guard let self else { return }
                    Task { @MainActor in
                        self.appendConsoleLine(line, toJobID: self.selectedJobID)
                    }
                }
            )
            syncReport = report
            let bytesText = ByteCountFormatter.string(fromByteCount: report.bytesTransferred, countStyle: .file)
            if report.wasCancelled {
                statusBanner = "Two-way sync cancelled (temporary staging files cleaned)."
            } else if !report.errors.isEmpty {
                statusBanner = "Sync completed with \(report.errors.count) warning(s): \(report.copiedToDriveCount) → Drive, \(report.copiedToHostCount) → Host (\(bytesText))."
            } else {
                statusBanner = "Deploy & Sync complete: \(report.copiedToDriveCount) image(s) → External Drive, \(report.copiedToHostCount) image(s) → Host Mac (\(bytesText))."
            }
            auditSyncService.postNotification(
                title: AppMetadata.appName,
                body: statusBanner ?? "Deploy & Two-Way Sync finished."
            )
        } else {
            statusBanner = "Deployed standalone App & Recovery CLI to \(externalDrivePath)."
        }

        await refreshAll()
        await appleSilicon.refreshAll(drivePath: activeDrivePath)
        await intelT2DFU.refreshAll(drivePath: activeDrivePath)
        await refreshSyncPlan()
    }

    // MARK: - Master Bench Drive Builder & Batch Existing-Partition Installers

    func prepareMasterDriveBuilder() async {
        guard requirePermission(.deploySyncAndMasterDrive, action: "building a Master Bench Drive") else { return }
        isScanningMasterSources = true
        defer { isScanningMasterSources = false }
        if !(hostWorkspaceStatus?.isInitialized ?? false) {
            await setupOnHostMac(installToApplications: false, switchToHost: false)
        }
        async let disksTask: Void = refreshDisks()
        let altRoot = URL(fileURLWithPath: activeDrivePath).standardizedFileURL.path != URL(fileURLWithPath: hostWorkspacePath).standardizedFileURL.path ? activeDrivePath : nil
        async let instTask = librarySyncService.scanInstallersForMasterDrive(
            hostWorkspacePath: hostWorkspacePath,
            extraSearchRoot: altRoot,
            extraURLs: savedLocalInstallerPaths.map { URL(fileURLWithPath: $0) }
        )
        async let liveTask = librarySyncService.scanLiveOSImagesForMasterDrive(
            hostWorkspacePath: hostWorkspacePath,
            extraSearchRoot: altRoot
        )
        let (_, insts, lives) = await (disksTask, instTask, liveTask)
        masterInstallers = insts
        masterLiveOSes = lives
    }

    func addCustomInstallerToMasterBuilder() {
        guard requirePermission(.deploySyncAndMasterDrive, action: "building a Master Bench Drive") else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        var types: [UTType] = [.applicationBundle, .diskImage]
        if let pkgType = UTType(filenameExtension: "pkg") { types.append(pkgType) }
        panel.allowedContentTypes = types
        panel.prompt = "Add macOS Installer(s)"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            Task {
                await addLocalInstallerURLs(panel.urls)
                await prepareMasterDriveBuilder()
            }
        }
    }

    func startMasterDriveBuild(
        targetDisk: ConnectedDiskInfo,
        mainVolumeName: String,
        mainFS: MasterMainFSFormat,
        useRemainderForMain: Bool,
        mainExplicitGB: Int,
        installers: [MasterInstallerSlot],
        liveOSes: [MasterLiveOSSlot],
        syncIntelDMGs: Bool,
        syncAppleSiliconIPSWs: Bool,
        syncLocalInstallers: Bool
    ) async {
        guard requirePermission(.deploySyncAndMasterDrive, action: "building a Master Bench Drive") else { return }
        guard targetDisk.isTDMTargetAllowed else {
            statusBanner = targetDisk.safetyBlockReason ?? "Refusing to erase protected disk \(targetDisk.deviceIdentifier)."
            return
        }
        guard !runningTargetDiskIDs.contains(targetDisk.id) else {
            statusBanner = "Disk \(targetDisk.deviceIdentifier) already has an active operation running."
            return
        }
        // Gather sync file pairs from Host Workspace
        var syncPairs: [(relativePath: String, sourcePath: String)] = []
        let fm = FileManager.default
        let hostRoot = URL(fileURLWithPath: hostWorkspacePath, isDirectory: true)

        func collect(_ sub: String, exts: Set<String>, includeJSON: Bool) {
            let dir = hostRoot.appendingPathComponent(sub, isDirectory: true)
            guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
            for u in urls {
                let name = u.lastPathComponent
                if name.hasPrefix(".") || name.hasSuffix(".yes_sync_part") { continue }
                let ext = u.pathExtension.lowercased()
                if exts.contains(ext) {
                    syncPairs.append(("\(sub)/\(name)", u.path))
                    if includeJSON && ext == "dmg" {
                        let jsonURL = u.deletingPathExtension().appendingPathExtension("json")
                        if fm.fileExists(atPath: jsonURL.path) {
                            syncPairs.append(("\(sub)/\(jsonURL.lastPathComponent)", jsonURL.path))
                        }
                    }
                }
            }
        }

        if syncIntelDMGs { collect("imgs", exts: ["dmg"], includeJSON: true) }
        if syncAppleSiliconIPSWs {
            collect("ipsw", exts: ["ipsw"], includeJSON: false)
            collect("ipsw/intel-t2", exts: ["ipsw"], includeJSON: false)
        }
        if syncLocalInstallers { collect("installers", exts: ["app", "pkg", "dmg"], includeJSON: false) }

        do {
            let planURL = try LibrarySyncService.writeMasterDrivePlanTSV(
                mainVolumeName: mainVolumeName,
                mainFS: mainFS,
                useRemainderForMain: useRemainderForMain,
                mainExplicitGB: mainExplicitGB,
                appBundlePath: Bundle.main.bundleURL.path,
                installers: installers,
                liveOSes: liveOSes,
                syncPairs: syncPairs
            )
            showMasterDriveBuilderSheet = false
            await executeEngineJob(
                title: "Master Bench Drive -> \(targetDisk.id)",
                arguments: ["build-master-drive", "--disk", targetDisk.deviceNode, "--plan", planURL.path, "--yes"],
                requiresAdmin: !dryRunMode,
                category: .maintenance,
                resourceKey: "disk:\(targetDisk.id)",
                targetDiskID: targetDisk.id,
                allowConcurrent: true
            )
            try? fm.removeItem(at: planURL)
        } catch {
            statusBanner = "Failed to generate Master Drive plan: \(error.localizedDescription)"
        }
    }

    func runBatchExistingPartitionInstallers(pairs: [(installerPath: String, volumePath: String, label: String)]) async {
        guard requirePermission(.backupAndImageLibrary, action: "flashing batch installers") else { return }
        guard !pairs.isEmpty else { return }
        let protectedRoots = [activeDrivePath, externalDrivePath]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { Self.normalizedFilePath($0) }

        func resolveAllowedParentDisk(for volumePath: String) -> ConnectedDiskInfo? {
            let resolvedVol = Self.normalizedFilePath(volumePath)
            guard !resolvedVol.isEmpty,
                  resolvedVol != "/",
                  !resolvedVol.lowercased().hasPrefix("/system"),
                  !protectedRoots.contains(where: { Self.isPath(resolvedVol, sameOrParentOf: $0) }) else {
                return nil
            }
            // Fail closed: volume must resolve to a discovered, allowed, idle external physical disk (C-07).
            guard let parentDisk = connectedDisks.first(where: { disk in
                disk.volumes.contains(where: { vol in
                    Self.normalizedFilePath(vol.mountPoint).caseInsensitiveCompare(resolvedVol) == .orderedSame
                })
            }) else {
                return nil
            }
            guard parentDisk.isTDMTargetAllowed && !runningTargetDiskIDs.contains(parentDisk.id) else {
                return nil
            }
            return parentDisk
        }

        var seenVolumePaths: Set<String> = []
        var safeResolved: [(pair: (installerPath: String, volumePath: String, label: String), parentDiskID: String)] = []
        for pair in pairs {
            let normVol = Self.normalizedFilePath(pair.volumePath).lowercased()
            guard seenVolumePaths.insert(normVol).inserted else { continue }
            guard let parentDisk = resolveAllowedParentDisk(for: pair.volumePath) else { continue }
            safeResolved.append((pair: pair, parentDiskID: parentDisk.id))
        }
        guard !safeResolved.isEmpty else {
            statusBanner = "Blocked: selected installer target volume(s) are protected, unverified, or busy."
            return
        }
        showBatchInstallersSheet = false

        let distinctDiskIDs = Set(safeResolved.map(\.parentDiskID))
        if safeResolved.count > 1 && distinctDiskIDs.count == safeResolved.count {
            // All target volumes reside on distinct physical disks — dispatch safely as a single-prompt parallel batch.
            let batchItems = safeResolved.map { entry in
                BatchJobRequest(
                    title: "Installer -> \(entry.pair.label)",
                    arguments: [
                        "create-usb",
                        "--installer", entry.pair.installerPath,
                        "--volume", entry.pair.volumePath,
                        "--drive", activeDrivePath,
                        "--yes"
                    ],
                    category: .maintenance,
                    resourceKey: "vol:\(entry.pair.volumePath)",
                    targetDiskID: entry.parentDiskID
                )
            }
            await executeEngineBatch(items: batchItems, requiresAdmin: !dryRunMode)
        } else {
            // One or more volumes share a physical disk — run sequentially and re-verify disk lock before each partition.
            for entry in safeResolved {
                guard let currentDisk = resolveAllowedParentDisk(for: entry.pair.volumePath),
                      !runningTargetDiskIDs.contains(currentDisk.id) else {
                    statusBanner = "Skipped '\(entry.pair.label)': target disk became protected or busy."
                    continue
                }
                await executeEngineJob(
                    title: "Installer -> \(entry.pair.label)",
                    arguments: [
                        "create-usb",
                        "--installer", entry.pair.installerPath,
                        "--volume", entry.pair.volumePath,
                        "--drive", activeDrivePath,
                        "--yes"
                    ],
                    requiresAdmin: !dryRunMode,
                    category: .maintenance,
                    resourceKey: "vol:\(entry.pair.volumePath)",
                    targetDiskID: currentDisk.id,
                    allowConcurrent: true
                )
            }
        }
        await refreshDisks()
    }

    /// 5-second standalone Intel APFS EFI Jumpstart (apfs.efi) embed + Preboot bless repair
    /// Fixes 2013-2017 Non-T2 Intel Macs (e.g. MacBookPro14,2) showing '?' folder / empty Option boot menu.
    func repairIntelBoot(disk: ConnectedDiskInfo, label: String = "Macintosh HD", autoEject: Bool = true) async {
        guard requirePermission(.runRestore, action: "repairing Intel boot partitions") else { return }
        guard disk.isTDMTargetAllowed else {
            statusBanner = disk.safetyBlockReason ?? "Refusing to repair boot on protected disk \(disk.deviceIdentifier)."
            return
        }
        guard !runningTargetDiskIDs.contains(disk.id) else {
            statusBanner = "Disk \(disk.deviceIdentifier) already has an active operation running."
            return
        }
        var args = ["repair-intel-boot", "--disk", disk.deviceNode, "--yes"]
        if !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(contentsOf: ["--label", label])
        }
        if !autoEject {
            args.append("--no-eject")
        }
        await executeEngineJob(
            title: "Repair Intel Boot (apfs.efi) -> \(disk.id)",
            arguments: args,
            requiresAdmin: !dryRunMode,
            category: .maintenance,
            resourceKey: "disk:\(disk.id)",
            targetDiskID: disk.id,
            allowConcurrent: true
        )
    }

    // MARK: - Kernel Panic Log Scanner & Eraser (Intel TDM — Admin-only by default, grantable per user)

    nonisolated static func parsePanicScanOutput(
        diskID: String,
        lines: [String],
        exitCode: Int32 = 0,
        scannedAt: Date = Date()
    ) -> PanicLogScanResult {
        var volumeName = diskID
        var fileVaultLocked = false
        var totalCount = 0
        var bridgeCount = 0
        var stagedCount = 0
        var files: [String] = []
        var firstError: String? = nil

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("PANIC_SCAN_VOLUME=") {
                volumeName = String(line.dropFirst("PANIC_SCAN_VOLUME=".count))
            } else if line.hasPrefix("PANIC_SCAN_LOCKED=") {
                fileVaultLocked = String(line.dropFirst("PANIC_SCAN_LOCKED=".count)) == "1"
            } else if line.hasPrefix("PANIC_SCAN_COUNT=") {
                totalCount = Int(line.dropFirst("PANIC_SCAN_COUNT=".count)) ?? 0
            } else if line.hasPrefix("PANIC_SCAN_BRIDGE=") {
                bridgeCount = Int(line.dropFirst("PANIC_SCAN_BRIDGE=".count)) ?? 0
            } else if line.hasPrefix("PANIC_SCAN_STAGED=") {
                stagedCount = Int(line.dropFirst("PANIC_SCAN_STAGED=".count)) ?? 0
            } else if line.hasPrefix("PANIC_SCAN_FILE=") {
                let rel = String(line.dropFirst("PANIC_SCAN_FILE=".count))
                if !rel.isEmpty { files.append(rel) }
            } else if line.hasPrefix("@@ERROR|") && firstError == nil {
                firstError = String(line.dropFirst("@@ERROR|".count))
            }
        }

        if exitCode != 0 && !fileVaultLocked && firstError == nil {
            firstError = "Panic scan failed (exit \(exitCode))."
        }

        return PanicLogScanResult(
            diskID: diskID,
            volumeName: volumeName,
            totalCount: totalCount,
            bridgeCount: bridgeCount,
            stagedCount: stagedCount,
            files: files,
            fileVaultLocked: fileVaultLocked,
            errorMessage: firstError,
            scannedAt: scannedAt
        )
    }

    func scanTDMPanicLogs(for disks: [ConnectedDiskInfo]) async {
        guard requirePermission(.erasePanicLogs, action: "scanning target Macs for kernel panic logs") else { return }
        guard !isScanningTDMPanics else { return }
        let eligible = Self.deduplicating(
            disks.filter { $0.isTDMTargetAllowed && !runningTargetDiskIDs.contains($0.id) },
            by: \.id
        )
        guard !eligible.isEmpty else {
            statusBanner = "Connect or select at least one eligible Target Disk Mode drive to scan for panic logs."
            return
        }

        isScanningTDMPanics = true
        defer { isScanningTDMPanics = false }

        var scannedCount = 0
        var totalFound = 0
        var lockedCount = 0
        for disk in eligible {
            // Re-check disk lock before each scan and reserve disk.id while scanning (M-08).
            guard !runningTargetDiskIDs.contains(disk.id) else { continue }
            pendingReservedDiskIDs.insert(disk.id)
            defer { pendingReservedDiskIDs.remove(disk.id) }

            let captured = OSAllocatedUnfairLock(initialState: [String]())
            let exitCode = await executor.runBundledEngine(
                arguments: ["scan-panics", "--disk", disk.deviceNode],
                requiresAdmin: false
            ) { event in
                switch event {
                case .rawLine(let text):
                    captured.withLock { $0.append(text) }
                case .error(let msg):
                    captured.withLock { $0.append("@@ERROR|\(msg)") }
                default:
                    break
                }
            }
            let lines = captured.withLock { $0 }
            let result = Self.parsePanicScanOutput(diskID: disk.id, lines: lines, exitCode: exitCode)
            tdmPanicScans[disk.id] = result
            scannedCount += 1
            totalFound += result.totalCount
            if result.fileVaultLocked { lockedCount += 1 }
        }

        if scannedCount == 0 {
            statusBanner = "Skipped panic scan: selected disk(s) became busy with another operation."
        } else if lockedCount > 0 && totalFound == 0 {
            statusBanner = "Panic scan finished: \(lockedCount) disk(s) FileVault-locked (use Erase & Restore to wipe encrypted volumes)."
        } else if totalFound > 0 {
            statusBanner = "Panic scan found \(totalFound) kernel panic artifact(s) across \(scannedCount) target disk(s)."
        } else {
            statusBanner = "Panic scan clean: 0 kernel panic logs found across \(scannedCount) target disk(s)."
        }
    }

    func eraseTDMPanicLogs(
        for disks: [ConnectedDiskInfo],
        clearUnifiedLogs: Bool = false,
        autoEject: Bool = false
    ) async {
        guard requirePermission(.erasePanicLogs, action: "erasing kernel panic logs on Target Disk Mode drives") else { return }
        guard !isErasingTDMPanics else { return }
        let eligible = Self.deduplicating(
            disks.filter {
                $0.isTDMTargetAllowed && !$0.isFileVaultLocked && !runningTargetDiskIDs.contains($0.id)
            },
            by: \.id
        )
        guard !eligible.isEmpty else {
            statusBanner = "Select at least one unlocked Target Disk Mode drive before erasing panic logs."
            return
        }

        isErasingTDMPanics = true
        defer { isErasingTDMPanics = false }

        var batchItems: [BatchJobRequest] = []
        for disk in eligible {
            var args = [
                "erase-panics",
                "--disk", disk.deviceNode,
                "--drive", activeDrivePath,
                "--yes"
            ]
            if let sn = disk.detectedSerialHint?.trimmingCharacters(in: .whitespacesAndNewlines), !sn.isEmpty {
                args += ["--serial", sn]
            }
            if clearUnifiedLogs {
                args.append("--clear-unified-logs")
            }
            args.append(autoEject ? "--eject" : "--no-eject")
            if dryRunMode {
                args.append("--dry-run")
            }
            batchItems.append(
                BatchJobRequest(
                    title: "Erase Panic Logs -> \(disk.deviceIdentifier)",
                    arguments: args,
                    category: .maintenance,
                    resourceKey: "panic:\(disk.id)",
                    targetDiskID: disk.id
                )
            )
        }

        await executeEngineBatch(items: batchItems, requiresAdmin: !dryRunMode)
        await refreshAuditLogs()
        if autoEject && !dryRunMode {
            await refreshDisks()
        } else if !autoEject && !dryRunMode {
            await scanTDMPanicLogs(for: eligible)
        }
    }

    /// Read-only USB CPID:8012 / BDID hardware probe for blank / DFU-wiped Intel T2 Macs.
    /// Identifies the exact Intel Mac model (e.g. `MacBookAir9,1` / `A2179`) without touching the SSD.
    func compatibilityStatus(for image: OSImageItem, on model: IntelMacModel) -> ModelImageCompatibilityStatus {
        ModelImageCompatibilityStatus.evaluate(image: image, model: model)
    }

    func decodeIntelSerialToModel(_ serial: String) async -> (modelID: String, source: String)? {
        guard let hit = await IntelSerialModelDecoder.shared.resolveModel(forSerial: serial) else {
            return nil
        }
        guard intelModels.contains(where: { $0.modelIdentifier == hit.modelID }) else {
            return nil
        }
        return hit
    }

    func rememberConfirmedTDMModel(_ modelID: String, for disk: ConnectedDiskInfo, serial: String? = nil) {
        guard let fp = disk.hardwareFingerprint else { return }
        KnownHardwareCacheService.shared.remember(
            modelIdentifier: modelID,
            macSerial: serial ?? disk.detectedSerialHint,
            ssdSerial: fp.ssdHardwareSerial,
            switchUID: fp.thunderboltSwitchUID,
            source: "Technician Confirmed"
        )
    }

    func copyTDMHardwareFingerprint(for disk: ConnectedDiskInfo) {
        let summary = disk.hardwareFingerprint?.diagnosticSummary
            ?? "Disk: \(disk.deviceNode) (\(disk.mediaName) — \(disk.busProtocol))"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summary, forType: .string)
        statusBanner = "Copied TDM hardware fingerprint for \(disk.deviceIdentifier) to clipboard."
    }

    func probeBlankT2ModelViaUSB() async -> (modelID: String, summary: String)? {
        guard !isProbingBlankT2Model else { return nil }
        isProbingBlankT2Model = true
        defer { isProbingBlankT2Model = false }

        let service = IntelT2DFUService()
        let hits = await service.probeNativeT2USBDFUDevices(catalog: intelT2DFU.models)
        if let first = hits.first, let model = first.matchedModel {
            RecentT2DFUHandoffStore.shared.record(
                RecentT2DFUHandoffRecord(
                    macModelIdentifier: model.macModelIdentifier,
                    iBridgeIdentifier: model.iBridgeIdentifier,
                    marketingName: model.marketingName,
                    aNumber: model.aNumber,
                    ecid: first.ecidHex,
                    sourceLabel: "USB T2 Hardware Probe (BDID \(model.bdidHex))",
                    recordedAt: Date()
                )
            )
            statusBanner = "Identified Blank Intel T2 Mac via USB DFU Probe: \(model.marketingName) (\(model.macModelIdentifier) • \(model.aNumber)) — auto-selected latest compatible macOS!"
            return (model.macModelIdentifier, "\(model.marketingName) (\(model.aNumber))")
        }
        statusBanner = "No Intel T2 Mac detected in USB DFU mode right now. Either plug it in DFU mode briefly for instant hardware ID, or type the bottom-case A-Number (e.g. A2179, A2141)."
        return nil
    }
}

private nonisolated final class SyncCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func reset() { lock.lock(); cancelled = false; lock.unlock() }
}
