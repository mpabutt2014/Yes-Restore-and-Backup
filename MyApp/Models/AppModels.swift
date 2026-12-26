//
//  AppModels.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation
import Observation
import os

nonisolated enum AppMetadata {
    static let appName = "Yes Restore & Backup"
    static let author = "Muhammad Muzammal Ashraf"
    static let baseVersion = "3.2.0"
    static var version: String {
        if let bundleVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !bundleVer.isEmpty,
           bundleVer.contains("."),
           bundleVer.compare(baseVersion, options: .numeric) == .orderedDescending {
            return bundleVer
        }
        return baseVersion
    }
    static let targetArchitecture = "Universal — Intel (TDM + T2 DFU) & Apple Silicon (M1–M5)"
}

nonisolated enum AppSection: String, CaseIterable, Identifiable, Sendable {
    case dashboard = "Dashboard"
    case tdmRestore = "Intel TDM Restore"
    case intelT2DFU = "Intel T2 DFU"
    case appleSilicon = "Apple Silicon (M-Series)"
    case restoreImages = "Restore Images"
    case backupAndImages = "Backup & Images"
    case modelRules = "Model Rules"
    case auditHistory = "Audit History"
    case userManagement = "User Management"
    case permissions = "Permissions"
    case updates = "App Updates"
    case settings = "Settings & CLI"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.67percent"
        case .tdmRestore: return "bolt.horizontal.circle"
        case .intelT2DFU: return "cpu.fill"
        case .appleSilicon: return "cpu"
        case .restoreImages: return "opticaldiscdrive.fill"
        case .backupAndImages: return "externaldrive.badge.plus"
        case .modelRules: return "laptopcomputer"
        case .auditHistory: return "list.bullet.clipboard"
        case .userManagement: return "person.2.badge.gearshape"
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

    /// Minimum supported macOS major/minor floor to prevent restoring an older macOS onto newer Intel hardware.
    var minSupportedOSMinorVersion: (major: Int, minor: Int, label: String) {
        if year >= 2020 {
            return (10, 15, "macOS 10.15 Catalina")
        }
        if year == 2019 {
            // Late-2019 16-inch MBP (MacBookPro16,1 / MacBookPro16,4 5600M) and MacPro7,1 shipped with Catalina 10.15
            if modelIdentifier == "MacBookPro16,1" || modelIdentifier == "MacBookPro16,4" || modelIdentifier == "MacPro7,1" {
                return (10, 15, "macOS 10.15 Catalina")
            }
            return (10, 14, "macOS 10.14 Mojave")
        }
        if year == 2018 {
            // Oct 2018 MacBook Air Retina (MacBookAir8,1) and Mac mini (Macmini8,1) shipped with Mojave 10.14.1
            if modelIdentifier == "MacBookAir8,1" || modelIdentifier == "Macmini8,1" {
                return (10, 14, "macOS 10.14 Mojave")
            }
            return (10, 13, "macOS 10.13 High Sierra")
        }
        if modelIdentifier == "iMacPro1,1" {
            // Dec 2017 iMac Pro shipped with High Sierra 10.13.2
            return (10, 13, "macOS 10.13 High Sierra")
        }
        return (10, 12, "macOS 10.12 Sierra")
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

nonisolated enum ImageMatchQuality: Equatable, Sendable {
    case customOverride
    case exactCeiling
    case latestAvailableFallback
    case legacyHint
    case osNameMatch
}

nonisolated struct ResolvedImageMatch: Equatable, Sendable {
    let image: OSImageItem
    let quality: ImageMatchQuality
}

/// Zero-Prohibitory-Sign (⊘) OS compatibility status for a target Intel Mac model vs a chosen DMG image.
nonisolated enum ModelImageCompatibilityStatus: Equatable, Sendable {
    case compatible
    case incompatibleOS(
        imageMajor: Int,
        imageName: String,
        modelID: String,
        maxOSMajor: Int,
        maxOSName: String
    )
    case tooOldOS(
        imageVersion: String,
        imageName: String,
        modelID: String,
        minOSLabel: String
    )

    var isIncompatible: Bool {
        switch self {
        case .compatible: return false
        case .incompatibleOS, .tooOldOS: return true
        }
    }

    var warningMessage: String? {
        switch self {
        case .compatible:
            return nil
        case let .incompatibleOS(imageMajor, imageName, modelID, maxOSMajor, maxOSName):
            return "Incompatible OS: \(modelID) supports up to macOS \(maxOSMajor) \(maxOSName). Restoring \(imageName) (macOS \(imageMajor)) will fail to boot with a Prohibitory Symbol (⊘)."
        case let .tooOldOS(imageVersion, imageName, modelID, minOSLabel):
            return "OS Too Old for Hardware: \(modelID) requires at least \(minOSLabel). Restoring \(imageName) (macOS \(imageVersion)) will fail to boot with a Prohibitory Symbol (⊘)."
        }
    }

    static func evaluate(image: OSImageItem, model: IntelMacModel) -> ModelImageCompatibilityStatus {
        let imgMajor = image.effectiveOSMajor
        guard imgMajor > 0, model.latestOSMajor > 0 else { return .compatible }
        if imgMajor > model.latestOSMajor {
            return .incompatibleOS(
                imageMajor: imgMajor,
                imageName: image.fileName,
                modelID: model.modelIdentifier,
                maxOSMajor: model.latestOSMajor,
                maxOSName: model.latestOSName
            )
        }
        // Check minimum OS floor (e.g., 10.13/10.14 on 2019-2020 T2 Macs)
        let minFloor = model.minSupportedOSMinorVersion
        let imgMinor = parseMinorVersion(from: image)
        if imgMajor < minFloor.major || (imgMajor == minFloor.major && imgMinor >= 0 && imgMinor < minFloor.minor) {
            let verStr = image.manifest?.osVersion ?? (imgMinor >= 0 ? "\(imgMajor).\(imgMinor)" : "\(imgMajor)")
            return .tooOldOS(
                imageVersion: verStr,
                imageName: image.fileName,
                modelID: model.modelIdentifier,
                minOSLabel: minFloor.label
            )
        }
        return .compatible
    }

    private static func parseMinorVersion(from image: OSImageItem) -> Int {
        if let ver = image.manifest?.osVersion {
            let parts = ver.split(separator: ".")
            if parts.count >= 2, let minor = Int(parts[1]) {
                return minor
            }
        }
        let lc = image.fileName.lowercased()
        if lc.contains("10.15") || lc.contains("catalina") { return 15 }
        if lc.contains("10.14") || lc.contains("mojave") { return 14 }
        if lc.contains("10.13") || lc.contains("highsierra") || lc.contains("high_sierra") { return 13 }
        if lc.contains("10.12") || lc.contains("sierra") { return 12 }
        return -1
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
    let detectedModelSource: String?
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
        detectedModelSource: String? = nil,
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
        self.detectedModelSource = detectedModelSource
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
    let hardwareDetectedModelHint: String?
    let hardwareDetectedModelSource: String?
    let hardwareDetectedSerialHint: String?
    let hardwareFingerprint: TDMHardwareFingerprint?
    let hardwareCandidateResolution: TDMHardwareCandidateResolution?
    let usbLinkSpeed: USBLinkSpeedInfo?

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
        encryptedVolumeCount: Int = 0,
        hardwareDetectedModelHint: String? = nil,
        hardwareDetectedModelSource: String? = nil,
        hardwareDetectedSerialHint: String? = nil,
        hardwareFingerprint: TDMHardwareFingerprint? = nil,
        hardwareCandidateResolution: TDMHardwareCandidateResolution? = nil,
        usbLinkSpeed: USBLinkSpeedInfo? = nil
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
        self.hardwareDetectedModelHint = hardwareDetectedModelHint
        self.hardwareDetectedModelSource = hardwareDetectedModelSource
        self.hardwareDetectedSerialHint = hardwareDetectedSerialHint
        self.hardwareFingerprint = hardwareFingerprint
        self.hardwareCandidateResolution = hardwareCandidateResolution
        self.usbLinkSpeed = usbLinkSpeed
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
        if let volHint = volumes.compactMap(\.detectedModelHint).first {
            return volHint
        }
        return hardwareDetectedModelHint
    }

    var detectedModelSource: String? {
        if let vol = volumes.first(where: { $0.detectedModelHint != nil }) {
            return vol.detectedModelSource ?? "macOS Volume"
        }
        return hardwareDetectedModelSource
    }

    var detectedSerialHint: String? {
        if let volSN = volumes.compactMap(\.detectedSerialHint).first {
            return volSN
        }
        return hardwareDetectedSerialHint
    }

    var hasInstalledOS: Bool {
        volumes.contains(where: { $0.detectedOSVersion != nil })
    }

    var detectionConfidenceTier: TDMDetectionConfidenceTier {
        if detectedModelHint != nil {
            return .verifiedExact
        }
        return hardwareCandidateResolution?.tier ?? .unknownExternal
    }

    /// True when the blank SSD's hardware group spans multiple max macOS ceilings
    /// (e.g., APxxxxM = Air Sonoma 14 vs Pro Sequoia 15) and needs 1-click confirmation or serial scan.
    var requiresModelConfirmation: Bool {
        detectedModelHint == nil && (
            detectionConfidenceTier == .hardwareAmbiguousOS ||
            detectionConfidenceTier == .unknownExternal
        )
    }

    var narrowedCandidateModelIDs: [String] {
        hardwareCandidateResolution?.candidateModelIDs ?? []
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
    case intelT2DFU = "Intel T2 DFU"
    case appleSiliconDFU = "M-Series DFU"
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

nonisolated struct AuditOperatorStats: Identifiable, Hashable, Sendable {
    var id: String { operatorName }
    let operatorName: String
    let totalCount: Int
    let todayCount: Int
    let successCount: Int
    let passRatePercent: Double
}

private nonisolated enum AuditDateParser {
    private final class Formatters: @unchecked Sendable {
        let isoFrac: ISO8601DateFormatter
        let iso: ISO8601DateFormatter
        let posix: DateFormatter

        init() {
            isoFrac = ISO8601DateFormatter()
            isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

            iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]

            posix = DateFormatter()
            posix.locale = Locale(identifier: "en_US_POSIX")
            posix.timeZone = TimeZone(secondsFromGMT: 0)
            posix.dateFormat = "yyyy-MM-dd HH:mm:ss"
        }
    }

    private static let lock = OSAllocatedUnfairLock(initialState: Formatters())

    static func parse(_ timestamp: String) -> Date? {
        lock.withLock { fmt in
            if let d = fmt.isoFrac.date(from: timestamp) { return d }
            if let d = fmt.iso.date(from: timestamp) { return d }
            return fmt.posix.date(from: timestamp)
        }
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
        AuditDateParser.parse(timestamp)
    }

    /// Extracts the technician username from `Operator=<username>` stamped in `notes`.
    var parsedOperator: String? {
        for segment in notes.components(separatedBy: "|") {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("Operator=") {
                let name = String(trimmed.dropFirst("Operator=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    return name
                }
            }
        }
        return nil
    }

    /// Returns `notes` with the `Operator=<username>` metadata segment stripped for clean display.
    var notesWithoutOperator: String {
        let kept = notes.components(separatedBy: "|").compactMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("Operator=") else { return nil }
            return trimmed
        }
        return kept.joined(separator: " | ")
    }
}

// MARK: - Multi-Mac Completion Ready-to-Unplug Banner & USB Link Telemetry

nonisolated struct CompletedDeviceBannerItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let deviceLabel: String
    let modeLabel: String
    let detail: String
    let succeeded: Bool
    let completedAt: Date

    init(
        id: UUID = UUID(),
        deviceLabel: String,
        modeLabel: String,
        detail: String,
        succeeded: Bool,
        completedAt: Date = Date()
    ) {
        self.id = id
        self.deviceLabel = deviceLabel
        self.modeLabel = modeLabel
        self.detail = detail
        self.succeeded = succeeded
        self.completedAt = completedAt
    }
}

nonisolated struct USBLinkSpeedInfo: Equatable, Hashable, Sendable {
    let speedMbps: Int
    let label: String
    let isSlowUSB2: Bool

    static func fromMbps(_ mbps: Int) -> USBLinkSpeedInfo {
        switch mbps {
        case ..<15:
            return USBLinkSpeedInfo(speedMbps: mbps, label: "USB 1.1 (\(mbps) Mb/s)", isSlowUSB2: true)
        case 15...480:
            return USBLinkSpeedInfo(speedMbps: mbps, label: "USB 2.0 (480 Mb/s)", isSlowUSB2: true)
        case 481...5_000:
            return USBLinkSpeedInfo(speedMbps: mbps, label: "USB 3.0 (5 Gb/s)", isSlowUSB2: false)
        case 5_001...10_000:
            return USBLinkSpeedInfo(speedMbps: mbps, label: "USB 3.2 (10 Gb/s)", isSlowUSB2: false)
        case 10_001...20_000:
            return USBLinkSpeedInfo(speedMbps: mbps, label: "USB 3.2x2 (20 Gb/s)", isSlowUSB2: false)
        default:
            return USBLinkSpeedInfo(speedMbps: mbps, label: "Thunderbolt / USB4 (\(mbps / 1000) Gb/s)", isSlowUSB2: false)
        }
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
    var throughputMBps: Double? = nil

    var formattedThroughput: String? {
        guard let mbps = throughputMBps, mbps >= 0.5 else { return nil }
        if mbps >= 1000 {
            return String(format: "%.2f GB/s", mbps / 1000.0)
        }
        return String(format: "%.0f MB/s", mbps)
    }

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

nonisolated enum ConsoleLineSeverity: Equatable, Hashable, Sendable {
    case error
    case warning
    case success
    case milestone
    case info

    private static let milestoneRegex: NSRegularExpression? = try? NSRegularExpression(pattern: #"\[[0-9]+/[0-9]+\]"#)

    nonisolated static func classify(_ text: String) -> ConsoleLineSeverity {
        let upper = text.uppercased()
        if text.contains("[ERROR]")
            || upper.contains("FAILED")
            || text.contains("AMRestoreErrorDomain")
            || text.contains("❌")
            || text.localizedCaseInsensitiveContains("error:") {
            return .error
        }
        if text.contains("[WARN]")
            || upper.contains("WARNING")
            || text.contains("⚠️") {
            return .warning
        }
        if text.contains("[DONE]")
            || text.contains("[OK]")
            || text.contains("✅")
            || text.localizedCaseInsensitiveContains("succeeded")
            || text.localizedCaseInsensitiveContains("completed successfully") {
            return .success
        }
        if text.hasPrefix("===")
            || text.contains("[STEP ")
            || text.hasPrefix("[DRY-RUN]")
            || (milestoneRegex?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil) {
            return .milestone
        }
        return .info
    }
}

nonisolated struct ConsoleLine: Identifiable, Hashable, Sendable {
    let id: Int
    let text: String
    let severity: ConsoleLineSeverity

    nonisolated init(id: Int, text: String, severity: ConsoleLineSeverity? = nil) {
        self.id = id
        self.text = text
        self.severity = severity ?? ConsoleLineSeverity.classify(text)
    }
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
    var estimatedTotalBytes: Int64 = 0
    var throughputMBps: Double? = nil
    var ownerRole: AppUserRole = .admin
    var ownerUsername: String = ""
    var targetModelLabel: String? = nil
    var targetSerial: String? = nil
    var hardwareQCSnapshot: HardwareQCSnapshot? = nil
    var portLabel: String? = nil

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
            savedLogURL: savedLogURL,
            throughputMBps: throughputMBps
        )
    }
}

// MARK: - v3.0.0 Barcode Dispatch, Hardware QC Snapshot, Webhook & Persistent Draft Models

nonisolated struct BarcodeDispatchToken: Equatable, Sendable {
    let nonce: UUID
    let serial: String
    let targetSection: AppSection?
    let scannedAt: Date

    nonisolated init(serial: String, targetSection: AppSection? = nil, nonce: UUID = UUID(), scannedAt: Date = Date()) {
        self.nonce = nonce
        self.serial = serial
        self.targetSection = targetSection
        self.scannedAt = scannedAt
    }
}

nonisolated enum HardwareGrade: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case ungraded = "Ungraded"
    case gradeA = "Grade A"
    case gradeB = "Grade B"
    case gradeC = "Grade C"

    var id: String { rawValue }
}

nonisolated struct HardwareIntakeScorecard: Codable, Equatable, Hashable, Sendable {
    var cosmeticGrade: HardwareGrade = .ungraded
    var keyboardOK: Bool = true
    var displayOK: Bool = true
    var portsOK: Bool = true
    var mdmStatus: String = "Unchecked"
    var activationLockStatus: String = "Unchecked"
    var notes: String = ""

    var compactSummary: String {
        var parts: [String] = []
        if cosmeticGrade != .ungraded {
            parts.append(cosmeticGrade.rawValue)
        }
        var hwFlags: [String] = []
        if !keyboardOK { hwFlags.append("KB:Issue") }
        if !displayOK { hwFlags.append("Display:Issue") }
        if !portsOK { hwFlags.append("Ports:Issue") }
        if !hwFlags.isEmpty {
            parts.append(hwFlags.joined(separator: "/"))
        }
        if !mdmStatus.isEmpty && mdmStatus != "Unchecked" {
            parts.append("MDM:\(mdmStatus)")
        }
        if !activationLockStatus.isEmpty && activationLockStatus != "Unchecked" {
            parts.append("ActLock:\(activationLockStatus)")
        }
        return parts.joined(separator: " • ")
    }
}

nonisolated struct HardwareQCSnapshot: Codable, Equatable, Hashable, Sendable {
    let smartStatus: String
    let ssdMediaName: String?
    let ssdCapacityBytes: Int64?
    let batteryCycleCount: Int?
    let batteryMaxCapacityPercent: Int?
    let activationLockSummary: String?
    let capturedAt: Date
    var intakeScorecard: HardwareIntakeScorecard? = nil

    init(
        smartStatus: String,
        ssdMediaName: String?,
        ssdCapacityBytes: Int64?,
        batteryCycleCount: Int?,
        batteryMaxCapacityPercent: Int?,
        activationLockSummary: String?,
        capturedAt: Date,
        intakeScorecard: HardwareIntakeScorecard? = nil
    ) {
        self.smartStatus = smartStatus
        self.ssdMediaName = ssdMediaName
        self.ssdCapacityBytes = ssdCapacityBytes
        self.batteryCycleCount = batteryCycleCount
        self.batteryMaxCapacityPercent = batteryMaxCapacityPercent
        self.activationLockSummary = activationLockSummary
        self.capturedAt = capturedAt
        self.intakeScorecard = intakeScorecard
    }

    var compactSummary: String {
        var parts: [String] = []
        if !smartStatus.isEmpty {
            parts.append("SMART: \(smartStatus)")
        }
        if let pct = batteryMaxCapacityPercent {
            if let cycles = batteryCycleCount {
                parts.append("Battery: \(pct)% (\(cycles) cyc)")
            } else {
                parts.append("Battery: \(pct)%")
            }
        }
        if let lock = activationLockSummary, !lock.isEmpty {
            parts.append("Lock: \(lock)")
        }
        if let intake = intakeScorecard?.compactSummary, !intake.isEmpty {
            parts.append(intake)
        }
        return parts.joined(separator: " • ")
    }
}

nonisolated struct CompletionWebhookConfig: Codable, Equatable, Sendable {
    var isEnabled: Bool
    var endpointURL: String
    var authBearerToken: String
    var includeHardwareQC: Bool
    var autoPrintQRStickerOnSuccess: Bool
    var preferredThermalPrinterName: String

    init(
        isEnabled: Bool,
        endpointURL: String,
        authBearerToken: String,
        includeHardwareQC: Bool,
        autoPrintQRStickerOnSuccess: Bool,
        preferredThermalPrinterName: String = ""
    ) {
        self.isEnabled = isEnabled
        self.endpointURL = endpointURL
        self.authBearerToken = authBearerToken
        self.includeHardwareQC = includeHardwareQC
        self.autoPrintQRStickerOnSuccess = autoPrintQRStickerOnSuccess
        self.preferredThermalPrinterName = preferredThermalPrinterName
    }

    enum CodingKeys: String, CodingKey {
        case isEnabled
        case endpointURL
        case authBearerToken
        case includeHardwareQC
        case autoPrintQRStickerOnSuccess
        case preferredThermalPrinterName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        endpointURL = try c.decodeIfPresent(String.self, forKey: .endpointURL) ?? ""
        authBearerToken = try c.decodeIfPresent(String.self, forKey: .authBearerToken) ?? ""
        includeHardwareQC = try c.decodeIfPresent(Bool.self, forKey: .includeHardwareQC) ?? true
        autoPrintQRStickerOnSuccess = try c.decodeIfPresent(Bool.self, forKey: .autoPrintQRStickerOnSuccess) ?? false
        preferredThermalPrinterName = try c.decodeIfPresent(String.self, forKey: .preferredThermalPrinterName) ?? ""
    }

    static let `default` = CompletionWebhookConfig(
        isEnabled: false,
        endpointURL: "",
        authBearerToken: "",
        includeHardwareQC: true,
        autoPrintQRStickerOnSuccess: false,
        preferredThermalPrinterName: ""
    )

    var hasValidHTTPSURL: Bool {
        let trimmed = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || (scheme == "http" && (url.host == "localhost" || url.host == "127.0.0.1"))),
              url.host != nil else {
            return false
        }
        return true
    }
}

// MARK: - v3.1.0 ECID↔Serial Pairing, Port Labels, Webhook Outbox, OOBE Snapshot & Coverage Matrix

nonisolated struct ECIDSerialMapping: Codable, Equatable, Hashable, Sendable {
    let ecid: String
    let serial: String
    let modelID: String
    let modelName: String
    let updatedAt: Date
}

nonisolated struct TwoStageRefurbTicket: Identifiable, Equatable, Sendable {
    var id: String { serial.isEmpty ? ecid : serial }
    let serial: String
    let ecid: String
    let modelName: String
    let t2Entry: AuditLogEntry?
    let tdmEntry: AuditLogEntry?

    var isFullyCompleted: Bool {
        t2Entry?.isSuccess == true && tdmEntry?.isSuccess == true
    }

    var stageSummary: String {
        switch (t2Entry != nil, tdmEntry != nil) {
        case (true, true): return "BridgeOS DFU + macOS TDM Complete"
        case (true, false): return "Stage 1 Done (BridgeOS DFU) — Ready for TDM"
        case (false, true): return "macOS TDM Restored"
        case (false, false): return "Paired"
        }
    }
}

nonisolated struct WebhookOutboxItem: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let payload: CompletionWebhookPayload
    let endpointURL: String
    let createdAt: Date
    var attemptCount: Int
    var lastError: String

    init(
        id: UUID = UUID(),
        payload: CompletionWebhookPayload,
        endpointURL: String,
        createdAt: Date = Date(),
        attemptCount: Int = 1,
        lastError: String = ""
    ) {
        self.id = id
        self.payload = payload
        self.endpointURL = endpointURL
        self.createdAt = createdAt
        self.attemptCount = attemptCount
        self.lastError = lastError
    }
}

