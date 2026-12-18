//
//  AppModels.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation

nonisolated enum AppMetadata {
    static let appName = "Yes Restore & Backup"
    static let author = "Muhammad Muzammal Ashraf"
    static let baseVersion = "2.3.2"
    static var version: String {
        if let bundleVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !bundleVer.isEmpty,
           bundleVer.contains("."),
           bundleVer.compare(baseVersion, options: .numeric) == .orderedDescending {
            return bundleVer
        }
        return baseVersion
    }
    static let targetArchitecture = "Intel (x86_64) Only"
}

nonisolated enum AppSection: String, CaseIterable, Identifiable, Sendable {
    case dashboard = "Dashboard"
    case tdmRestore = "Target Disk Restore"
    case appleSilicon = "Apple Silicon (M-Series)"
    case backupAndImages = "Backup & Images"
    case modelRules = "Model Rules"
    case auditHistory = "Audit History"
    case permissions = "Permissions"
    case updates = "App Updates"
    case settings = "Settings & CLI"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.67percent"
        case .tdmRestore: return "bolt.horizontal.circle"
        case .appleSilicon: return "cpu"
        case .backupAndImages: return "externaldrive.badge.plus"
        case .modelRules: return "laptopcomputer"
        case .auditHistory: return "list.bullet.clipboard"
        case .permissions: return "lock.shield"
        case .updates: return "arrow.down.app"
        case .settings: return "terminal"
        }
    }
}

nonisolated enum BackupImagesTab: String, CaseIterable, Identifiable, Sendable {
    case library = "Image Library"
    case capture = "Backup & Capture"
    case masterDownloader = "Master Downloader"
    case installerBuilder = "Installers & USB Builder"

    var id: String { rawValue }
}

nonisolated enum DMGCompressionFormat: String, CaseIterable, Identifiable, Sendable {
    case ulfo = "ULFO"
    case udzo = "UDZO"
    case udro = "UDRO"

    var id: String { rawValue }

    var displayLabel: String {
        switch self {
        case .ulfo: return "ULFO — Fast LZFSE (Recommended)"
        case .udzo: return "UDZO — Legacy zlib (High Sierra–Monterey)"
        case .udro: return "UDRO — Uncompressed Read-Only"
        }
    }
}

// MARK: - Intel Mac Catalog

nonisolated struct IntelModelCatalogFile: Codable, Sendable {
    let app: String
    let author: String
    let schemaVersion: Int
    let architecture: String
    let models: [IntelMacModel]
}

nonisolated struct IntelMacModel: Codable, Identifiable, Hashable, Sendable {
    let modelIdentifier: String
    let marketingName: String
    let family: String
    let year: Int
    let latestOSName: String
    let latestOSMajor: Int
    let hasT2: Bool
    let legacyImageHints: [String]

    var id: String { modelIdentifier }

    var latestOSLabel: String {
        "macOS \(latestOSMajor) \(latestOSName)"
    }
}

// MARK: - OS Disk Image & Manifest

nonisolated struct OSImageManifest: Codable, Hashable, Sendable {
    let app: String?
    let author: String?
    let imageName: String
    let architecture: String
    let osName: String
    let osVersion: String
    let osMajor: Int
    let osBuild: String
    let sealedSnapshotUUID: String
    let compressionFormat: String
    let sourceType: String?
    let asrScanned: Bool
    let sizeBytes: Int64
    let sha256: String
    let createdAt: String
}

nonisolated struct OSImageItem: Identifiable, Hashable, Sendable {
    let id: String
    let fileURL: URL
    let fileName: String
    let sizeBytes: Int64
    let modifiedDate: Date?
    let manifest: OSImageManifest?
    let inferredOSName: String
    let inferredOSMajor: Int
    let isUnusedByCatalog: Bool

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var displayOS: String {
        if let manifest {
            return "macOS \(manifest.osMajor) \(manifest.osName) (\(manifest.osVersion))"
        }
        return inferredOSMajor > 0 ? "macOS \(inferredOSMajor) \(inferredOSName)" : inferredOSName
    }

    var effectiveOSMajor: Int {
        manifest?.osMajor ?? inferredOSMajor
    }

    var isIntelVerified: Bool {
        guard let manifest else { return true }
        return manifest.architecture == "x86_64"
    }
}

// MARK: - Disk & Volume Models

