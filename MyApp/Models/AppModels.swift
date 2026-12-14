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
    static let baseVersion = "2.0.0"
    static var version: String {
        if let bundleVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !bundleVer.isEmpty,
           bundleVer.contains(".") {
            return bundleVer
        }
        return baseVersion
    }
    static let targetArchitecture = "Intel (x86_64) Only"
}

nonisolated enum AppSection: String, CaseIterable, Identifiable, Sendable {
    case dashboard = "Dashboard"
    case tdmRestore = "Target Disk Restore"
    case backupAndImages = "Backup & Images"
    case modelRules = "Intel Model Rules"
    case auditHistory = "Audit History"
    case permissions = "Permissions"
    case updates = "App Updates"
    case settings = "Settings & CLI"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.67percent"
        case .tdmRestore: return "bolt.horizontal.circle"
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
    case downloader = "macOS Downloader"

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

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var isThunderbolt: Bool {
        busProtocol.localizedCaseInsensitiveContains("thunderbolt")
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

// MARK: - Official Apple Installer Downloader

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

    var formattedSize: String {
        sizeBytes > 0 ? ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) : "Full Installer"
    }
}

// MARK: - Audit History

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
}

// MARK: - Preflight & Task Progress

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

nonisolated struct ActiveJobState: Sendable {
    var title: String = ""
    var currentStep: String = ""
    var progress: Double = 0
    var isRunning: Bool = false
    var isDryRun: Bool = false
    var lastResultMessage: String?
    var didFail: Bool = false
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