nonisolated struct PanicLogScanResult: Identifiable, Equatable, Sendable {
    let diskID: String
    let volumeName: String
    let totalCount: Int
    let bridgeCount: Int
    let stagedCount: Int
    let files: [String]
    let fileVaultLocked: Bool
    let errorMessage: String?
    let scannedAt: Date

    var id: String { diskID }
    var isClean: Bool { !fileVaultLocked && errorMessage == nil && totalCount == 0 }
}

nonisolated struct OOBEInspectionSnapshot: Equatable, Sendable {
    let hostAddress: String
    let modelName: String
    let serialNumber: String
    let macOSVersion: String
    let fileVaultStatus: String
    let findMyStatus: String
    let mdmStatus: String
    let usersSummary: String
    let batterySummary: String
    let panicLogCount: Int?
    let capturedAt: Date

    init(
        hostAddress: String,
        modelName: String,
        serialNumber: String,
        macOSVersion: String,
        fileVaultStatus: String,
        findMyStatus: String,
        mdmStatus: String,
        usersSummary: String,
        batterySummary: String,
        panicLogCount: Int? = nil,
        capturedAt: Date
    ) {
        self.hostAddress = hostAddress
        self.modelName = modelName
        self.serialNumber = serialNumber
        self.macOSVersion = macOSVersion
        self.fileVaultStatus = fileVaultStatus
        self.findMyStatus = findMyStatus
        self.mdmStatus = mdmStatus
        self.usersSummary = usersSummary
        self.batterySummary = batterySummary
        self.panicLogCount = panicLogCount
        self.capturedAt = capturedAt
    }

    var isCleanForHandoff: Bool {
        !fileVaultStatus.localizedCaseInsensitiveContains("on")
            && !findMyStatus.localizedCaseInsensitiveContains("enabled")
            && !mdmStatus.localizedCaseInsensitiveContains("enrolled")
            && (panicLogCount ?? 0) == 0
    }
}