nonisolated struct MountedVolumeInfo: Identifiable, Hashable, Sendable {
    let id: String
    let deviceIdentifier: String
    let deviceNode: String
    let volumeName: String
    let mountPoint: String
    let fileSystem: String
    let sizeBytes: Int64
    let freeBytes: Int64
    let detectedOSVersion: String?
    let detectedOSBuild: String?
    let isIntelSystemVolume: Bool
    let isOOBEReady: Bool
    let hasMDMProfile: Bool
    let detectedModelHint: String?
    let detectedSerialHint: String?

    init(
        id: String,
        deviceIdentifier: String,
        deviceNode: String,
        volumeName: String,
        mountPoint: String,
        fileSystem: String,
        sizeBytes: Int64,
        freeBytes: Int64,
        detectedOSVersion: String?,
        detectedOSBuild: String?,
        isIntelSystemVolume: Bool,
        isOOBEReady: Bool = true,
        hasMDMProfile: Bool = false,
        detectedModelHint: String? = nil,
        detectedSerialHint: String? = nil
    ) {
        self.id = id
        self.deviceIdentifier = deviceIdentifier
        self.deviceNode = deviceNode
        self.volumeName = volumeName
        self.mountPoint = mountPoint
        self.fileSystem = fileSystem
        self.sizeBytes = sizeBytes
        self.freeBytes = freeBytes
        self.detectedOSVersion = detectedOSVersion
        self.detectedOSBuild = detectedOSBuild
        self.isIntelSystemVolume = isIntelSystemVolume
        self.isOOBEReady = isOOBEReady
        self.hasMDMProfile = hasMDMProfile
        self.detectedModelHint = detectedModelHint
        self.detectedSerialHint = detectedSerialHint
    }

    var usedBytes: Int64 {
        max(0, sizeBytes - freeBytes)
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var formattedFree: String {
        ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
    }
}

nonisolated struct ConnectedDiskInfo: Identifiable, Hashable, Sendable {
    let id: String
    let deviceIdentifier: String
    let deviceNode: String
    let mediaName: String
    let sizeBytes: Int64
    let busProtocol: String
    let isInternal: Bool
    let isRemovable: Bool
    let isDiskImage: Bool
    let isBootDisk: Bool
    let isImagingDrive: Bool
    let smartStatus: String
    let volumes: [MountedVolumeInfo]
    let isFileVaultLocked: Bool
    let encryptedVolumeCount: Int

    init(
        id: String,
        deviceIdentifier: String,
        deviceNode: String,
        mediaName: String,
        sizeBytes: Int64,
        busProtocol: String,
        isInternal: Bool,
        isRemovable: Bool,
        isDiskImage: Bool,
        isBootDisk: Bool,
        isImagingDrive: Bool,
        smartStatus: String,
        volumes: [MountedVolumeInfo],
        isFileVaultLocked: Bool = false,
        encryptedVolumeCount: Int = 0
    ) {
        self.id = id
        self.deviceIdentifier = deviceIdentifier
        self.deviceNode = deviceNode
        self.mediaName = mediaName
        self.sizeBytes = sizeBytes
        self.busProtocol = busProtocol
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isDiskImage = isDiskImage
        self.isBootDisk = isBootDisk
        self.isImagingDrive = isImagingDrive
        self.smartStatus = smartStatus
        self.volumes = volumes
        self.isFileVaultLocked = isFileVaultLocked
        self.encryptedVolumeCount = encryptedVolumeCount
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var isThunderbolt: Bool {
        busProtocol.localizedCaseInsensitiveContains("thunderbolt")
    }

    var hasSMARTWarning: Bool {
        smartStatus.localizedCaseInsensitiveContains("fail")
    }

    var hasMDMProfile: Bool {
        volumes.contains(where: { $0.hasMDMProfile })
    }

    var detectedModelHint: String? {
        volumes.compactMap(\.detectedModelHint).first
    }

    var detectedSerialHint: String? {
        volumes.compactMap(\.detectedSerialHint).first
    }

    var detectedOSDescription: String? {
        guard let vol = volumes.first(where: { $0.detectedOSVersion != nil }),
              let ver = vol.detectedOSVersion else { return nil }
        return "macOS \(ver)\(vol.detectedOSBuild.map { " (\($0))" } ?? "")"
    }

    var safetyBlockReason: String? {
        if isBootDisk {
            return "Protected: Host Mac Boot Disk"
        }
        if isInternal {
            return "Protected: Host Mac Internal Disk"
        }
        if isImagingDrive {
            return "Protected: Active Imaging Drive"
        }
        if isDiskImage {
            return "Virtual Disk Image (Not a Physical Target)"
        }
        return nil
    }

    var isTDMTargetAllowed: Bool {
        safetyBlockReason == nil
    }
}

// MARK: - Mixed-Model TDM Restore Assignment & Options

nonisolated struct TDMTargetAssignment: Sendable {
    let disk: ConnectedDiskInfo
    let model: IntelMacModel?
    let overrideImage: OSImageItem?
    let serialOverride: String?
    let forceEraseLocked: Bool
}

nonisolated struct TDMRestoreOptions: Sendable {
    var verifyChecksum: Bool = false
    var autoEject: Bool = true
    var renameToMacintoshHD: Bool = true
    var notes: String = ""
}

// MARK: - Free-Space Guard, Storage Breakdown & Saved Job Logs

nonisolated struct DriveSpaceReport: Sendable {
    let drivePath: String
    let isMounted: Bool
    let availableBytes: Int64
    let totalBytes: Int64
    let requiredBytes: Int64

    var hasEnoughSpace: Bool {
        isMounted && availableBytes >= requiredBytes
    }

    var deficitBytes: Int64 {
        max(0, requiredBytes - availableBytes)
    }

    var formattedAvailable: String {
        ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file)
    }

    var formattedRequired: String {
        ByteCountFormatter.string(fromByteCount: requiredBytes, countStyle: .file)
    }

    var formattedTotal: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var formattedDeficit: String {
        ByteCountFormatter.string(fromByteCount: deficitBytes, countStyle: .file)
    }
}

nonisolated struct DriveStorageBreakdown: Sendable {
    let drivePath: String
    let isMounted: Bool
    let totalBytes: Int64
    let availableBytes: Int64
    let activeImagesBytes: Int64
    let unusedImagesBytes: Int64
    let staleStagingBytes: Int64
    let staleStagingURLs: [URL]

    var usedBytes: Int64 {
        max(0, totalBytes - availableBytes)
    }

    var otherUsedBytes: Int64 {
        max(0, usedBytes - activeImagesBytes - unusedImagesBytes - staleStagingBytes)
    }

    var hasStaleStagingFiles: Bool {
        !staleStagingURLs.isEmpty
    }

    var formattedTotal: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var formattedAvailable: String {
        ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file)
    }

    var formattedActiveImages: String {
        ByteCountFormatter.string(fromByteCount: activeImagesBytes, countStyle: .file)
    }

    var formattedUnusedImages: String {
        ByteCountFormatter.string(fromByteCount: unusedImagesBytes, countStyle: .file)
    }

    var formattedStaleStaging: String {
        ByteCountFormatter.string(fromByteCount: staleStagingBytes, countStyle: .file)
    }
}

