//
//  DFUFirmwareEngineService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import CryptoKit
import Foundation
import os

/// Built-In Auto-Firmware Engine for both Apple Silicon (M-Series macOS IPSW)
/// and Intel T2 (BridgeOS IPSW). Fetches official Apple MESU feeds with signed
/// `updates.cdn-apple.com` fallback, verifies SHA-1 & BuildManifest.plist (including
/// hardware `ApChipID`/`ApBoardID` build identities), stores cleanly inside
/// `<ActiveLibrary>/ipsw/` and `<ActiveLibrary>/ipsw/intel-t2/`, and automatically
/// selects the latest verified local or remote firmware matching the target Mac.
nonisolated final class DFUFirmwareEngineService: Sendable {
    static let officialMacOSIPSWFeedURL = "https://mesu.apple.com/assets/macos/com_apple_macOSIPSW/com_apple_macOSIPSW.xml"
    static let officialBridgeOSIPSWFeedURL = "https://mesu.apple.com/assets/bridgeos/com_apple_bridgeOSIPSW/com_apple_bridgeOSIPSW.xml"
    static let fallbackMacOSFeedURL = "https://api.ipsw.me/v4/device/Mac15,12?type=ipsw"
    static let fallbackBridgeOSFeedURL = "https://api.ipsw.me/v4/device/iBridge2,1?type=ipsw"

    private let processRegistry = AppleSiliconProcessRegistry()
    private static let buildIdentityCache = OSAllocatedUnfairLock(initialState: [String: [IPSWBuildIdentity]]())

    init() {}

    // MARK: - Storage Directory & Local IPSW Scanning

    nonisolated static func firmwareDirectoryURL(for track: DFUPlatformTrack, drivePath: String) -> URL {
        URL(fileURLWithPath: drivePath, isDirectory: true)
            .appendingPathComponent(track.subfolderRelativePath, isDirectory: true)
    }

    nonisolated func scanLocalIPSWLibrary(
        for track: DFUPlatformTrack,
        drivePath: String
    ) async -> [IPSWImageInfo] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let dir = Self.firmwareDirectoryURL(for: track, drivePath: drivePath)
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }

            var items: [IPSWImageInfo] = []
            for url in urls where url.pathExtension.lowercased() == "ipsw" {
                let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
                guard vals?.isRegularFile == true else { continue }
                let size = Int64(vals?.fileSize ?? 0)
                let manifest = AppleSiliconService.inspectIPSWBuildManifest(at: url)
                let buildIdentities = (manifest != nil) ? Self.inspectBuildIdentities(at: url) : []
                let inferred = Self.inferVersionFromFilename(url.lastPathComponent)

                // Guard track separation: never mix BridgeOS IPSW into M-Series or vice versa
                let isBridgeFile = Self.looksLikeBridgeOSIPSW(fileName: url.lastPathComponent, manifest: manifest)
                if track == .intelT2BridgeOS && !isBridgeFile && manifest != nil {
                    continue
                }
                if track == .appleSiliconMacOS && isBridgeFile {
                    continue
                }

                items.append(
                    IPSWImageInfo(
                        id: url.path,
                        fileURL: url,
                        fileName: url.lastPathComponent,
                        sizeBytes: size,
                        modifiedDate: vals?.contentModificationDate,
                        productVersion: manifest?.productVersion.isEmpty == false ? manifest!.productVersion : inferred.version,
                        buildVersion: manifest?.buildVersion.isEmpty == false ? manifest!.buildVersion : inferred.build,
                        supportedProductTypes: manifest?.supportedProductTypes ?? [],
                        isValidManifest: manifest != nil,
                        supportedBuildIdentities: buildIdentities
                    )
                )
            }

            return items.sorted { lhs, rhs in
                let cmp = (lhs.productVersion ?? "").compare(rhs.productVersion ?? "", options: .numeric)
                if cmp != .orderedSame {
                    return cmp == .orderedDescending
                }
                let buildCmp = (lhs.buildVersion ?? "").compare(rhs.buildVersion ?? "", options: .numeric)
                if buildCmp != .orderedSame {
                    return buildCmp == .orderedDescending
                }
                return lhs.fileName.localizedCaseInsensitiveCompare(rhs.fileName) == .orderedAscending
            }
        }.value
    }

    /// Extracts hardware `IPSWBuildIdentity` entries (`ApChipID`, `ApBoardID`, `DeviceClass`/`ProductType`)
    /// from an IPSW's `BuildManifest.plist`, cached by standardized path + file size + mtime.
    nonisolated static func inspectBuildIdentities(at ipswURL: URL) -> [IPSWBuildIdentity] {
        let vals = try? ipswURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = vals?.fileSize ?? 0
        let mtime = Int64(vals?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        let cacheKey = "\(ipswURL.standardizedFileURL.path)|\(size)|\(mtime)"
        if size > 0, let cached = buildIdentityCache.withLock({ $0[cacheKey] }) {
            return cached
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-p", ipswURL.path, "BuildManifest.plist"]
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let outBox = OSAllocatedUnfairLock(initialState: Data())
        let readGroup = DispatchGroup()
        let exitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exitSem.signal() }

        do {
            try proc.run()
            try? outPipe.fileHandleForWriting.close()
        } catch {
            try? outPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            return []
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            try? outPipe.fileHandleForReading.close()
            outBox.withLock { $0 = d }
            readGroup.leave()
        }

        if exitSem.wait(timeout: .now() + 12.0) == .timedOut && proc.isRunning {
            proc.terminate()
            if exitSem.wait(timeout: .now() + 0.5) == .timedOut && proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
                _ = exitSem.wait(timeout: .now() + 0.5)
            }
        }
        _ = readGroup.wait(timeout: .now() + 1.0)
        guard proc.terminationStatus == 0 else { return [] }
        let data = outBox.withLock { $0 }
        let parsed = parseBuildIdentities(fromBuildManifestData: data)
        if size > 0 {
            buildIdentityCache.withLock { cache in
                if cache.count > 64 { cache.removeAll() }
                cache[cacheKey] = parsed
            }
        }
        return parsed
    }

    nonisolated static func parseBuildIdentities(fromBuildManifestData data: Data) -> [IPSWBuildIdentity] {
        guard !data.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let rawIdentities = plist["BuildIdentities"] as? [[String: Any]] else {
            return []
        }

        var seen = Set<IPSWBuildIdentity>()
        var result: [IPSWBuildIdentity] = []
        for entry in rawIdentities {
            let chipRaw = (entry["ApChipID"] as? String) ?? ""
            let boardRaw = (entry["ApBoardID"] as? String) ?? ""
            let info = entry["Info"] as? [String: Any]
            let productType = (info?["ProductType"] as? String
                ?? info?["DeviceClass"] as? String
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            let normChip = IPSWBuildIdentity.normalizeHexID(chipRaw)
            let normBoard = IPSWBuildIdentity.normalizeHexID(boardRaw)
            guard !normChip.isEmpty || !normBoard.isEmpty || !productType.isEmpty else { continue }

            let ident = IPSWBuildIdentity(
                productType: productType,
                apChipID: normChip,
                apBoardID: normBoard
            )
            if seen.insert(ident).inserted {
                result.append(ident)
            }
        }
        return result
    }

    nonisolated static func looksLikeBridgeOSIPSW(
        fileName: String,
        manifest: AppleSiliconService.IPSWManifestSummary?
    ) -> Bool {
        let lower = fileName.lowercased()
        if lower.contains("ibridge") || lower.contains("bridgeos") {
            return true
        }
        if let types = manifest?.supportedProductTypes, !types.isEmpty {
            return types.allSatisfy { $0.lowercased().hasPrefix("ibridge") }
        }
        return false
    }

    nonisolated static func inferVersionFromFilename(_ fileName: String) -> (version: String, build: String) {
        let base = fileName.replacingOccurrences(of: ".ipsw", with: "", options: .caseInsensitive)
        let parts = base.components(separatedBy: "_")
        if parts.count >= 3 {
            // e.g. UniversalMac_15.4.1_24E263_Restore or iBridge2,1,..._11.0_24P6005_Restore
            let rev = Array(parts.reversed())
            let startIdx = (rev.first?.lowercased() == "restore") ? 1 : 0
            if rev.count >= startIdx + 2 {
                let build = rev[startIdx]
                let ver = rev[startIdx + 1]
                if ver.range(of: #"^[0-9]+(\.[0-9]+){1,2}$"#, options: .regularExpression) != nil {
                    return (ver, build)
                }
            }
        }
        return ("", "")
    }

    /// Automatically selects the latest verified local IPSW for the requested track
    /// (and optional specific target model identifier, e.g., `Mac15,12` or `iBridge2,15`).
    nonisolated static func selectBestLocalIPSW(
        from localIPSWs: [IPSWImageInfo],
        forModelIdentifier modelID: String? = nil
    ) -> IPSWImageInfo? {
        guard !localIPSWs.isEmpty else { return nil }
        let sorted = sortLocalIPSWsNewestFirst(localIPSWs)

        if let modelID, !modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let exact = sorted.first(where: { $0.supports(deviceType: modelID) == true }) {
                return exact
            }
            if let compatibleOrUnknown = sorted.first(where: { $0.supports(deviceType: modelID) != false }) {
                return compatibleOrUnknown
            }
        }
        return sorted.first
    }

    /// Smart `(!)` Recovery exact-model & hardware-identity selector:
    /// matches `deviceType`, `matchedModel.modelIdentifier`, `usbCPID`, and `usbBDID`
    /// against `IPSWImageInfo.supportedProductTypes` + `supportedBuildIdentities`.
    /// Returns `nil` if every local IPSW explicitly rejects this target hardware.
    nonisolated static func selectBestLocalIPSW(
        from localIPSWs: [IPSWImageInfo],
        forDevice device: AppleSiliconDevice
    ) -> IPSWImageInfo? {
        guard !localIPSWs.isEmpty else { return nil }
        let sorted = sortLocalIPSWsNewestFirst(localIPSWs)

        let modelID: String? = {
            let direct = device.deviceType.trimmingCharacters(in: .whitespacesAndNewlines)
            if !direct.isEmpty { return direct }
            let matched = device.matchedModel?.modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return matched.isEmpty ? nil : matched
        }()
        let cpid = device.usbCPID.trimmingCharacters(in: .whitespacesAndNewlines)
        let bdid = device.usbBDID.trimmingCharacters(in: .whitespacesAndNewlines)

        let hasHardwareOrModelCriteria = (modelID != nil) || !cpid.isEmpty || !bdid.isEmpty
        guard hasHardwareOrModelCriteria else {
            return sorted.first
        }

        if let exact = sorted.first(where: {
            $0.supports(deviceType: modelID, cpid: cpid.isEmpty ? nil : cpid, bdid: bdid.isEmpty ? nil : bdid) == true
        }) {
            return exact
        }
        if let unknownManifest = sorted.first(where: {
            $0.supports(deviceType: modelID, cpid: cpid.isEmpty ? nil : cpid, bdid: bdid.isEmpty ? nil : bdid) == nil
        }) {
            return unknownManifest
        }
        return nil
    }

    /// Smart `(!)` Recovery exact-model remote feed selector with `productVersion` + `buildVersion` sorting.
    nonisolated static func selectBestRemoteIPSW(
        from remoteEntries: [OfficialIPSWFeedEntry],
        forDevice device: AppleSiliconDevice
    ) -> OfficialIPSWFeedEntry? {
        guard !remoteEntries.isEmpty else { return nil }
        let sorted = sortRemoteEntriesNewestFirst(remoteEntries)

        let modelID: String = {
            let direct = device.deviceType.trimmingCharacters(in: .whitespacesAndNewlines)
            if !direct.isEmpty { return direct }
            return device.matchedModel?.modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }()

        if !modelID.isEmpty {
            if let exact = sorted.first(where: { entry in
                entry.supportedModels.contains { $0.caseInsensitiveCompare(modelID) == .orderedSame }
            }) {
                return exact
            }
            if let universal = sorted.first(where: { $0.supportedModels.isEmpty }) {
                return universal
            }
        }
        return sorted.first
    }

    /// Checks whether this Host Mac's running macOS version is new enough to personalize & restore
    /// the target IPSW `productVersion` (preventing Apple MobileDevice / Error 4010 host-version rejections).
    nonisolated static func isHostOSCompatible(
        withIPSWProductVersion ipswProductVersion: String?
    ) -> (compatible: Bool, hostVersion: String, message: String?) {
        let osVer = ProcessInfo.processInfo.operatingSystemVersion
        let hostVersion = osVer.patchVersion > 0
            ? "\(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion)"
            : "\(osVer.majorVersion).\(osVer.minorVersion)"
        return isHostOSCompatible(hostVersion: hostVersion, ipswProductVersion: ipswProductVersion)
    }

    /// Pure testable overload comparing explicit `hostVersion` vs `ipswProductVersion`.
    nonisolated static func isHostOSCompatible(
        hostVersion: String,
        ipswProductVersion: String?
    ) -> (compatible: Bool, hostVersion: String, message: String?) {
        let trimmedIPSW = (ipswProductVersion ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIPSW.isEmpty else {
            return (true, hostVersion, nil)
        }
        let hostParts = hostVersion.split(separator: ".").compactMap { Int($0) }
        let ipswParts = trimmedIPSW.split(separator: ".").compactMap { Int($0) }
        guard let hostMajor = hostParts.first, let ipswMajor = ipswParts.first else {
            return (true, hostVersion, nil)
        }
        if hostMajor < ipswMajor {
            return (
                false,
                hostVersion,
                "Host macOS \(hostVersion) is older than target IPSW macOS \(trimmedIPSW). Apple Configurator / MobileDevice may reject this restore — update Host macOS to \(ipswMajor)+ or pick an IPSW <= macOS \(hostMajor)."
            )
        }
        return (true, hostVersion, nil)
    }

    private nonisolated static func sortLocalIPSWsNewestFirst(_ items: [IPSWImageInfo]) -> [IPSWImageInfo] {
        items.sorted { lhs, rhs in
            if lhs.isValidManifest != rhs.isValidManifest {
                return lhs.isValidManifest
            }
            let verCmp = (lhs.productVersion ?? "").compare(rhs.productVersion ?? "", options: .numeric)
            if verCmp != .orderedSame {
                return verCmp == .orderedDescending
            }
            let buildCmp = (lhs.buildVersion ?? "").compare(rhs.buildVersion ?? "", options: .numeric)
            if buildCmp != .orderedSame {
                return buildCmp == .orderedDescending
            }
            return (lhs.modifiedDate ?? .distantPast) > (rhs.modifiedDate ?? .distantPast)
        }
    }

    private nonisolated static func sortRemoteEntriesNewestFirst(_ entries: [OfficialIPSWFeedEntry]) -> [OfficialIPSWFeedEntry] {
        entries.sorted { lhs, rhs in
            let verCmp = lhs.productVersion.compare(rhs.productVersion, options: .numeric)
            if verCmp != .orderedSame {
                return verCmp == .orderedDescending
            }
            let buildCmp = lhs.buildVersion.compare(rhs.buildVersion, options: .numeric)
            if buildCmp != .orderedSame {
                return buildCmp == .orderedDescending
            }
            return lhs.firmwareURL < rhs.firmwareURL
        }
    }

    // MARK: - Official Apple Feeds (MESU XML + Signed Apple CDN Fallback)

    nonisolated func checkLatestFirmware(
        for track: DFUPlatformTrack,
        drivePath: String,
        preferredModelID: String? = nil
    ) async -> FirmwareCheckResult {
        async let localTask = scanLocalIPSWLibrary(for: track, drivePath: drivePath)
        async let remoteTask = fetchOfficialCatalogWithFallback(for: track, preferredModelID: preferredModelID)

        let local = await localTask
        let remoteOutcome = await remoteTask
        let bestLocal = Self.selectBestLocalIPSW(from: local, forModelIdentifier: preferredModelID)
        let latestRemote = remoteOutcome.entries.first
        let updateAvail = Self.isRemoteNewer(latestRemote, thanLocal: bestLocal)

        return FirmwareCheckResult(
            track: track,
            localIPSWs: local,
            remoteEntries: remoteOutcome.entries,
            autoSelectedLocalIPSW: bestLocal,
            latestRemoteEntry: latestRemote,
            updateAvailable: updateAvail,
            feedSourceLabel: remoteOutcome.sourceLabel,
            checkedAt: Date(),
            errorMessage: remoteOutcome.errorMessage
        )
    }

    nonisolated static func isRemoteNewer(
        _ remote: OfficialIPSWFeedEntry?,
        thanLocal local: IPSWImageInfo?
    ) -> Bool {
        guard let remote else { return false }
        guard let local else { return true }
        let localVer = local.productVersion ?? ""
        let localBuild = local.buildVersion ?? ""
        if !remote.buildVersion.isEmpty && !localBuild.isEmpty && remote.buildVersion.caseInsensitiveCompare(localBuild) == .orderedSame {
            return false
        }
        let verCmp = remote.productVersion.compare(localVer, options: .numeric)
        if verCmp != .orderedSame {
            return verCmp == .orderedDescending
        }
        if !remote.buildVersion.isEmpty && !localBuild.isEmpty {
            return remote.buildVersion.compare(localBuild, options: .numeric) == .orderedDescending
        }
        return false
    }

    nonisolated static func fallbackFeedURL(
        for track: DFUPlatformTrack,
        preferredModelID: String? = nil
    ) -> String {
        if let raw = preferredModelID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           raw.range(of: #"^[A-Za-z0-9,]+$"#, options: .regularExpression) != nil {
            let lower = raw.lowercased()
            switch track {
            case .appleSiliconMacOS:
                if !lower.hasPrefix("ibridge") {
                    return "https://api.ipsw.me/v4/device/\(raw)?type=ipsw"
                }
            case .intelT2BridgeOS:
                if lower.hasPrefix("ibridge") {
                    return "https://api.ipsw.me/v4/device/\(raw)?type=ipsw"
                }
            }
        }
        return (track == .appleSiliconMacOS) ? Self.fallbackMacOSFeedURL : Self.fallbackBridgeOSFeedURL
    }

    nonisolated func fetchOfficialCatalogWithFallback(
        for track: DFUPlatformTrack,
        preferredModelID: String? = nil
    ) async -> (entries: [OfficialIPSWFeedEntry], sourceLabel: String, errorMessage: String?) {
        let primaryURL = (track == .appleSiliconMacOS) ? Self.officialMacOSIPSWFeedURL : Self.officialBridgeOSIPSWFeedURL
        let fallbackURL = Self.fallbackFeedURL(for: track, preferredModelID: preferredModelID)

        do {
            let data = try await fetchData(from: primaryURL)
            let rawParsed: [OfficialIPSWFeedEntry] = (track == .appleSiliconMacOS)
                ? Self.normalizeAndSortFeedEntries(AppleSiliconService.parseOfficialIPSWFeedXML(data))
                : Self.parseOfficialBridgeOSFeedXML(data)
            if !rawParsed.isEmpty {
                return (rawParsed, "Apple MESU Official Feed", nil)
            }
        } catch {
            // Try signed Apple CDN fallback feed
            do {
                let fbData = try await fetchData(from: fallbackURL)
                let fbParsed = Self.parseFallbackIPSWMeJSON(fbData, track: track)
                if !fbParsed.isEmpty {
                    return (fbParsed, "Apple CDN Signed Index (Fallback)", nil)
                }
                return ([], "Apple MESU", error.localizedDescription)
            } catch {
                return ([], "Offline", error.localizedDescription)
            }
        }

        // Primary returned empty XML — try fallback
        do {
            let fbData = try await fetchData(from: fallbackURL)
            let fbParsed = Self.parseFallbackIPSWMeJSON(fbData, track: track)
            if !fbParsed.isEmpty {
                return (fbParsed, "Apple CDN Signed Index (Fallback)", nil)
            }
        } catch {
            return ([], "Offline", error.localizedDescription)
        }

        return ([], "Apple MESU", "No signed IPSWs found in feed.")
    }

    /// Normalizes Apple CDN URLs (upgrading `http://updates-http.cdn-apple.com` to HTTPS)
    /// and sorts entries with `productVersion` + `buildVersion` numeric tie-breaking (H-24).
    nonisolated static func normalizeAndSortFeedEntries(_ entries: [OfficialIPSWFeedEntry]) -> [OfficialIPSWFeedEntry] {
        var seen = Set<String>()
        var normalized: [OfficialIPSWFeedEntry] = []
        for entry in entries {
            guard let httpsURL = Self.normalizedAppleCDNURL(entry.firmwareURL),
                  seen.insert(httpsURL).inserted else {
                continue
            }
            normalized.append(
                OfficialIPSWFeedEntry(
                    id: httpsURL,
                    productVersion: entry.productVersion,
                    buildVersion: entry.buildVersion,
                    firmwareURL: httpsURL,
                    firmwareSHA1: entry.firmwareSHA1,
                    supportedModels: entry.supportedModels
                )
            )
        }
        return sortRemoteEntriesNewestFirst(normalized)
    }

    nonisolated private func fetchData(from urlString: String) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw NSError(domain: "DFUFirmwareEngineService", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Invalid feed URL: \(urlString)"
            ])
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        request.setValue("YesRestoreBackup/\(AppMetadata.version)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "DFUFirmwareEngineService", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "HTTP \(http.statusCode) from \(url.host ?? "server")"
            ])
        }
        return data
    }

    /// Parses Apple's official `com_apple_bridgeOSIPSW.xml` MESU catalog and deduplicates
    /// Universal Intel T2 (`iBridge2,*`) BridgeOS Restore IPSWs, sorted newest first with `buildVersion` tie-breaker.
    nonisolated static func parseOfficialBridgeOSFeedXML(_ data: Data) -> [OfficialIPSWFeedEntry] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let versionMap = plist["MobileDeviceSoftwareVersionsByVersion"] as? [String: Any] else {
            return []
        }

        struct Accumulator {
            var productVersion: String
            var buildVersion: String
            var firmwareURL: String
            var firmwareSHA1: String
            var models: Set<String>
        }

        var byURL: [String: Accumulator] = [:]

        func collectRestoreDict(_ dict: [String: Any], modelKey: String) {
            guard let rawURL = dict["FirmwareURL"] as? String,
                  rawURL.hasSuffix(".ipsw"),
                  !rawURL.contains("protected"),
                  let fwURL = Self.normalizedAppleCDNURL(rawURL) else {
                return
            }
            let lowerURL = fwURL.lowercased()
            guard lowerURL.contains("ibridge") || modelKey.lowercased().hasPrefix("ibridge") else {
                return
            }
            let ver = (dict["ProductVersion"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let build = (dict["BuildVersion"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let sha1 = (dict["FirmwareSHA1"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            if var existing = byURL[fwURL] {
                if modelKey.hasPrefix("iBridge2,") {
                    existing.models.insert(modelKey)
                }
                byURL[fwURL] = existing
            } else {
                var models: Set<String> = []
                if modelKey.hasPrefix("iBridge2,") {
                    models.insert(modelKey)
                }
                byURL[fwURL] = Accumulator(
                    productVersion: ver,
                    buildVersion: build,
                    firmwareURL: fwURL,
                    firmwareSHA1: sha1,
                    models: models
                )
            }
        }

        func walkNode(_ node: Any, currentModel: String) {
            guard let dict = node as? [String: Any] else { return }
            if dict["FirmwareURL"] != nil {
                collectRestoreDict(dict, modelKey: currentModel)
            }
            for (key, value) in dict {
                let nextModel = key.hasPrefix("iBridge2,") ? key : currentModel
                walkNode(value, currentModel: nextModel)
            }
        }

        walkNode(versionMap, currentModel: "")

        let entries = byURL.values.map { acc in
            OfficialIPSWFeedEntry(
                id: acc.firmwareURL,
                productVersion: acc.productVersion,
                buildVersion: acc.buildVersion,
                firmwareURL: acc.firmwareURL,
                firmwareSHA1: acc.firmwareSHA1,
                supportedModels: acc.models.sorted()
            )
        }
        return sortRemoteEntriesNewestFirst(entries)
    }

    /// Parses fallback `api.ipsw.me/v4/device/<id>?type=ipsw` JSON strictly verifying
    /// `signed == true` AND official Apple CDN host (upgrading `http://updates-http.cdn-apple.com` to HTTPS).
    nonisolated static func parseFallbackIPSWMeJSON(
        _ data: Data,
        track: DFUPlatformTrack
    ) -> [OfficialIPSWFeedEntry] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let firmwares = root["firmwares"] as? [[String: Any]] else {
            return []
        }

        var seen: Set<String> = []
        var entries: [OfficialIPSWFeedEntry] = []

        for item in firmwares {
            guard (item["signed"] as? Bool) == true,
                  let rawURL = item["url"] as? String,
                  rawURL.hasSuffix(".ipsw"),
                  let fwURL = Self.normalizedAppleCDNURL(rawURL),
                  !seen.contains(fwURL) else {
                continue
            }
            let lowerURL = fwURL.lowercased()
            if track == .appleSiliconMacOS && !lowerURL.contains("universalmac_") {
                continue
            }
            if track == .intelT2BridgeOS && !lowerURL.contains("ibridge") {
                continue
            }
            seen.insert(fwURL)

            let version = (item["version"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let build = (item["buildid"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let sha1 = (item["sha1sum"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let identifier = (item["identifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            entries.append(
                OfficialIPSWFeedEntry(
                    id: fwURL,
                    productVersion: version,
                    buildVersion: build,
                    firmwareURL: fwURL,
                    firmwareSHA1: sha1,
                    supportedModels: identifier.isEmpty ? [] : [identifier]
                )
            )
        }

        return sortRemoteEntriesNewestFirst(entries)
    }

    /// H-24: Accepts official Apple CDN URLs including `http://updates-http.cdn-apple.com` (which Apple's
    /// MESU XML frequently emits) and upgrades them cleanly to `https://updates.cdn-apple.com`.
    nonisolated static func normalizedAppleCDNURL(_ rawURL: String) -> String? {
        guard var components = URLComponents(string: rawURL),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              host == "updates.cdn-apple.com" || host == "updates-http.cdn-apple.com" || host.hasSuffix(".cdn-apple.com") else {
            return nil
        }
        guard scheme == "https" || scheme == "http" else {
            return nil
        }
        if scheme == "http" {
            components.scheme = "https"
            if host == "updates-http.cdn-apple.com" {
                components.host = "updates.cdn-apple.com"
            }
        }
        return components.string
    }

    nonisolated static func isVerifiedAppleCDNURL(_ rawURL: String) -> Bool {
        normalizedAppleCDNURL(rawURL) != nil
    }

    // MARK: - Throwing SHA-1 Streaming Checksum (H-24: Never Swallows Disk I/O Errors)

    /// Computes SHA-1 hex digest of a file without swallowing I/O read errors via `try?`.
    /// Callers MUST distinguish a thrown I/O error (transient USB disconnect / disk read error — DO NOT DELETE!)
    /// from a genuine SHA-1 checksum mismatch.
    nonisolated static func computeSHA1Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = Insecure.SHA1()
        let chunkSize = 1_048_576
        while true {
            let chunk = try handle.read(upToCount: chunkSize)
            guard let chunk, !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Resumable Download + SHA-1 + BuildManifest Verification

    nonisolated func downloadFirmware(
        entry: OfficialIPSWFeedEntry,
        track: DFUPlatformTrack,
        toDrive drivePath: String,
        jobID: UUID,
        onLine: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async -> (success: Bool, finalURL: URL?, message: String) {
        guard let downloadURLString = Self.normalizedAppleCDNURL(entry.firmwareURL) else {
            let msg = "Blocked untrusted download host: \(entry.firmwareURL). Only official Apple CDN URLs are allowed."
            onLine("[ERROR] \(msg)")
            return (false, nil, msg)
        }

        let destDir = Self.firmwareDirectoryURL(for: track, drivePath: drivePath)
        let finalURL = destDir.appendingPathComponent(entry.fileName)
        let partURL = destDir.appendingPathComponent(entry.fileName + ".part")

        // Pre-flight directory creation, existing IPSW verification (SHA-1 + BuildManifest), and free-space check off cooperative pool
        enum PreFlightDecision: Sendable {
            case alreadyValid(URL, String)
            case failed(String)
            case proceed
        }

        let preFlight: PreFlightDecision = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            } catch {
                return .failed("Cannot create \(destDir.path): \(error.localizedDescription)")
            }

            if fm.fileExists(atPath: finalURL.path) {
                var isValid = true
                if !entry.firmwareSHA1.isEmpty {
                    onProgress(0.05, "Verifying existing firmware SHA-1...")
                    do {
                        let existingSHA1 = try Self.computeSHA1Hex(of: finalURL)
                        if existingSHA1.lowercased() == entry.firmwareSHA1.lowercased() {
                            onLine("[OK] Existing \(entry.fileName) matched Apple FirmwareSHA1.")
                        } else {
                            onLine("[WARN] Existing \(entry.fileName) failed SHA-1 verification — removing and re-downloading...")
                            isValid = false
                        }
                    } catch {
                        // H-24: NEVER delete a valid 16 GB IPSW on a transient disk read error!
                        let msg = "Disk I/O error while verifying existing \(entry.fileName) (file preserved): \(error.localizedDescription)"
                        onLine("[ERROR] \(msg)")
                        return .failed(msg)
                    }
                }
                if isValid {
                    if AppleSiliconService.inspectIPSWBuildManifest(at: finalURL) == nil {
                        onLine("[WARN] Existing \(entry.fileName) failed BuildManifest.plist verification (corrupt/truncated) — removing and re-downloading...")
                        isValid = false
                    }
                }
                if isValid {
                    onLine("[INFO] \(entry.fileName) already exists and passed integrity verification.")
                    onProgress(1.0, "Firmware Ready")
                    return .alreadyValid(finalURL, "\(entry.fileName) already downloaded and verified.")
                } else {
                    try? fm.removeItem(at: finalURL)
                }
            }

            // H-24: Free-space pre-flight guard accounting for existing `.part` file size on resume
            let existingPartBytes: Int64 = {
                guard fm.fileExists(atPath: partURL.path),
                      let partVals = try? partURL.resourceValues(forKeys: [.fileSizeKey]),
                      let sz = partVals.fileSize else {
                    return 0
                }
                return Int64(max(0, sz))
            }()
            let remainingRequiredBytes = max(Int64(0), track.minimumDownloadFreeBytes - existingPartBytes)

            if let vals = try? destDir.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
               let free = vals.volumeAvailableCapacity,
               Int64(free) < remainingRequiredBytes {
                let freeStr = ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file)
                let reqStr = ByteCountFormatter.string(fromByteCount: remainingRequiredBytes, countStyle: .file)
                let msg = "Insufficient free space at \(destDir.path): \(freeStr) available, need at least \(reqStr) remaining."
                onLine("[ERROR] \(msg)")
                return .failed(msg)
            }

            return .proceed
        }.value

        switch preFlight {
        case .alreadyValid(let url, let msg):
            return (true, url, msg)
        case .failed(let msg):
            return (false, nil, msg)
        case .proceed:
            break
        }

        onLine("======================================================================")
        onLine("  Yes Restore & Backup — Auto-Firmware Engine (\(track.shortLabel))")
        onLine("======================================================================")
        onLine("[INFO] Firmware : \(entry.displayLabel)")
        onLine("[INFO] Source   : \(downloadURLString)")
        onLine("[INFO] Target   : \(finalURL.path)")
        onProgress(0.02, "Starting resumable Apple CDN download...")

        func runCurlAttempt(resumeExistingPart: Bool) async -> Result<Int32, Error> {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            var args = [
                "-L",
                "--fail"
            ]
            if resumeExistingPart {
                args.append(contentsOf: ["--continue-at", "-"])
            }
            args.append(contentsOf: [
                "--connect-timeout", "20",
                "--retry", "3",
                "--retry-delay", "3",
                "--progress-bar",
                "-o", partURL.path,
                downloadURLString
            ])
            proc.arguments = args
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice

            let stderrPipe = Pipe()
            proc.standardError = stderrPipe
            let errRead = stderrPipe.fileHandleForReading
            let errWrite = stderrPipe.fileHandleForWriting

            let lastPercentLock = OSAllocatedUnfairLock(initialState: -1)
            errRead.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                guard let chunk = String(data: data, encoding: .utf8) else { return }
                let parts = chunk.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
                for raw in parts {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if let pct = AppleSiliconService.parseProgressPercent(from: trimmed) {
                        let shouldEmit: Bool = lastPercentLock.withLock { lastPercent in
                            let rounded = Int(pct * 100)
                            if rounded != lastPercent {
                                lastPercent = rounded
                                return true
                            }
                            return false
                        }
                        if shouldEmit {
                            let mapped = 0.02 + pct * 0.86
                            onProgress(mapped, "Downloading \(track.shortLabel) (\(Int(pct * 100))%)...")
                        }
                    } else if !trimmed.allSatisfy({ $0 == "#" || $0 == " " }) {
                        onLine(trimmed)
                    }
                }
            }

            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let resumed = OSAllocatedUnfairLock(initialState: false)
                    let resumeOnce: @Sendable (Result<Int32, Error>) -> Void = { outcome in
                        let shouldResume = resumed.withLock { already -> Bool in
                            if already { return false }
                            already = true
                            return true
                        }
                        if shouldResume {
                            continuation.resume(returning: outcome)
                        }
                    }

                    proc.terminationHandler = { [processRegistry = self.processRegistry] finishedProc in
                        processRegistry.unregister(for: jobID)
                        errRead.readabilityHandler = nil
                        try? errRead.close()
                        resumeOnce(.success(finishedProc.terminationStatus))
                    }

                    do {
                        try proc.run()
                        try? errWrite.close()
                        self.processRegistry.register(proc, for: jobID)
                        if Task.isCancelled && proc.isRunning {
                            proc.terminate()
                        }
                    } catch {
                        errRead.readabilityHandler = nil
                        try? errWrite.close()
                        try? errRead.close()
                        self.processRegistry.unregister(for: jobID)
                        resumeOnce(.failure(error))
                    }
                }
            } onCancel: {
                if proc.isRunning {
                    proc.terminate()
                }
            }
        }

        var curlOutcome = await runCurlAttempt(resumeExistingPart: true)

        // H-24: Guard against cancel race — if cancelled, NEVER wipe `.part` or spawn a retry!
        if Task.isCancelled {
            return (false, nil, "Download cancelled. Partial file kept for resume.")
        }

        // HTTP 416 Range Not Satisfiable (curl exit 33): corrupt/oversized .part file — wipe and retry once from byte 0
        if case .success(let code) = curlOutcome, code == 33 {
            onLine("[WARN] Resumed download hit HTTP 416 range error (curl exit 33) — removing stale .part file and retrying from byte 0...")
            try? FileManager.default.removeItem(at: partURL)
            if Task.isCancelled {
                return (false, nil, "Download cancelled.")
            }
            onProgress(0.02, "Retrying download from byte 0...")
            curlOutcome = await runCurlAttempt(resumeExistingPart: false)
        }

        if Task.isCancelled {
            return (false, nil, "Download cancelled. Partial file kept for resume.")
        }

        let exitCode: Int32
        switch curlOutcome {
        case .success(let code):
            exitCode = code
        case .failure(let error):
            return (false, nil, "Failed launching curl: \(error.localizedDescription)")
        }

        guard exitCode == 0 else {
            return (false, nil, "Download interrupted or failed (exit \(exitCode)). Partial file kept for resume.")
        }

        // Verify SHA-1, BuildManifest.plist, and finalize atomically on background thread
        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if !entry.firmwareSHA1.isEmpty {
                onProgress(0.90, "Verifying Apple SHA-1 checksum...")
                onLine("[INFO] Verifying FirmwareSHA1 (\(entry.firmwareSHA1))...")
                let computed: String
                do {
                    computed = try Self.computeSHA1Hex(of: partURL)
                } catch {
                    // H-24: Preserve `.part` on transient disk read error!
                    return (false, nil, "Disk read error computing SHA-1 checksum (partial file preserved): \(error.localizedDescription)")
                }
                if computed.lowercased() != entry.firmwareSHA1.lowercased() {
                    try? fm.removeItem(at: partURL)
                    return (false, nil, "SHA-1 mismatch! Expected \(entry.firmwareSHA1), got \(computed). Removed corrupt partial file.")
                }
                onLine("[OK] Apple FirmwareSHA1 verified cleanly.")
            }

            onProgress(0.96, "Validating BuildManifest.plist & finalizing...")
            if let manifest = AppleSiliconService.inspectIPSWBuildManifest(at: partURL) {
                onLine("[OK] Verified BuildManifest.plist: \(manifest.productVersion) (\(manifest.buildVersion)), \(manifest.supportedProductTypes.count) supported models.")
            } else {
                try? fm.removeItem(at: partURL)
                let msg = "Downloaded firmware failed BuildManifest.plist integrity validation (corrupt or truncated). Removed partial file."
                onLine("[ERROR] \(msg)")
                return (false, nil, msg)
            }

            do {
                if fm.fileExists(atPath: finalURL.path) {
                    try fm.removeItem(at: finalURL)
                }
                try fm.moveItem(at: partURL, to: finalURL)
            } catch {
                return (false, nil, "Failed finalizing IPSW: \(error.localizedDescription)")
            }

            onProgress(1.0, "Auto-Selected & Ready")
            onLine("[OK] Saved & auto-selected verified firmware: \(finalURL.path)")
            return (true, finalURL, "Downloaded, verified & auto-selected \(entry.displayLabel).")
        }.value
    }

    nonisolated func importLocalIPSW(
        from sourceURL: URL,
        track: DFUPlatformTrack,
        toDrive drivePath: String
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard sourceURL.pathExtension.lowercased() == "ipsw" else {
                throw NSError(domain: "DFUFirmwareEngineService", code: 10, userInfo: [
                    NSLocalizedDescriptionKey: "Only .ipsw firmware files can be imported."
                ])
            }
            let destDir = Self.firmwareDirectoryURL(for: track, drivePath: drivePath)
            try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            let destURL = destDir.appendingPathComponent(sourceURL.lastPathComponent)

            if sourceURL.standardizedFileURL.resolvingSymlinksInPath() == destURL.standardizedFileURL.resolvingSymlinksInPath() {
                return destURL
            }
            if fm.fileExists(atPath: destURL.path) {
                throw NSError(domain: "DFUFirmwareEngineService", code: 11, userInfo: [
                    NSLocalizedDescriptionKey: "\(sourceURL.lastPathComponent) already exists in \(destDir.path)."
                ])
            }
            try fm.copyItem(at: sourceURL, to: destURL)
            return destURL
        }.value
    }

    nonisolated func deleteLocalIPSW(
        _ ipsw: IPSWImageInfo,
        track: DFUPlatformTrack,
        drivePath: String
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let expectedParent = Self.firmwareDirectoryURL(for: track, drivePath: drivePath).standardizedFileURL.path
            let targetPath = ipsw.fileURL.standardizedFileURL.path
            guard targetPath.hasPrefix(expectedParent + "/"),
                  ipsw.fileURL.pathExtension.lowercased() == "ipsw" else {
                throw NSError(domain: "DFUFirmwareEngineService", code: 12, userInfo: [
                    NSLocalizedDescriptionKey: "Refused to delete file outside \(expectedParent)."
                ])
            }
            try FileManager.default.removeItem(at: ipsw.fileURL)
        }.value
    }

    nonisolated func cancelDownload(jobID: UUID) {
        _ = processRegistry.cancel(id: jobID)
    }
}