nonisolated struct GoldenImageCoverageRow: Identifiable, Equatable, Sendable {
    var id: String { "\(platform)-\(modelIdentifier)" }
    let modelIdentifier: String
    let marketingName: String
    let platform: String // "Intel TDM", "Intel T2 DFU", "Apple Silicon DFU"
    let requiredOSLabel: String
    let coveredOffline: Bool
    let matchedFileName: String?
    let signingStatusLabel: String?
    let isSigningWarning: Bool
}

nonisolated struct CompletionWebhookPayload: Codable, Equatable, Sendable {
    let event: String
    let timestamp: String
    let appVersion: String
    let hostMac: String
    let operatorUsername: String
    let action: String
    let status: String
    let modelID: String
    let modelName: String
    let serial: String
    let osName: String
    let osVersion: String
    let targetDisk: String
    let imageFile: String
    let durationSec: Int
    let details: String
    let hardwareQC: HardwareQCSnapshot?
}

/// Persistent TDM workbench draft so switching sidebar tabs never wipes selections,
/// per-disk serials, model overrides, or deliberately unchecked disks.
@Observable
@MainActor
final class TDMRestoreDraftState {
    var selectedDiskIDs: Set<String> = []
    var perDiskModelIDs: [String: String] = [:]
    var perDiskOverrideImageIDs: [String: String] = [:]
    var perDiskSerialInputs: [String: String] = [:]
    var perDiskIntakeScorecards: [String: HardwareIntakeScorecard] = [:]
    var manuallyEditedModelDiskIDs: Set<String> = []
    var knownAutoHandledDiskIDs: Set<String> = []
    var serialInput: String = ""
    var notesInput: String = ""
    var forceCompleteSecurityErase: Bool = false
    var verifyChecksumAfterRestore: Bool = false
    var autoEjectWhenFinished: Bool = true
    var renameToMacintoshHD: Bool = true
    var cleanDataEraseMode: Bool = false
}