nonisolated struct SavedJobLogFile: Identifiable, Hashable, Sendable {
    let id: String
    let fileURL: URL
    let fileName: String
    let modifiedDate: Date
    let sizeBytes: Int64

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

// MARK: - Master Image Downloader Feed ("Hello"-Screen Restore DMGs)

nonisolated struct MasterImageFeedCatalog: Codable, Sendable {
    let name: String?
    let updatedAt: String?
    let images: [MasterImageFeedItem]
}

nonisolated struct MasterImageFeedItem: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let osName: String
    let osVersion: String
    let osMajor: Int
    let osBuild: String?
    let fileName: String
    let downloadURL: String
    let sizeBytes: Int64?
    let sha256: String?
    let notes: String?
    let cleanOOBE: Bool?

    var formattedSize: String {
        guard let bytes = sizeBytes, bytes > 0 else { return "Master DMG" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var displayLabel: String {
        osMajor > 0 ? "macOS \(osMajor) \(osName) (\(osVersion))" : "\(osName) \(osVersion)"
    }
}

// MARK: - Official Apple & Local macOS Installers

nonisolated enum InstallerSourceKind: String, Hashable, Sendable {
    case appleCatalog = "APPLE CATALOG"
    case applicationsFolder = "IN /APPLICATIONS"
    case localApp = "LOCAL .APP"
    case localPkg = "LOCAL .PKG"
    case localDMG = "LOCAL .DMG"
}

nonisolated enum ExternalInstallMode: String, CaseIterable, Identifiable, Sendable {
    case prepareAndLaunchGUI = "Prepare Drive + Open Installer"
    case bootableExternalDrive = "Bootable External Drive"
    case directStartOSInstall = "Direct CLI (startosinstall)"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .prepareAndLaunchGUI:
            return "Erases external drive to APFS (GPT) and opens Apple's official Install macOS app so you can install cleanly onto the external hard drive (works with SIP enabled on Apple Silicon & Intel)."
        case .bootableExternalDrive:
            return "Writes a full bootable macOS installer onto an external hard drive or single partition (works for ANY macOS version — even older installers like Monterey on Apple Silicon)."
        case .directStartOSInstall:
            return "Erases external drive to APFS (GPT) and runs headless startosinstall --volume directly (requires SIP to allow --volume or macOS Recovery)."
        }
    }
}