/// Persistent Apple Silicon workbench draft across tab switches.
@Observable
@MainActor
final class AppleSiliconDraftState {
    var selectedECIDs: Set<String> = []
    var perECIDSerialInputs: [String: String] = [:]
    var remoteSSHHost: String = ""
    var remoteSSHUser: String = "admin"
    var guideModelID: String = ""
}

/// Persistent Backup & Images workbench draft across tab switches.
@Observable
@MainActor
final class BackupImagesDraftState {
    var selectedSourceVolumeIDs: Set<String> = []
    var backupFileName: String = ""
    var cleanOOBEInImage: Bool = false
    var selectedMasterFeedIDs: Set<String> = []
    var directMasterURL: String = ""
    var directMasterFileName: String = ""
    var directMasterSHA256: String = ""
    var librarySearchText: String = ""
}

/// Persistent Audit History filters across tab switches.
@Observable
@MainActor
final class AuditFilterDraftState {
    var searchText: String = ""
    var selectedStatus: String = "All"
    var selectedCategory: String = "All"
    var selectedOperator: String = "All"
    var selectedDateRange: String = "All Time"
}

/// Persistent Model Rules filters across tab switches.
@Observable
@MainActor
final class ModelRulesDraftState {
    var selectedPlatform: String = "Intel"
    var searchText: String = ""
    var selectedFamily: String = "All"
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


// MARK: - Dual Workspace, Two-Way Image Sync & Master Bench Drive Builder Models (v2.4.0)

nonisolated enum WorkspaceMode: String, CaseIterable, Identifiable, Sendable {
    case hostMac = "Host Mac"
    case externalDrive = "External Drive"

    var id: String { rawValue }
}

nonisolated struct HostWorkspaceStatus: Equatable, Sendable {
    let path: String
    let isInitialized: Bool
    let isAppInApplications: Bool
    let runningFromApplications: Bool
    let dmgCount: Int
    let ipswCount: Int
    let installerCount: Int
    let availableBytes: Int64
    let totalBytes: Int64

    var formattedAvailable: String {
        ByteCountFormatter.string(fromByteCount: max(0, availableBytes), countStyle: .file)
    }

    var formattedTotal: String {
        ByteCountFormatter.string(fromByteCount: max(0, totalBytes), countStyle: .file)
    }
}

nonisolated struct MountedExternalVolumeOption: Identifiable, Hashable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    let availableBytes: Int64
    let totalBytes: Int64
    let hasExistingWorkspace: Bool
    let existingDMGCount: Int
    let existingIPSWCount: Int

    var formattedFree: String {
        ByteCountFormatter.string(fromByteCount: max(0, availableBytes), countStyle: .file)
    }

    var formattedTotal: String {
        ByteCountFormatter.string(fromByteCount: max(0, totalBytes), countStyle: .file)
    }
}

nonisolated enum SyncDirection: String, CaseIterable, Identifiable, Sendable {
    case twoWay = "Two-Way (Host ↔ Drive)"
    case hostToDrive = "Host → External Drive Only"
    case driveToHost = "External Drive → Host Only"

    var id: String { rawValue }
}

nonisolated enum SyncCategory: String, CaseIterable, Identifiable, Sendable {
    case intelDMGs = "Intel macOS DMGs (imgs/)"
    case appleSiliconIPSWs = "Apple Silicon IPSWs (ipsw/)"
    case installers = "Local Installers (installers/)"

    var id: String { rawValue }

    var subfolderName: String {
        switch self {
        case .intelDMGs: return "imgs"
        case .appleSiliconIPSWs: return "ipsw"
        case .installers: return "installers"
        }
    }
}

nonisolated enum SyncActionKind: String, Equatable, Sendable {
    case copyHostToDrive
    case copyDriveToHost
    case conflict
    case alreadyInSync
}

nonisolated enum ConflictResolutionChoice: String, CaseIterable, Identifiable, Sendable {
    case keepNewer = "Keep Newer"
    case keepHost = "Keep Host"
    case keepDrive = "Keep Drive"
    case keepBoth = "Keep Both"
    case skip = "Skip"

    var id: String { rawValue }
}