nonisolated struct OfficialInstallerItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let version: String
    let build: String
    let sizeBytes: Int64
    let osName: String
    let osMajor: Int
    let isInstalledLocally: Bool
    let localAppPath: String?
    let sourceKind: InstallerSourceKind
    let isUserAddedLocal: Bool

    init(
        id: String,
        title: String,
        version: String,
        build: String,
        sizeBytes: Int64,
        osName: String,
        osMajor: Int,
        isInstalledLocally: Bool,
        localAppPath: String?,
        sourceKind: InstallerSourceKind = .appleCatalog,
        isUserAddedLocal: Bool = false
    ) {
        self.id = id
        self.title = title
        self.version = version
        self.build = build
        self.sizeBytes = sizeBytes
        self.osName = osName
        self.osMajor = osMajor
        self.isInstalledLocally = isInstalledLocally
        self.localAppPath = localAppPath
        self.sourceKind = sourceKind
        self.isUserAddedLocal = isUserAddedLocal
    }

    var formattedSize: String {
        sizeBytes > 0 ? ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) : "Full Installer"
    }
}

// MARK: - Audit History & Filters

nonisolated enum AuditStatusFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case passed = "Passed"
    case failed = "Failed"

    var id: String { rawValue }
}

nonisolated enum AuditModeFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All Modes"
    case tdm = "TDM"
    case recovery = "Recovery"
    case backup = "Backup"

    var id: String { rawValue }
}

nonisolated enum AuditDateFilter: String, CaseIterable, Identifiable, Sendable {
    case allTime = "All Time"
    case today = "Today"
    case last7Days = "Last 7 Days"
    case last30Days = "Last 30 Days"

    var id: String { rawValue }
}

nonisolated struct AuditSummaryStats: Sendable {
    let totalCount: Int
    let todayCount: Int
    let successCount: Int
    let passRatePercent: Double
    let averageDurationSeconds: Int

    var formattedAverageDuration: String {
        let mins = averageDurationSeconds / 60
        let secs = averageDurationSeconds % 60
        return "\(mins)m \(secs)s"
    }
}

nonisolated struct AuditLogEntry: Identifiable, Hashable, Sendable {
    let id: UUID
    let timestamp: String
    let mode: String
    let serial: String
    let modelID: String
    let modelName: String
    let cpu: String
    let ramGB: String
    let ssd: String
    let smart: String
    let batteryCycles: String
    let image: String
    let osLabel: String
    let durationSeconds: Int
    let status: String
    let notes: String

    var formattedDuration: String {
        let mins = durationSeconds / 60
        let secs = durationSeconds % 60
        return "\(mins)m \(secs)s"
    }

    var isSuccess: Bool {
        status.uppercased() == "SUCCESS"
    }

    var parsedDate: Date? {
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: timestamp) { return d }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: timestamp) { return d }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df.date(from: timestamp)
    }
}

// MARK: - Preflight & Task Progress (Multi-Mac Parallel Queue across Restore, Backup & Download)

nonisolated enum CheckSeverity: Sendable {
    case ok
    case warning
    case error
}

nonisolated struct PreflightCheckItem: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let detail: String
    let severity: CheckSeverity
}

nonisolated enum JobCategory: String, Sendable {
    case tdmRestore
    case backup
    case download
    case maintenance
}