nonisolated struct SyncPlanItem: Identifiable, Equatable, Sendable {
    let id: String
    let category: SyncCategory
    let fileName: String
    let relativePath: String
    let isDirectory: Bool
    let action: SyncActionKind
    let hostURL: URL?
    let driveURL: URL?
    let hostSizeBytes: Int64
    let driveSizeBytes: Int64
    let hostModified: Date?
    let driveModified: Date?
    let companionJSONRelativePath: String?
    var isSelected: Bool
    var conflictChoice: ConflictResolutionChoice

    var transferBytesToDrive: Int64 {
        guard isSelected else { return 0 }
        switch action {
        case .copyHostToDrive:
            return hostSizeBytes
        case .conflict:
            switch conflictChoice {
            case .keepHost: return hostSizeBytes
            case .keepBoth: return hostSizeBytes
            case .keepNewer:
                let h = hostModified ?? .distantPast
                let d = driveModified ?? .distantPast
                return h >= d ? hostSizeBytes : 0
            case .keepDrive, .skip: return 0
            }
        case .copyDriveToHost, .alreadyInSync:
            return 0
        }
    }

    var transferBytesToHost: Int64 {
        guard isSelected else { return 0 }
        switch action {
        case .copyDriveToHost:
            return driveSizeBytes
        case .conflict:
            switch conflictChoice {
            case .keepDrive: return driveSizeBytes
            case .keepBoth: return driveSizeBytes
            case .keepNewer:
                let h = hostModified ?? .distantPast
                let d = driveModified ?? .distantPast
                return d > h ? driveSizeBytes : 0
            case .keepHost, .skip: return 0
            }
        case .copyHostToDrive, .alreadyInSync:
            return 0
        }
    }
}