nonisolated struct ActiveJobState: Sendable {
    var id: UUID = UUID()
    var title: String = ""
    var currentStep: String = ""
    var progress: Double = 0
    var isRunning: Bool = false
    var isDryRun: Bool = false
    var lastResultMessage: String?
    var didFail: Bool = false
    var startedAt: Date?
    var completedAt: Date?
    var savedLogURL: URL?

    nonisolated func formattedElapsed(now: Date = Date()) -> String {
        guard let startedAt else { return "0s" }
        let end = isRunning ? now : (completedAt ?? now)
        let seconds = max(0, Int(end.timeIntervalSince(startedAt)))
        return Self.formatSeconds(seconds)
    }

    nonisolated func formattedETA(now: Date = Date()) -> String? {
        guard isRunning, let startedAt, progress >= 0.08, progress < 0.99 else { return nil }
        let elapsed = now.timeIntervalSince(startedAt)
        guard elapsed >= 2 else { return nil }
        let totalEstimated = elapsed / progress
        let remaining = max(1, Int(totalEstimated - elapsed))
        return "~\(Self.formatSeconds(remaining)) left"
    }

    nonisolated static func formatSeconds(_ totalSeconds: Int) -> String {
        let hrs = totalSeconds / 3600
        let mins = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hrs > 0 {
            return String(format: "%dh %02dm %02ds", hrs, mins, secs)
        }
        if mins > 0 {
            return "\(mins)m \(secs)s"
        }
        return "\(secs)s"
    }
}

nonisolated struct ConsoleLine: Identifiable, Hashable, Sendable {
    let id: Int
    let text: String
}

nonisolated struct ParallelJobState: Identifiable, Sendable {
    let id: UUID
    let category: JobCategory
    let resourceKey: String?
    let targetDiskID: String?
    var title: String
    var currentStep: String
    var progress: Double
    var isRunning: Bool
    var isDryRun: Bool
    var didFail: Bool
    var lastResultMessage: String?
    var startedAt: Date
    var completedAt: Date?
    var consoleLines: [ConsoleLine]
    var savedLogURL: URL?

    nonisolated func asActiveJobState() -> ActiveJobState {
        ActiveJobState(
            id: id,
            title: title,
            currentStep: currentStep,
            progress: progress,
            isRunning: isRunning,
            isDryRun: isDryRun,
            lastResultMessage: lastResultMessage,
            didFail: didFail,
            startedAt: startedAt,
            completedAt: completedAt,
            savedLogURL: savedLogURL
        )
    }
}

// MARK: - Permission Manager Models

nonisolated enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case fullDiskAccess
    case removableVolumes
    case notifications
    case adminAutomation
    case cliExecutables
    case imagingDriveWritable

    var id: String { rawValue }
}

nonisolated enum PermissionGrantState: String, Sendable {
    case granted = "Granted"
    case notDetermined = "Not Requested"
    case actionRequired = "Action Required"
    case unavailable = "Unavailable"
}

nonisolated struct ManagedPermissionItem: Identifiable, Sendable {
    let id: PermissionKind
    let title: String
    let subtitle: String
    let detail: String
    let state: PermissionGrantState
    let systemSettingsURL: String?
    let canRequestDirectly: Bool
    let canAutoFix: Bool
}

// MARK: - Auto App Updater Models

nonisolated enum UpdateCheckFrequency: String, CaseIterable, Identifiable, Sendable {
    case onLaunch = "Every Launch"
    case daily = "Daily"
    case weekly = "Weekly"
    case manual = "Manual Only"

    var id: String { rawValue }

    var intervalSeconds: TimeInterval? {
        switch self {
        case .onLaunch: return 0
        case .daily: return 86_400
        case .weekly: return 604_800
        case .manual: return nil
        }
    }
}

nonisolated struct AppUpdateManifest: Codable, Hashable, Sendable {
    let version: String
    let build: String?
    let releaseNotes: String?
    let downloadURL: String
    let sha256: String?
    let publishedAt: String?
    let minimumMacOS: String?
}

nonisolated struct AppUpdateRelease: Identifiable, Hashable, Sendable {
    var id: String { "\(version)-\(sourceLabel)" }
    let version: String
    let build: String
    let releaseNotes: String
    let downloadURL: URL
    let expectedSHA256: String?
    let publishedAt: String?
    let sourceLabel: String
    let isLocalBundle: Bool
}

nonisolated enum UpdateStatus: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case updateAvailable(AppUpdateRelease)
    case downloading(progress: Double, version: String)
    case verifying(version: String)
    case installing(version: String)
    case readyToRelaunch(version: String)
    case failed(String)
}