nonisolated struct SyncPlan: Equatable, Sendable {
    let hostPath: String
    let drivePath: String
    let direction: SyncDirection
    var items: [SyncPlanItem]
    let hostAvailableBytes: Int64
    let driveAvailableBytes: Int64
    let hostReserveBytes: Int64
    let driveReserveBytes: Int64
    let selfSyncBlockedReason: String?

    var totalBytesToDrive: Int64 {
        items.reduce(0) { $0 + $1.transferBytesToDrive }
    }

    var totalBytesToHost: Int64 {
        items.reduce(0) { $0 + $1.transferBytesToHost }
    }

    var hostToDriveCount: Int {
        items.filter { $0.transferBytesToDrive > 0 }.count
    }

    var driveToHostCount: Int {
        items.filter { $0.transferBytesToHost > 0 }.count
    }

    var conflictCount: Int {
        items.filter { $0.action == .conflict }.count
    }

    var alreadyInSyncCount: Int {
        items.filter { $0.action == .alreadyInSync }.count
    }

    var hasEnoughHostSpace: Bool {
        totalBytesToHost == 0 || (hostAvailableBytes - totalBytesToHost) >= hostReserveBytes
    }

    var hasEnoughDriveSpace: Bool {
        totalBytesToDrive == 0 || (driveAvailableBytes - totalBytesToDrive) >= driveReserveBytes
    }

    var canExecute: Bool {
        selfSyncBlockedReason == nil && hasEnoughHostSpace && hasEnoughDriveSpace
    }
}

nonisolated struct SyncProgressUpdate: Equatable, Sendable {
    let fraction: Double
    let currentFileName: String
    let directionLabel: String
    let bytesCopied: Int64
    let totalBytes: Int64
    let bytesPerSecond: Double
    let completedFiles: Int
    let totalFiles: Int
}

nonisolated struct SyncExecutionReport: Equatable, Sendable {
    let copiedToDriveCount: Int
    let copiedToHostCount: Int
    let bytesTransferred: Int64
    let mergedAuditRows: Int
    let skippedCount: Int
    let errors: [String]
    let wasCancelled: Bool
}

nonisolated enum MasterMainFSFormat: String, CaseIterable, Identifiable, Sendable {
    case jhfsPlus = "JHFS+"
    case apfs = "APFS"

    var id: String { rawValue }

    var displayLabel: String {
        switch self {
        case .jhfsPlus: return "Mac OS Extended (JHFS+) — 100% Intel Recovery Compatible (Recommended)"
        case .apfs: return "APFS — Modern macOS 11+ Hosts"
        }
    }
}

nonisolated struct MasterInstallerSlot: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let partitionName: String
    let sourcePath: String
    let sourceSizeBytes: Int64
    let recommendedGB: Int
    var allocatedGB: Int
    let requiresRosettaOnArm64: Bool
    var isSelected: Bool
}

nonisolated struct MasterLiveOSSlot: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let partitionName: String
    let bootLabel: String
    let dmgPath: String
    let dmgFileSizeBytes: Int64
    let estimatedRestoredBytes: Int64
    let recommendedGB: Int
    var allocatedGB: Int
    var isSelected: Bool
}

nonisolated struct MasterDriveSpaceSummary: Equatable, Sendable {
    let physicalDiskGB: Int
    let usableBudgetGB: Int
    let installersTotalGB: Int
    let liveOSTotalGB: Int
    let remainingMainOSGB: Int
    let requiredSyncGB: Int
    let isValid: Bool
    let validationMessage: String
}
